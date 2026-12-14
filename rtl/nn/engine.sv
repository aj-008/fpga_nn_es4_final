// layer 0: dilated conv 5x5 (1->20) + relu + 12x12 maxpool -> 320
// layer 1: fc 320->24 + relu
// layer 2: fc 24->10 (int16 logits + argmax)
// expects 1-cycle synchronous read on px_data (bbox-centered by canvas reader)
module nn_engine (
    input  logic             clk,
    input  logic             reset,
    input  logic             start,
    output logic             busy,
    output logic             done,
    output logic [     11:0] px_addr,  // y*56 + x
    input  logic             px_data,  // 1-cycle sync read
    output logic [      3:0] digit,
    output logic [10*16-1:0] scores
);

  localparam int W_DEPTH = 8420;
  localparam int B_DEPTH = 54;
  localparam int ACC_WIDTH = 20;

  localparam logic [13:0] W_OFF_FC1 = 14'd500;
  localparam logic [5:0] B_OFF_FC1 = 6'd20;
  localparam logic [8:0] ACT_FC1 = 9'd320;  // 0..319: conv+pool, 320..343: fc1

  typedef enum logic [3:0] {
    S_IDLE,
    S_TILE_PRIME,  // prefetch pixel 0 of 10x10 patch
    S_TILE_LOAD,   // load 10x10 binary patch into tile
    S_TILE_LAST,   // capture final pixel 99
    S_PRIME,  // prefetch tap 0 (1-cycle rom/ram latency)
    S_MAC,    // mac taps 0..k-2 while fetching 1..k-1
    S_WAIT,   // mac final tap k-1
    S_DRAIN,  // finish the registered dense product
    S_WRITE,
    S_DONE
  } state_t;

  state_t       state;
  logic   [1:0] layer;
  logic         first_mac;

  // layer 0 counters and 18-lane (3x6 half-tile) parallel conv state
  logic [3:0] pool_cell;  // 4x4 pooled output position
  logic [1:0] phase;  // four interleaved 28x28 grids share the convolution datapath
  logic half;  // 0: rows 0..2, 1: rows 3..5
  logic [3:0] ty, tx;  // 10x10 tile load 0..9
  logic [2:0] ky, kx;  // 5x5 kernel 0..4
  logic [2:0] pool_r;  // pool phases 0..4; dense result phases 0..1
  logic [99:0] tile;
  logic signed [12:0] conv_acc[0:17];
  logic signed [12:0] pool_max;

  // Output and dense-input counters
  logic [4:0] n;  // convolution filter or dense output neuron
  logic [8:0] i;
  logic [$clog2(W_DEPTH)-1:0] w_addr;
  logic [$clog2(B_DEPTH)-1:0] b_addr;
  logic signed [7:0] w_data;
  logic signed [15:0] b_data;

  // weight and bias roms loaded from mem/*.mem
  rom #(
      .WIDTH(8),
      .DEPTH(W_DEPTH),
      .FILE ("mem/w.mem")
  ) u_wrom (
      .clk (clk),
      .addr(w_addr),
      .data(w_data)
  );

  rom #(
      .WIDTH(16),
      .DEPTH(B_DEPTH),
      .FILE ("mem/b.mem")
  ) u_brom (
      .clk (clk),
      .addr(b_addr),
      .data(b_data)
  );

  // sync read so this infers 1 ebr block
  logic [7:0] act_mem[0:511];
  logic [8:0] act_rd_addr, act_wr_addr;
  logic [7:0] act_rd_data, act_wr_data;
  logic act_we;

  // scratchpad ram storing layer 0 and layer 1 outputs (1-cycle sync read)
  always_ff @(posedge clk) begin
    if (act_we) act_mem[act_wr_addr] <= act_wr_data;
    act_rd_data <= act_mem[act_rd_addr];
  end

  // model shifts are [7, 7, 7], matching requant.sv
  logic mac_en, mac_clr;
  logic signed [ACC_WIDTH-1:0] acc_out;
  logic signed [15:0] y;

  // shared multiply-accumulate and shift+bias+relu datapath
  mac #(
      .IN_WIDTH (8),
      .ACC_WIDTH(ACC_WIDTH)
  ) u_mac (
      .clk    (clk),
      .en     (mac_en),
      .clr_acc(mac_clr),
      .a      (act_rd_data),
      .b      (w_data),
      .acc_out(acc_out)
  );

  requant u_rq (
      .clk (clk),
      .acc (layer == 2'd0 ? {pool_max, 7'b0} : acc_out),  // undo the dense scale for pooled sums
      .bias(b_data),
      .relu(layer != 2'd2),
      .y   (y)
  );

  logic signed [15:0] best;

  logic [11:0] tile_base, next_phase_base;
  logic signed [12:0] pairs[0:8], row_max[0:2];
  logic signed [12:0] next_pool_max;
  logic               last_tap;

  function automatic logic signed [12:0] smax(input logic signed [12:0] a,
                                              input logic signed [12:0] b);
    smax = (a > b) ? a : b;
  endfunction

  assign next_phase_base = phase == 2'd0 ? 12'd1 : phase == 2'd1 ? 12'd56 : 12'd57;

  // compute read/write addresses, mac inputs, and pool max for the current cycle
  always_comb begin
    act_rd_addr = layer == 2'd0 ? {n, pool_cell} : layer == 2'd2 ? ACT_FC1 + i : i;
    if (layer == 2'd0) last_tap = ky == 3'd4 && kx == 3'd4;
    else last_tap = i == (layer == 2'd1 ? 9'd319 : 9'd23);

    mac_en  = (layer != 2'd0) && ((state == S_MAC) || (state == S_WAIT));
    mac_clr = (state == S_MAC) && first_mac;

    next_pool_max = smax(smax(row_max[0], row_max[1]),
                         smax(row_max[2], half ? pool_max : -13'sd4096));
    act_we      = 1'b0;
    act_wr_addr = 9'd0;
    act_wr_data = 8'd0;
    if (state == S_WRITE) begin
      if (layer == 2'd0 && half && pool_r == 3'd4) begin
        act_we      = 1'b1;
        act_wr_addr = {n, pool_cell};
        act_wr_data = phase != 2'd0 && act_rd_data > y[7:0] ? act_rd_data : y[7:0];
      end else if (layer == 2'd1 && pool_r == 3'd1) begin
        act_we      = 1'b1;
        act_wr_addr = ACT_FC1 + {4'b0, n};
        act_wr_data = y[7:0];
      end
    end
  end

  // shared row select + 18-lane conditional adds for layer 0 (1-bit input cancels >>> 7)
  logic signed [12:0] w_ext;
  logic [9:0] cur_row[0:2];
  logic [17:0] conv_pixels;
  int r_sel, r_idx, col_idx;

  assign w_ext = {{5{w_data[7]}}, w_data};

  always_comb begin
    for (r_sel = 0; r_sel < 3; r_sel = r_sel + 1) begin
      case ({half, ky})
        4'd0: cur_row[r_sel] = tile[r_sel*10+0+:10];
        4'd1: cur_row[r_sel] = tile[r_sel*10+10+:10];
        4'd2: cur_row[r_sel] = tile[r_sel*10+20+:10];
        4'd3: cur_row[r_sel] = tile[r_sel*10+30+:10];
        4'd4: cur_row[r_sel] = tile[r_sel*10+40+:10];
        4'd8: cur_row[r_sel] = tile[r_sel*10+30+:10];
        4'd9: cur_row[r_sel] = tile[r_sel*10+40+:10];
        4'd10: cur_row[r_sel] = tile[r_sel*10+50+:10];
        4'd11: cur_row[r_sel] = tile[r_sel*10+60+:10];
        4'd12: cur_row[r_sel] = tile[r_sel*10+70+:10];
        default: cur_row[r_sel] = '0;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (layer == 2'd0 && (state == S_PRIME || state == S_MAC)) begin
      for (int r = 0; r < 3; r++)
        for (int c = 0; c < 6; c++)
          conv_pixels[r*6+c] <= cur_row[r][c[3:0] + {1'b0, kx}];
    end
    if (layer == 2'd0 && (state == S_MAC || state == S_WAIT)) begin
      for (r_idx = 0; r_idx < 3; r_idx = r_idx + 1) begin
        for (col_idx = 0; col_idx < 6; col_idx = col_idx + 1) begin
          if (state == S_MAC && first_mac) begin
            conv_acc[r_idx*6+col_idx] <= conv_pixels[r_idx*6+col_idx] ? w_ext : 13'sd0;
          end else if (conv_pixels[r_idx*6+col_idx]) begin
            conv_acc[r_idx*6+col_idx] <= conv_acc[r_idx*6+col_idx] + w_ext;
          end
        end
      end
    end
  end

  // advance FSM state, loop counters, pool_max, scores, and argmax on each clock
  always_ff @(posedge clk) begin
    if (reset) begin
      state     <= S_IDLE;
      px_addr   <= '0;
      digit     <= '0;
      scores    <= '0;
    end else begin
      case (state)
        S_IDLE: begin
          if (start) begin
            layer    <= 2'd0;
            w_addr   <= '0;
            b_addr   <= '0;
            px_addr  <= '0;
            tile_base <= '0;
            pool_cell <= 4'd0;
            phase    <= 2'd0;
            half     <= 1'b0;
            ty       <= 4'd0;
            ky       <= 3'd0;
            kx       <= 3'd0;
            n        <= 5'd0;
            i        <= 9'd0;
            digit    <= 4'd0;
            scores   <= '0;
            state    <= S_TILE_PRIME;
          end
        end

        S_TILE_PRIME: begin
          px_addr <= px_addr + 12'd2;
          tx    <= 4'd1;
          state <= S_TILE_LOAD;
        end

        S_TILE_LOAD: begin
          tile  <= {px_data, tile[99:1]};
          if (ty == 4'd9 && tx == 4'd9) begin
            state <= S_TILE_LAST;
          end else if (tx == 4'd9) begin
            px_addr <= px_addr + 12'd94;
            tx <= 4'd0;
            ty <= ty + 4'd1;
          end else begin
            px_addr <= px_addr + 12'd2;
            tx <= tx + 4'd1;
          end
        end

        S_TILE_LAST: begin
          tile  <= {px_data, tile[99:1]};
          state <= S_PRIME;
        end

        S_PRIME: begin
          w_addr <= w_addr + 14'd1;
          // tap 0 latched on this edge
          first_mac <= 1'b1;
          if (layer == 2'd0) begin
            kx         <= 3'd1;
          end else begin
            i <= 9'd1;
          end
          state <= S_MAC;
        end

        S_MAC: begin
          w_addr <= w_addr + 14'd1;
          first_mac <= 1'b0;
          if (last_tap) begin
            state <= S_WAIT;
          end else if (layer == 2'd0) begin
            if (kx == 3'd4) begin
              kx <= 3'd0;
              ky <= ky + 3'd1;
            end else begin
              kx <= kx + 3'd1;
            end
          end else begin
            i <= i + 9'd1;
          end
        end

        S_WAIT: begin
          pool_r <= 3'd0;
          if (layer == 2'd0) state <= S_WRITE;
          else state <= S_DRAIN;
        end

        S_DRAIN: state <= S_WRITE;

        S_WRITE: begin
          if (layer == 2'd0) begin
            if (pool_r == 3'd0) begin
              for (int r = 0; r < 9; r++)
                pairs[r] <= smax(conv_acc[r*2], conv_acc[r*2+1]);
            end else if (pool_r == 3'd1) begin
              for (int r = 0; r < 3; r++)
                row_max[r] <= smax(smax(pairs[r*3], pairs[r*3+1]), pairs[r*3+2]);
            end else if (pool_r == 3'd2) begin
              pool_max <= next_pool_max;
            end
            if (pool_r < 3'd4) begin
              pool_r <= pool_r + 3'd1;
            end else begin
              ky <= 3'd0;
              kx <= 3'd0;
              if (!half) begin
                w_addr <= w_addr - 14'd25;
                half  <= 1'b1;
                state <= S_PRIME;
              end else begin
                half <= 1'b0;
                if (n < 5'd19) begin
                  b_addr <= b_addr + 6'd1;
                  n    <= n + 5'd1;
                  state <= S_PRIME;
                end else begin
                  w_addr <= '0;
                  b_addr <= '0;
                  n <= 5'd0;
                  ty <= 4'd0;
                  if (pool_cell != 4'd15) begin
                    tile_base <= tile_base + (pool_cell[1:0] == 2'd3 ? 12'd636 : 12'd12);
                    px_addr <= tile_base + (pool_cell[1:0] == 2'd3 ? 12'd636 : 12'd12);
                    pool_cell <= pool_cell + 4'd1;
                    state <= S_TILE_PRIME;
                  end else if (phase != 2'd3) begin
                    phase <= phase + 2'd1;
                    tile_base <= next_phase_base;
                    px_addr <= next_phase_base;
                    pool_cell <= 4'd0;
                    state <= S_TILE_PRIME;
                  end else begin
                    w_addr <= W_OFF_FC1;
                    b_addr <= B_OFF_FC1;
                    layer <= 2'd1;
                    i <= 9'd0;
                    state <= S_PRIME;
                  end
                end
              end
            end
          end else if (pool_r == 3'd0) begin
            pool_r <= 3'd1;
          end else if (layer == 2'd1) begin
            b_addr <= b_addr + 6'd1;
            i <= 9'd0;
            if (n < 5'd23) begin
              n     <= n + 5'd1;
              state <= S_PRIME;
            end else begin
              layer <= 2'd2;
              n     <= 5'd0;
              state <= S_PRIME;
            end
          end else begin
            b_addr <= b_addr + 6'd1;
            scores[n*16+:16] <= y;
            if (n == 5'd0 || y > best) begin
              best  <= y;
              digit <= n[3:0];
            end
            i <= 9'd0;
            if (n < 5'd9) begin
              n     <= n + 5'd1;
              state <= S_PRIME;
            end else begin
              state <= S_DONE;
            end
          end
        end

        S_DONE: begin
          if (!start) state <= S_IDLE;
        end

        default: state <= S_IDLE;
      endcase
    end
  end

  assign busy = (state != S_IDLE) && (state != S_DONE);
  assign done = (state == S_DONE);

endmodule
