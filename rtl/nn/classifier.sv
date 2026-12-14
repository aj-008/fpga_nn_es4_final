module classifier (
    input  logic       clk,
    input  logic       sys_rst, clear_pulse,
    input  logic       empty, dirty,
    input  logic [5:0] bb_minx, bb_maxx, bb_miny, bb_maxy,
    input  logic       src_px,
    output logic       copy_start,
    output logic [11:0] src_addr,
    output logic       have_pred,
    output logic [3:0] pred_digit, conf_bars
);
  // classifier states
  typedef enum logic [2:0] {
    C_IDLE,
    C_COPY,
    C_START,
    C_RUN,
    C_RANK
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

  // results shown on screen
  logic [3:0] rk;  // ranking index
  logic signed [15:0] best_s, second_s, rk_s;
  logic signed [16:0] margin;
  localparam int CONF_SHIFT = 2;  // logit margin per confidence bar = 4

  assign rk_s   = eng_scores[rk*16+:16];
  assign margin = {best_s[15], best_s} - {second_s[15], second_s};

  always_ff @(posedge clk) begin
    eng_start <= 1'b0;
    cp_v1     <= 1'b0;
    if (sys_rst || clear_pulse) begin
      cls_state  <= C_IDLE;
      have_pred  <= 1'b0;
      pred_digit <= 4'd0;
      conf_bars  <= 4'd0;
    end else begin
      case (cls_state)
        C_IDLE: begin
          if (empty) have_pred <= 1'b0;
          // confidence bars: lead of the best score over the runner-up
          if (margin < 0) conf_bars <= 4'd0;
          else if ((margin >>> CONF_SHIFT) >= 17'sd10) conf_bars <= 4'd10;
          else conf_bars <= 4'(margin >>> CONF_SHIFT);
          if (dirty && !empty) begin
            // shift = (55 - (min + max)) / 2, rounded down
            sh_x <= ($signed(7'd55) - $signed({1'b0, bb_minx} + {1'b0, bb_maxx})) >>> 1;
            sh_y <= ($signed(7'd55) - $signed({1'b0, bb_miny} + {1'b0, bb_maxy})) >>> 1;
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
            pred_digit <= eng_digit;
            best_s     <= eng_scores[eng_digit*16+:16];
            second_s   <= 16'sh8000;
            rk         <= 4'd0;
            cls_state  <= C_RANK;
          end
        end
        C_RANK: begin  // find the runner-up score
          if (rk != pred_digit && rk_s > second_s) second_s <= rk_s;
          if (rk == 4'd9) begin
            have_pred <= 1'b1;
            cls_state <= C_IDLE;
          end else begin
            rk <= rk + 4'd1;
          end
        end
        default: cls_state <= C_IDLE;
      endcase
    end
  end

endmodule
