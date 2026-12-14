#!/usr/bin/env python3
import argparse
import gzip
import math
import struct
import urllib.request
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

MNIST_URL = "https://storage.googleapis.com/cvdf-datasets/mnist/"
MNIST_FILES = (
    "train-images-idx3-ubyte.gz",
    "train-labels-idx1-ubyte.gz",
    "t10k-images-idx3-ubyte.gz",
    "t10k-labels-idx1-ubyte.gz",
)


def load_mnist(data_dir: Path):
    data_dir.mkdir(parents=True, exist_ok=True)
    for name in MNIST_FILES:
        p = data_dir / name
        if not p.exists():
            urllib.request.urlretrieve(MNIST_URL + name, p)

    def read_idx(path: Path, is_img: bool) -> np.ndarray:
        with gzip.open(path, "rb") as f:
            if is_img:
                # >IIII -> big endian 4x uint32
                _, n, r, c = struct.unpack(">IIII", f.read(16))
                return np.frombuffer(f.read(), np.uint8).reshape(n, r, c)
            _, n = struct.unpack(">II", f.read(8))
            return np.frombuffer(f.read(), np.uint8).reshape(n)

    return tuple(read_idx(data_dir / f, i % 2 == 0) for i, f in enumerate(MNIST_FILES))


# distort training digits to look like binary joystick drawings
@torch.no_grad()
def augment(x: torch.Tensor) -> torch.Tensor:
    B, dev = x.shape[0], x.device
    ang = (torch.rand(B, device=dev) * 2 - 1) * (14.0 * math.pi / 180.0)
    sh = (torch.rand(B, device=dev) * 2 - 1) * 0.18
    small = torch.rand(B, device=dev) < 0.15
    sc = torch.where(
        small,
        torch.empty(B, device=dev).uniform_(0.60, 0.82),
        torch.empty(B, device=dev).uniform_(0.90, 1.30),
    )
    inv_sc = 1.0 / sc
    # +/-2px jitter around hardware bbox center
    tx = (torch.rand(B, device=dev) * 2 - 1) * (2.0 / 14.0)
    ty = (torch.rand(B, device=dev) * 2 - 1) * (2.0 / 14.0)
    c, s = torch.cos(ang) * inv_sc, torch.sin(ang) * inv_sc

    theta = torch.zeros(B, 2, 3, device=dev, dtype=x.dtype)
    theta[:, 0, 0], theta[:, 0, 1], theta[:, 0, 2] = c, -s + sh * c, tx
    theta[:, 1, 0], theta[:, 1, 1], theta[:, 1, 2] = s, c + sh * s, ty

    grid = F.affine_grid(theta, x.size(), align_corners=False)
    warped = F.grid_sample(x, grid, mode="bilinear", padding_mode="zeros", align_corners=False)
    b = (warped > torch.empty(B, 1, 1, 1, device=dev).uniform_(0.20, 0.48)).float()

    # snap some strokes to a coarser grid like joystick movement
    brush = x.shape[-1] // 14
    grid = max(1, brush // 2)
    coarse = F.max_pool2d(b, grid, stride=grid)
    coarse = F.interpolate(coarse, size=b.shape[-2:], mode="nearest")
    use_coarse = (torch.rand(B, device=dev) < 0.25).view(B, 1, 1, 1)
    b = torch.where(use_coarse, coarse, b)

    # match the larger square brush used by the joystick drawing backend
    d2 = F.max_pool2d(F.pad(b, (0, brush - 1, 0, brush - 1)), brush, stride=1)
    use_d2 = (small | (torch.rand(B, device=dev) < 0.75)).view(B, 1, 1, 1)
    b = torch.where(use_d2, d2, b)
    return b

# round/floor in forward pass, pass gradients straight through in backprop
def round_ste(x: torch.Tensor) -> torch.Tensor:
    return (x.round() - x).detach() + x


def floor_ste(x: torch.Tensor) -> torch.Tensor:
    return (x.floor() - x).detach() + x


def ceil_log2(v: float) -> int:
    return int(math.ceil(math.log2(max(float(v), 1e-12))))


# merge batchnorm into weights/biases so it costs zero fpga logic
def fold_bn(layer: nn.Module, bn: nn.Module) -> None:
    with torch.no_grad():
        scale = bn.weight / torch.sqrt(bn.running_var + bn.eps)
        shape = (-1, 1, 1, 1) if isinstance(layer, nn.Conv2d) else (-1, 1)
        layer.weight.mul_(scale.view(*shape))
        layer.bias.copy_((layer.bias - bn.running_mean) * scale + bn.bias)


# THE ARCHITECTURE:
# 1-convolution CNN: 
# 28x28 / 56x56 input -> conv 5x5, dilation 1 / 2 (20 channels)
#                    -> 6x6 / 12x12 maxpool (320)
#             -> fc 24 -> fc 10
class Net(nn.Module):
    def __init__(self, resolution=28):
        super().__init__()
        self.dilation = resolution // 28
        self.pool = 6 * self.dilation
        self.conv1 = nn.Conv2d(1, 20, kernel_size=5, dilation=self.dilation)
        self.bn1 = nn.BatchNorm2d(20)  # stabilizes conv1 outputs during training (folded away later)
        self.fc1 = nn.Linear(320, 24)  # hidden layer combining the 20x4x4 pooled features
        self.bn2 = nn.BatchNorm1d(24)  # stabilizes fc1 outputs during training (folded away later)
        self.fc2 = nn.Linear(24, 10)  # output scores for digits 0-9
        self.qp: list[dict[str, int]] = []

    def layers(self):
        return (self.conv1, self.fc1, self.fc2)

    # float32 pass for initial training
    def forward_float(self, x: torch.Tensor) -> torch.Tensor:
        h = F.max_pool2d(F.relu(self.bn1(self.conv1(x))), self.pool, stride=self.pool).flatten(1)
        h = F.relu(self.bn2(self.fc1(h)))
        return self.fc2(h)

    def fold_all_bn(self) -> None:
        self.eval()
        fold_bn(self.conv1, self.bn1)
        fold_bn(self.fc1, self.bn2)
        self.bn1 = nn.Identity()
        self.bn2 = nn.Identity()

    # pick power of 2 scales and right-shifts per layer from the sample data
    @torch.no_grad()
    def calibrate(self, x: torch.Tensor) -> None:
        self.eval()
        # 1-bit pixel is {px, 7'b0} (0 or 128), scale = 2^-7
        cur_m, self.qp = -7, []
        h = x
        for i, layer in enumerate(self.layers()):
            k_w = ceil_log2(layer.weight.abs().max().item() / 127.0)
            h = layer(h)
            if i < 2:
                h = F.relu(h)
                # cap size for torch.quantile, and ignore extreme outliers
                flat = h.reshape(-1)
                if flat.numel() > 4_000_000:
                    flat = flat[:: (flat.numel() // 4_000_000) + 1]
                m_out = ceil_log2(max(torch.quantile(flat, 0.9995).item(), 1e-3) / 255.0)
                if i == 0:
                    h = F.max_pool2d(h, self.pool, stride=self.pool).flatten(1)
            else:
                m_out = ceil_log2(max(h.abs().max().item(), 1e-3) / 255.0)
            # right-shifts only
            s = max(0, m_out - cur_m - k_w)
            m_out = cur_m + k_w + s
            self.qp.append({"m_in": cur_m, "k_w": k_w, "m_out": m_out, "shift": s})
            cur_m = m_out

    # update weight shifts as weights move during qat
    @torch.no_grad()
    def refresh_weight_scales(self) -> None:
        for layer, qp in zip(self.layers(), self.qp):
            k_w = ceil_log2(layer.weight.abs().max().item() / 127.0)
            s = max(0, qp["m_out"] - qp["m_in"] - k_w)
            qp["k_w"] = qp["m_out"] - qp["m_in"] - s
            qp["shift"] = s

    # simulation of fpga int8 math during training, so weights adapt to rounding
    def forward_qat(self, x_01: torch.Tensor) -> torch.Tensor:
        h = x_01 * 128.0
        for i, (layer, qp) in enumerate(zip(self.layers(), self.qp)):
            w_q = round_ste(layer.weight / (2.0 ** qp["k_w"])).clamp(-127.0, 127.0)
            b_q = round_ste(layer.bias / (2.0 ** qp["m_out"])).clamp(-32768.0, 32767.0)
            s = qp["shift"]
            acc = F.conv2d(h, w_q, dilation=self.dilation) if i == 0 else F.linear(h, w_q)
            b_v = b_q.view(1, -1, 1, 1) if i == 0 else b_q
            # matches verilog's signed ((acc + half) >>> s)
            t = (floor_ste((acc + (1 << (s - 1))) / (1 << s)) if s > 0 else acc) + b_v
            if i == 0:
                h = F.max_pool2d(t.clamp(0.0, 255.0), self.pool, stride=self.pool).flatten(1)
            elif i == 1:
                h = t.clamp(0.0, 255.0)
            else:
                h = t
        # rescale back to float range for loss
        return h * (2.0 ** self.qp[-1]["m_out"])


# write int8 weights (w.mem) and int16 biases (b.mem) as hex for $readmemh
def export_mem(model: Net, out_dir: Path) -> tuple[Path, Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    w_all, b_all = [], []
    with torch.no_grad():
        for layer, qp in zip(model.layers(), model.qp):
            w_q = torch.round(layer.weight / (2.0 ** qp["k_w"])).clamp(-127, 127).to(torch.int64)
            b_q = torch.round(layer.bias / (2.0 ** qp["m_out"])).clamp(-32768, 32767).to(torch.int64)
            w_all.extend(w_q.cpu().numpy().ravel().tolist())
            b_all.extend(b_q.cpu().numpy().ravel().tolist())
    w_path, b_path = out_dir / "w.mem", out_dir / "b.mem"
    w_path.write_text("\n".join(f"{v & 0xFF:02x}" for v in w_all) + "\n")
    b_path.write_text("\n".join(f"{v & 0xFFFF:04x}" for v in b_all) + "\n")
    return w_path, b_path


# reload hex files and run pure-int64 math matching mac.sv + requant.sv
@torch.no_grad()
def verify_mem_int64(w_path: Path, b_path: Path, shifts: list[int], x_01: np.ndarray, y: np.ndarray):
    dilation = x_01.shape[-1] // 28
    conv_size, pool = 24 * dilation, 6 * dilation
    w = np.array([int(s, 16) - (256 if int(s, 16) >= 128 else 0) for s in w_path.read_text().split()], np.int64)
    b = np.array([int(s, 16) - (65536 if int(s, 16) >= 32768 else 0) for s in b_path.read_text().split()], np.int64)
    W0, W1, W2 = torch.from_numpy(w[:500].reshape(20, 25)), torch.from_numpy(w[500:8180].reshape(24, 320)), torch.from_numpy(w[8180:].reshape(10, 24))
    B0, B1, B2 = torch.from_numpy(b[:20]), torch.from_numpy(b[20:44]), torch.from_numpy(b[44:])

    def rq(acc: torch.Tensor, bias: torch.Tensor, s: int, relu: bool) -> torch.Tensor:
        t = (((acc + (1 << (s - 1))) >> s) if s > 0 else acc) + bias
        return torch.clamp(t, 0, 255) if relu else t

    correct, max_acc = 0, [0, 0, 0]
    for i in range(0, len(x_01), 512):
        h = torch.from_numpy(x_01[i : i + 512].astype(np.int64)) * 128
        cols = h.unfold(1, 4 * dilation + 1, 1).unfold(2, 4 * dilation + 1, 1)
        cols = cols[..., ::dilation, ::dilation].reshape(-1, 25)
        acc0 = (cols @ W0.t()).reshape(-1, conv_size, conv_size, 20).permute(0, 3, 1, 2)
        max_acc[0] = max(max_acc[0], int(acc0.abs().max()))
        h0 = rq(acc0, B0.view(1, 20, 1, 1), shifts[0], True)
        h0 = h0.unfold(2, pool, pool).unfold(3, pool, pool).reshape(-1, 20, 4, 4, pool * pool).max(dim=-1).values.reshape(-1, 320)
        acc1 = h0 @ W1.t()
        max_acc[1] = max(max_acc[1], int(acc1.abs().max()))
        h1 = rq(acc1, B1, shifts[1], True)
        acc2 = h1 @ W2.t()
        max_acc[2] = max(max_acc[2], int(acc2.abs().max()))
        out = rq(acc2, B2, shifts[2], False)
        correct += int((out.argmax(dim=1).numpy() == y[i : i + 512]).sum())

    return 100.0 * correct / len(x_01), max_acc


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data-dir", type=Path, default=Path("data"))
    p.add_argument("--out-dir", type=Path, default=Path("mem"))
    p.add_argument("--float-epochs", type=int, default=90)
    p.add_argument("--qat-epochs", type=int, default=60)
    p.add_argument("--batch-size", type=int, default=512)
    p.add_argument("--seed", type=int, default=4)
    p.add_argument("--resolution", type=int, choices=(28, 56), default=56)
    args = p.parse_args()

    # disable tf32 so bn fold stays exact on newer gpus
    torch.backends.cuda.matmul.allow_tf32 = False
    torch.backends.cudnn.allow_tf32 = False
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    dev = torch.device("cuda" if torch.cuda.is_available() else "cpu")

    tr_x_u8, tr_y_u8, te_x_u8, te_y_u8 = load_mnist(args.data_dir)
    tr_x = torch.from_numpy(tr_x_u8.astype(np.float32) / 255.0).unsqueeze(1).to(dev)
    tr_y = torch.from_numpy(tr_y_u8.astype(np.int64)).to(dev)
    te_bin = (te_x_u8 > int(0.30 * 255)).astype(np.uint8)
    if args.resolution == 56:
        tr_x = F.interpolate(tr_x, scale_factor=2, mode="bilinear", align_corners=False)
        te_x = torch.from_numpy(te_x_u8.astype(np.float32) / 255.0).unsqueeze(1)
        te_bin = (F.interpolate(te_x, scale_factor=2, mode="bilinear", align_corners=False)[:, 0] > 0.30).numpy().astype(np.uint8)

    model = Net(args.resolution).to(dev)
    N = len(tr_x)

    # STAGE 1: train in float32, then fold batchnorm and calibrate shifts
    opt = torch.optim.AdamW(model.parameters(), lr=3e-3, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.float_epochs)
    for _ in range(args.float_epochs):
        model.train()
        perm = torch.randperm(N, device=dev)
        for i in range(0, N, args.batch_size):
            idx = perm[i : i + args.batch_size]
            opt.zero_grad(set_to_none=True)
            F.cross_entropy(model.forward_float(augment(tr_x[idx])), tr_y[idx], label_smoothing=0.04).backward()
            opt.step()
        sched.step()

    model.fold_all_bn()
    model.calibrate(augment(tr_x[:5000]))
    model.qp[-1]["m_out"] += 7 - model.qp[-1]["shift"]
    model.qp[-1]["shift"] = 7

    # STAGE 2: quantization-aware training with fpga rounding sim
    opt_q = torch.optim.AdamW(model.parameters(), lr=8e-4, weight_decay=1e-4)
    sched_q = torch.optim.lr_scheduler.CosineAnnealingLR(opt_q, T_max=args.qat_epochs)
    for ep in range(args.qat_epochs):
        model.train()
        perm = torch.randperm(N, device=dev)
        for i in range(0, N, args.batch_size):
            idx = perm[i : i + args.batch_size]
            opt_q.zero_grad(set_to_none=True)
            F.cross_entropy(model.forward_qat(augment(tr_x[idx])), tr_y[idx], label_smoothing=0.02).backward()
            opt_q.step()
        sched_q.step()
        # freeze shifts for last 15 epochs so weights settle on fixed scales
        if ep < max(1, args.qat_epochs - 15):
            model.refresh_weight_scales()
            model.qp[-1]["m_out"] += 7 - model.qp[-1]["shift"]
            model.qp[-1]["shift"] = 7

    # STAGE 3: export .mem files and verify no mismatch vs int64 sim
    w_path, b_path = export_mem(model, args.out_dir)
    shifts = [q["shift"] for q in model.qp]
    assert shifts == [7, 7, 7], f"weights do not match the FPGA's fixed shifts: {shifts}"
    model.eval()
    with torch.no_grad():
        mb = torch.from_numpy(te_bin.astype(np.float32)).unsqueeze(1).to(dev)
        qat_acc = 100.0 * float((model.forward_qat(mb).argmax(dim=1).cpu().numpy() == te_y_u8).mean())
    int_acc, max_acc = verify_mem_int64(w_path, b_path, shifts, te_bin, te_y_u8)

    assert abs(qat_acc - int_acc) < 1e-6, f"QAT/int64 mismatch: {qat_acc} vs {int_acc}"
    assert all(v < (1 << 19) for v in max_acc), f"ACC_WIDTH=20 overflow: {max_acc}"
    print(f"Exported {w_path} (8420 B) & {b_path} (54 x int16)")
    print(f"Shifts: {shifts} | Max |acc|: {max_acc} | Binary MNIST int64 acc: {int_acc:.2f}%")


if __name__ == "__main__":
    main()
