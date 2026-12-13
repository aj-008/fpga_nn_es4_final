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

  localparam int W_DEPTH = 8420;
  localparam int B_DEPTH = 54;
  localparam int ACC_WIDTH = 20;

  localparam logic [13:0] W_OFF_FC1 = 14'd500;
  localparam logic [13:0] W_OFF_FC2 = 14'd8180;
  localparam logic [5:0] B_OFF_FC1 = 6'd20;
  localparam logic [5:0] B_OFF_FC2 = 6'd44;
  localparam logic [8:0] ACT_FC1 = 9'd320;  // 0..319: conv+pool, 320..343: fc1

  typedef enum logic [3:0] {
    S_IDLE,
    S_TILE_PRIME,  // prefetch pixel 0 of 10x10 patch
    S_TILE_LOAD,   // load 10x10 binary patch into tile
    S_TILE_LAST,   // capture final pixel 99
    S_PRIME,  // prefetch tap 0 (1-cycle rom/ram latency)
    S_MAC,    // mac taps 0..k-2 while fetching 1..k-1
    S_WAIT,   // mac final tap k-1
    S_RQ,     // register requant output (timing)
    S_WRITE,
    S_DONE
  } state_t;

  state_t       state;
  logic   [1:0] layer;
  logic         first_mac;

  // layer 0 counters and 18-lane (3x6 half-tile) parallel conv state
  logic   [4:0] oc;  // filter 0..19
  logic [1:0] py, px;  // pool cell 0..3
  logic half;  // 0: rows 0..2, 1: rows 3..5
  logic [3:0] ty, tx;  // 10x10 tile load 0..9
  logic [2:0] ky, kx;  // 5x5 kernel 0..4
  logic [2:0] ky_mac, kx_mac;  // 1-cycle delayed tap aligned with w_data
  logic [2:0] pool_r;  // maxpool step 0..5: rows 0..2 reduced (2 stages), merged, written
  logic [99:0] tile;
  logic signed [12:0] conv_acc[0:17];
  logic signed [12:0] pool_max;

  // fc counters
  logic [4:0] n;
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
  logic signed [15:0] y, y_q;  // y_q: y registered in S_RQ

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
      .acc (acc_out),
      .bias(b_data),
      .relu(layer != 2'd2),
      .y   (y)
  );

  logic signed [15:0] best;

  logic [4:0] img_y, img_x;
  logic signed [12:0] row_max, next_pool_max, row_max_q;
  logic signed [12:0] m01, m23, m45, m01_q, m23_q, m45_q;
  logic signed [16:0] conv_sum;
  logic        [ 7:0] pool_out;
  logic               last_tap;
  int                 c_idx;

  // max of the 6 accumulators in row r, as a compare tree
  function automatic logic signed [12:0] smax(input logic signed [12:0] a,
                                              input logic signed [12:0] b);
    smax = (a > b) ? a : b;
  endfunction
  // stage A: pairwise maxes of row r (registered as m01_q, m23_q, m45_q)
  always_comb begin
    case (pool_r[1:0])
      2'd0: begin
        m01 = smax(conv_acc[0], conv_acc[1]);
        m23 = smax(conv_acc[2], conv_acc[3]);
        m45 = smax(conv_acc[4], conv_acc[5]);
      end
      2'd1: begin
        m01 = smax(conv_acc[6], conv_acc[7]);
        m23 = smax(conv_acc[8], conv_acc[9]);
        m45 = smax(conv_acc[10], conv_acc[11]);
      end
      default: begin
        m01 = smax(conv_acc[12], conv_acc[13]);
        m23 = smax(conv_acc[14], conv_acc[15]);
        m45 = smax(conv_acc[16], conv_acc[17]);
      end
    endcase
  end

  // compute read/write addresses, mac inputs, and pool max for the current cycle
  always_comb begin
    // valid 5x5 stays in 0..27, no padding needed
    img_y   = {1'b0, py, 2'b00} + {2'b00, py, 1'b0} + {1'b0, ty};  // py*6 + ty
    img_x   = {1'b0, px, 2'b00} + {2'b00, px, 1'b0} + {1'b0, tx};  // px*6 + tx
    px_addr = {5'b0, img_y} * 10'd28 + {5'b0, img_x};

    case (layer)
      2'd0: begin
        w_addr      = {9'b0, oc} * 14'd25 + {11'b0, ky} * 14'd5 + {11'b0, kx};
        b_addr      = {1'b0, oc};
        act_rd_addr = 9'd0;
        last_tap    = (ky == 3'd4) && (kx == 3'd4);
      end
      2'd1: begin
        w_addr      = W_OFF_FC1 + {9'b0, n} * 14'd320 + {5'b0, i};
        b_addr      = B_OFF_FC1 + {1'b0, n};
        act_rd_addr = i;
        last_tap    = (i == 9'd319);
      end
      default: begin
        w_addr      = W_OFF_FC2 + {9'b0, n} * 14'd24 + {5'b0, i};
        b_addr      = B_OFF_FC2 + {1'b0, n};
        act_rd_addr = ACT_FC1 + i;
        last_tap    = (i == 9'd23);
      end
    endcase

    mac_en  = (layer != 2'd0) && ((state == S_MAC) || (state == S_WAIT));
    mac_clr = (state == S_MAC) && first_mac;

    // max raw accumulators first, then add bias and clamp once (monotonic)
    // pipelined for timing: pair maxes of row pool_r (step A), row max (step B,
    // registered as row_max_q), merged into pool_max, bias+clamp at the end
    row_max = smax(smax(m01_q, m23_q), m45_q);
    if (!half && pool_r == 3'd2) next_pool_max = row_max_q;
    else next_pool_max = (row_max_q > pool_max) ? row_max_q : pool_max;

    conv_sum = {{4{pool_max[12]}}, pool_max} + {b_data[15], b_data};
    if (conv_sum < 17'sd0) pool_out = 8'd0;
    else if (conv_sum > 17'sd255) pool_out = 8'd255;
    else pool_out = conv_sum[7:0];

    act_we      = 1'b0;
    act_wr_addr = 9'd0;
    act_wr_data = 8'd0;
    if (state == S_WRITE) begin
      if (layer == 2'd0 && half && pool_r == 3'd5) begin
        act_we      = 1'b1;
        act_wr_addr = {oc, py, px};
        act_wr_data = pool_out;
      end else if (layer == 2'd1) begin
        act_we      = 1'b1;
        act_wr_addr = ACT_FC1 + {4'b0, n};
        act_wr_data = y_q[7:0];
      end
    end
  end

  // shared row select + 18-lane conditional adds for layer 0 (1-bit input cancels >>> 7)
  logic signed [12:0] w_ext;
  logic [9:0] cur_row[0:2];     // registered: the 3 tile rows for the current ky
  logic px_bit;
  int r_idx, col_idx;

  assign w_ext = {{5{w_data[7]}}, w_data};

  // row idx (0..9) of the 10x10 tile
  function automatic logic [9:0] tile_row(input logic [3:0] idx);
    case (idx)
      4'd0: tile_row = tile[9:0];
      4'd1: tile_row = tile[19:10];
      4'd2: tile_row = tile[29:20];
      4'd3: tile_row = tile[39:30];
      4'd4: tile_row = tile[49:40];
      4'd5: tile_row = tile[59:50];
      4'd6: tile_row = tile[69:60];
      4'd7: tile_row = tile[79:70];
      4'd8: tile_row = tile[89:80];
      default: tile_row = tile[99:90];
    endcase
  endfunction

  always_ff @(posedge clk) begin
    if (layer == 2'd0 && (state == S_MAC || state == S_WAIT)) begin
      for (r_idx = 0; r_idx < 3; r_idx = r_idx + 1) begin
        for (col_idx = 0; col_idx < 6; col_idx = col_idx + 1) begin
          px_bit = cur_row[r_idx][col_idx[3:0]+{1'b0, kx_mac}];
          if (state == S_MAC && first_mac) begin
            conv_acc[r_idx*6+col_idx] <= px_bit ? w_ext : 13'sd0;
          end else if (px_bit) begin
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
      layer     <= 2'd0;
      first_mac <= 1'b0;
      oc        <= 5'd0;
      py        <= 2'd0;
      px        <= 2'd0;
      half      <= 1'b0;
      ty        <= 4'd0;
      tx        <= 4'd0;
      ky        <= 3'd0;
      kx        <= 3'd0;
      ky_mac    <= 3'd0;
      kx_mac    <= 3'd0;
      pool_r    <= 3'd0;
      pool_max  <= 13'sd0;
      row_max_q <= 13'sd0;
      tile      <= '0;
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
            half     <= 1'b0;
            ty       <= 4'd0;
            tx       <= 4'd0;
            ky       <= 3'd0;
            kx       <= 3'd0;
            pool_r   <= 3'd0;
            pool_max <= 13'sd0;
            n        <= 5'd0;
            i        <= 9'd0;
            best     <= 16'sd0;
            digit    <= 4'd0;
            scores   <= '0;
            state    <= S_TILE_PRIME;
          end
        end

        S_TILE_PRIME: begin
          tx    <= 4'd1;
          state <= S_TILE_LOAD;
        end

        S_TILE_LOAD: begin
          tile <= {px_data, tile[99:1]};
          if (ty == 4'd9 && tx == 4'd9) begin
            state <= S_TILE_LAST;
          end else if (tx == 4'd9) begin
            tx <= 4'd0;
            ty <= ty + 4'd1;
          end else begin
            tx <= tx + 4'd1;
          end
        end

        S_TILE_LAST: begin
          tile  <= {px_data, tile[99:1]};
          oc    <= 5'd0;
          half  <= 1'b0;
          ky    <= 3'd0;
          kx    <= 3'd0;
          state <= S_PRIME;
        end

        S_PRIME: begin
          // tap 0 latched on this edge
          first_mac <= 1'b1;
          if (layer == 2'd0) begin
            ky_mac     <= 3'd0;
            kx_mac     <= 3'd0;
            // rows (half ? 3 : 0) + 0..2, registered alongside ky_mac (timing)
            cur_row[0] <= tile_row((half ? 4'd3 : 4'd0) + 4'd0);
            cur_row[1] <= tile_row((half ? 4'd3 : 4'd0) + 4'd1);
            cur_row[2] <= tile_row((half ? 4'd3 : 4'd0) + 4'd2);
            kx         <= 3'd1;
          end else begin
            i <= 9'd1;
          end
          state <= S_MAC;
        end

        S_MAC: begin
          first_mac <= 1'b0;
          if (layer == 2'd0) begin
            ky_mac <= ky;
            kx_mac <= kx;
            cur_row[0] <= tile_row((half ? 4'd3 : 4'd0) + {1'b0, ky} + 4'd0);
            cur_row[1] <= tile_row((half ? 4'd3 : 4'd0) + {1'b0, ky} + 4'd1);
            cur_row[2] <= tile_row((half ? 4'd3 : 4'd0) + {1'b0, ky} + 4'd2);
          end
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
          state  <= S_RQ;
        end

        S_RQ: begin
          y_q   <= y;
          state <= S_WRITE;
        end

        S_WRITE: begin
          if (layer == 2'd0) begin
            // step 0..2: pair maxes; 1..3: row max; 2..4: merge into pool_max; 5: write
            m01_q     <= m01;
            m23_q     <= m23;
            m45_q     <= m45;
            row_max_q <= row_max;
            if (pool_r >= 3'd2 && pool_r <= 3'd4) pool_max <= next_pool_max;
            if (pool_r < 3'd5) begin
              pool_r <= pool_r + 3'd1;
            end else begin
              ky <= 3'd0;
              kx <= 3'd0;
              if (!half) begin
                half  <= 1'b1;
                state <= S_PRIME;
              end else begin
                half <= 1'b0;
                if (oc < 5'd19) begin
                  oc    <= oc + 5'd1;
                  state <= S_PRIME;
                end else begin
                  oc <= 5'd0;
                  ty <= 4'd0;
                  tx <= 4'd0;
                  if (px < 2'd3) begin
                    px    <= px + 2'd1;
                    state <= S_TILE_PRIME;
                  end else begin
                    px <= 2'd0;
                    if (py < 2'd3) begin
                      py    <= py + 2'd1;
                      state <= S_TILE_PRIME;
                    end else begin
                      py    <= 2'd0;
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
            scores[n*16+:16] <= y_q;
            if (n == 5'd0 || y_q > best) begin
              best  <= y_q;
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
