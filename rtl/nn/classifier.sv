`include "rtl/types.svh"

module classifier (
    input  logic       clk,
    input  logic       sys_rst, clear_pulse,
    input  logic       empty, dirty,
    input  bounds_t    bounds,
    input  logic       src_px,
    output logic       copy_start,
    output logic [11:0] src_addr,
    output result_t    result
);
  // classifier states
  typedef enum logic [2:0] {
    C_IDLE,
    C_COPY,
    C_START,
    C_RUN,
    C_RANK,
    C_PUBLISH
  } cls_t;
  cls_t cls_state;

  assign copy_start = cls_state == C_IDLE && dirty && !empty;

  // centered canvas, written by the copy, read by the engine
  logic cen_we, cen_wdata;
  logic [11:0] cen_waddr, px_addr;
  logic px_data;
  canvas_ram centered (
      .clk(clk),
      .we(cen_we),
      .waddr(cen_waddr),
      .wdata(cen_wdata),
      .raddr(px_addr),
      .rdata(px_data)
  );

  logic signed [6:0] sh_x, sh_y;  // shift applied to the drawing
  logic [5:0] cx, cy;  // copy destination cell
  logic signed [7:0] sx, sy;  // copy source cell
  logic copy_last;
  logic cp_v1, cp_ok1, cp_last1;  // copy pipeline (RAM reads are slow)
  logic [11:0] cp_dst1;

  assign sx = $signed({2'b0, cx}) - sh_x;
  assign sy = $signed({2'b0, cy}) - sh_y;
  assign src_addr  = ({sy[5:0], 6'd0} - {3'd0, sy[5:0], 3'd0}) + {6'd0, sx[5:0]};
  assign copy_last = (cx == 6'd55) && (cy == 6'd55);

  assign cen_we    = cp_v1;
  assign cen_waddr = cp_dst1;
  assign cen_wdata = cp_ok1 & src_px;

  logic eng_start, eng_busy, eng_done;
  logic [  3:0] eng_digit;
  logic [159:0] eng_scores;
  nn_engine engine (
      .clk(clk),
      .reset(sys_rst),
      .start(eng_start),
      .busy(eng_busy),
      .done(eng_done),
      .px_addr(px_addr),
      .px_data(px_data),
      .digit(eng_digit),
      .scores(eng_scores)
  );

  logic [3:0] rk;
  logic signed [15:0] best_s, rk_s;
  logic signed [16:0] score_gap;
  logic [69:0] pending_bars;
  logic [6:0] bar_width;

  assign rk_s = eng_scores[rk*16+:16];
  assign score_gap = {best_s[15], best_s} - {rk_s[15], rk_s};
  assign bar_width = score_gap >= 17'sd128 ? 7'd0 : 7'd64 - 7'(score_gap >>> 1);

  always_ff @(posedge clk) begin
    eng_start <= 1'b0;
    cp_v1     <= 1'b0;
    if (sys_rst || clear_pulse) begin
      cls_state  <= C_IDLE;
      result.valid  <= 1'b0;
      result.digit <= 4'd0;
      result.bars <= '0;
    end else begin
      case (cls_state)
        C_IDLE: begin
          if (empty) result.valid <= 1'b0;
          if (dirty && !empty) begin
            // shift = (55 - (min + max)) / 2, rounded down
            sh_x <= ($signed(7'd55) - $signed({1'b0, bounds.min_x} + {1'b0, bounds.max_x})) >>> 1;
            sh_y <= ($signed(7'd55) - $signed({1'b0, bounds.min_y} + {1'b0, bounds.max_y})) >>> 1;
            cx <= 6'd0;
            cy <= 6'd0;
            cls_state <= C_COPY;
          end
        end
        C_COPY: begin
          // read source (cx - sh_x, cy - sh_y); write dest next cycle
          cp_v1    <= 1'b1;
          cp_ok1   <= (sx >= 0) && (sx < 56) && (sy >= 0) && (sy < 56);
          cp_dst1  <= ({cy, 6'd0} - {3'd0, cy, 3'd0}) + {6'd0, cx};
          cp_last1 <= copy_last;
          if (cx == 6'd55) begin
            cx <= 6'd0;
            cy <= cy + 6'd1;
          end else begin
            cx <= cx + 6'd1;
          end
          if (copy_last) cls_state <= C_START;
        end
        C_START: begin  // last copy write lands this cycle
          eng_start <= 1'b1;
          cls_state <= C_RUN;
        end
        C_RUN: begin
          if (eng_done) begin
            best_s     <= eng_scores[eng_digit*16+:16];
            rk         <= 4'd0;
            cls_state  <= C_RANK;
          end
        end
        C_RANK: begin
          pending_bars[rk*7+:7] <= bar_width;
          if (rk == 4'd9) cls_state <= C_PUBLISH;
          else rk <= rk + 4'd1;
        end
        C_PUBLISH: begin
          result.valid <= 1'b1;
          result.digit <= eng_digit;
          result.bars <= pending_bars;
          cls_state <= C_IDLE;
        end
        default: cls_state <= C_IDLE;
      endcase
    end
  end

endmodule
