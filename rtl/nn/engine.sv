// layer 0: conv 5x5 (1->20) + relu + 6x6 maxpool -> 320
// layer 1: fc 320->24 + relu
// layer 2: fc 24->10 (int16 logits + argmax)
// expects 1-cycle synchronous read on px_data (bbox-centered by canvas reader)
module nn_engine (
    input  logic             clk,
    input  logic             reset,
    input  logic             start,
    output logic             busy,
    output logic             done,
    output logic [      9:0] px_addr,  // y*28 + x
    input  logic             px_data,  // 1-cycle sync read
    output logic [      3:0] digit,
    output logic [10*16-1:0] scores
);

  localparam int W_DEPTH   = 8420;
  localparam int B_DEPTH   = 54;
  localparam int ACC_WIDTH = 20;

  localparam logic [13:0] W_OFF_FC1 = 14'd500;
  localparam logic [13:0] W_OFF_FC2 = 14'd8180;
  localparam logic [ 5:0] B_OFF_FC1 = 6'd20;
  localparam logic [ 5:0] B_OFF_FC2 = 6'd44;
  localparam logic [ 8:0] ACT_FC1   = 9'd320;  // 0..319: conv+pool, 320..343: fc1

  typedef enum logic [2:0] {
    S_IDLE,
    S_PRIME,  // prefetch tap 0 (1-cycle rom/ram latency)
    S_MAC,    // mac taps 0..k-2 while fetching 1..k-1
    S_WAIT,   // mac final tap k-1
    S_WRITE,
    S_DONE
  } state_t;

  state_t state;
  logic [1:0] layer;
  logic first_mac;

  // layer 0 counters
  logic [4:0] oc;       // filter 0..19
  logic [1:0] py, px;   // pool cell 0..3
  logic [2:0] my, mx;   // 6x6 pool offset 0..5
  logic [2:0] ky, kx;   // 5x5 kernel 0..4
  logic [7:0] pool_max;

  // fc counters
  logic [4:0] n;
  logic [8:0] i;
  logic [$clog2(W_DEPTH)-1:0] w_addr;
  logic [$clog2(B_DEPTH)-1:0] b_addr;
  logic signed [ 7:0] w_data;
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
  logic       act_we;

  // scratchpad ram storing layer 0 and layer 1 outputs (1-cycle sync read)
  always_ff @(posedge clk) begin
    if (act_we) act_mem[act_wr_addr] <= act_wr_data;
    act_rd_data <= act_mem[act_rd_addr];
  end

  // model shifts are [7, 7, 7], matching requant.sv
  logic                        mac_en, mac_clr;
  logic        [          7:0] mac_a;
  logic signed [ACC_WIDTH-1:0] acc_out;
  logic signed [         15:0] y;

  // shared multiply-accumulate and shift+bias+relu datapath
  mac #(
      .IN_WIDTH (8),
      .ACC_WIDTH(ACC_WIDTH)
  ) u_mac (
      .clk    (clk),
      .en     (mac_en),
      .clr_acc(mac_clr),
      .a      (mac_a),
      .b      (w_data),
      .acc_out(acc_out)
  );

  requant u_rq (
      .acc (acc_out),
      .bias(b_data),
      .relu(layer != 2'd2),
      .y   (y)
  );

  logic signed [15:0] best;

  logic [4:0] img_y, img_x;
  logic [7:0] next_pool_max;
  logic       last_tap;

  // compute read/write addresses, mac inputs, and pool max for the current cycle
  always_comb begin
    // valid 5x5 stays in 0..27, no padding needed
    img_y   = {1'b0, py, 2'b00} + {2'b00, py, 1'b0} + {2'b00, my} + {2'b00, ky};  // py*6 + my + ky
    img_x   = {1'b0, px, 2'b00} + {2'b00, px, 1'b0} + {2'b00, mx} + {2'b00, kx};  // px*6 + mx + kx
    px_addr = {5'b0, img_y} * 10'd28 + {5'b0, img_x};

    case (layer)
      2'd0: begin
        w_addr      = {9'b0, oc} * 14'd25 + {11'b0, ky} * 14'd5 + {11'b0, kx};
        b_addr      = {1'b0, oc};
        act_rd_addr = 9'd0;
        // 1-bit pixel as 0 or 128 (scale 2^-7)
        mac_a       = {px_data, 7'b0};
        last_tap    = (ky == 3'd4) && (kx == 3'd4);
      end
      2'd1: begin
        w_addr      = W_OFF_FC1 + {9'b0, n} * 14'd320 + {5'b0, i};
        b_addr      = B_OFF_FC1 + {1'b0, n};
        act_rd_addr = i;
        mac_a       = act_rd_data;
        last_tap    = (i == 9'd319);
      end
      default: begin
        w_addr      = W_OFF_FC2 + {9'b0, n} * 14'd24 + {5'b0, i};
        b_addr      = B_OFF_FC2 + {1'b0, n};
        act_rd_addr = ACT_FC1 + i;
        mac_a       = act_rd_data;
        last_tap    = (i == 9'd23);
      end
    endcase

    mac_en  = (state == S_MAC) || (state == S_WAIT);
    mac_clr = (state == S_MAC) && first_mac;

    // on-the-fly 6x6 maxpool
    if (my == 3'd0 && mx == 3'd0) next_pool_max = y[7:0];
    else next_pool_max = (y[7:0] > pool_max) ? y[7:0] : pool_max;

    act_we      = 1'b0;
    act_wr_addr = 9'd0;
    act_wr_data = 8'd0;
    if (state == S_WRITE) begin
      if (layer == 2'd0 && my == 3'd5 && mx == 3'd5) begin
        act_we      = 1'b1;
        act_wr_addr = {oc, py, px};
        act_wr_data = next_pool_max;
      end else if (layer == 2'd1) begin
        act_we      = 1'b1;
        act_wr_addr = ACT_FC1 + {4'b0, n};
        act_wr_data = y[7:0];
      end
    end
  end

  // advance FSM state, loop counters, pool_max, scores, and argmax on each clock
  always_ff @(posedge clk) begin
    if (reset) begin
      state     <= S_IDLE;
      layer     <= 2'd0;
      first_mac <= 1'b0;
      oc        <= 5'd0;
      py        <= 2'd0;
      px        <= 2'd0;
      my        <= 3'd0;
      mx        <= 3'd0;
      ky        <= 3'd0;
      kx        <= 3'd0;
      pool_max  <= 8'd0;
      n         <= 5'd0;
      i         <= 9'd0;
      best      <= 16'sd0;
      digit     <= 4'd0;
      scores    <= '0;
    end else begin
      case (state)
        S_IDLE: begin
          if (start) begin
            layer    <= 2'd0;
            oc       <= 5'd0;
            py       <= 2'd0;
            px       <= 2'd0;
            my       <= 3'd0;
            mx       <= 3'd0;
            ky       <= 3'd0;
            kx       <= 3'd0;
            pool_max <= 8'd0;
            n        <= 5'd0;
            i        <= 9'd0;
            best     <= 16'sd0;
            digit    <= 4'd0;
            scores   <= '0;
            state    <= S_PRIME;
          end
        end

        S_PRIME: begin
          // tap 0 latched on this edge
          first_mac <= 1'b1;
          if (layer == 2'd0) kx <= 3'd1;
          else i <= 9'd1;
          state <= S_MAC;
        end

        S_MAC: begin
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
          state <= S_WRITE;
        end

        S_WRITE: begin
          if (layer == 2'd0) begin
            pool_max <= next_pool_max;
            ky       <= 3'd0;
            kx       <= 3'd0;
            if (mx < 3'd5) begin
              mx    <= mx + 3'd1;
              state <= S_PRIME;
            end else begin
              mx <= 3'd0;
              if (my < 3'd5) begin
                my    <= my + 3'd1;
                state <= S_PRIME;
              end else begin
                my <= 3'd0;
                if (px < 2'd3) begin
                  px    <= px + 2'd1;
                  state <= S_PRIME;
                end else begin
                  px <= 2'd0;
                  if (py < 2'd3) begin
                    py    <= py + 2'd1;
                    state <= S_PRIME;
                  end else begin
                    py <= 2'd0;
                    if (oc < 5'd19) begin
                      oc    <= oc + 5'd1;
                      state <= S_PRIME;
                    end else begin
                      layer <= 2'd1;
                      n     <= 5'd0;
                      i     <= 9'd0;
                      state <= S_PRIME;
                    end
                  end
                end
              end
            end
          end else if (layer == 2'd1) begin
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
