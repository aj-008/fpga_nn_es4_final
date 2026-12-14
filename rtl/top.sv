module top (
    input  logic       osc,     // 12 MHz oscillator
    input  logic       rst,     // reset button
    input  logic       cmp_x,   // LM339 outputs
    input  logic       cmp_y,
    input  logic       joy_sw,  // joystick SW
    output logic       fb_x,    // to 15kOhm -> RC nodes
    output logic       fb_y,
    output logic       hsync,
    vsync,
    output logic [5:0] rgb
);
  // Clock and reset
  logic clk, locked;
  mypll freqfix (
      .clock_in(osc),
      .clock_out(clk),
      .locked(locked)
  );

  // ff sync for the reset button
  logic rst_s1 = 1'b0, rst_s2 = 1'b0;
  always_ff @(posedge clk) begin
    rst_s1 <= ~rst;
    rst_s2 <= rst_s1;
  end

  // por: power-on reset is held until the PLL locks
  logic [3:0] por_cnt = 4'd0;
  logic       por = 1'b1;
  always_ff @(posedge clk) begin
    if (!locked) begin
      por_cnt <= 4'd0;
      por     <= 1'b1;
    end else if (por_cnt != 4'hF) begin
      por_cnt <= por_cnt + 4'd1;
    end else begin
      por <= 1'b0;
    end
  end

  logic sys_rst;
  assign sys_rst = por | rst_s2;

  // VGA timing
  logic vid0, hs0, vs0;
  logic [9:0] col0, row0;
  vga_controller vgainst (
      .clk_25mhz(clk),
      .rst(sys_rst),
      .hsync(hs0),
      .vsync(vs0),
      .video_on(vid0),
      .pixel_x(col0),
      .pixel_y(row0)
  );

  // Joystick -> paint the cell under the cursor while the pen is down
  logic [4:0] cell_x, cell_y;
  logic [15:0] cur_fx, cur_fy;
  logic paint_active;
  logic [9:0] adc_x, center_x;

  joystick joy (
      .clk(clk),
      .rst(sys_rst),
      .cmp_x(cmp_x),
      .cmp_y(cmp_y),
      .sw(joy_sw),
      .fb_x(fb_x),
      .fb_y(fb_y),
      .cell_x(cell_x),
      .cell_y(cell_y),
      .pos_x(cur_fx),
      .pos_y(cur_fy),
      .pen(paint_active),
      .adc_x(),
      .center_x()
  );

  // 4x4 brush: the block of 16 cells nearest the exact cursor point,
  function automatic logic [5:0] brush_origin(input logic [15:0] p);
    logic [15:0] q;
    q = (p < 16'd1536) ? 16'd0 : p - 16'd1536;
    brush_origin = (q[15:10] > 6'd52) ? 6'd52 : q[15:10];
  endfunction

  logic [3:0] brush_step;
  always_ff @(posedge clk) begin
    if (sys_rst || !paint_active) brush_step <= 4'd0;
    else brush_step <= brush_step + 4'd1;
  end

  logic paint_we, clear_pulse;
  logic [5:0] paint_x, paint_y;
  logic [11:0] paint_addr;
  always_ff @(posedge clk) begin  // registered for timing
    paint_x  <= brush_origin(cur_fx) + {4'd0, brush_step[1:0]};
    paint_y  <= brush_origin(cur_fy) + {4'd0, brush_step[3:2]};
    paint_we <= paint_active && !sys_rst;
  end
  assign paint_addr  = ({paint_y, 6'd0} - {3'd0, paint_y, 3'd0}) + {6'd0, paint_x};  // y*56 + x
  assign clear_pulse = 1'b0;  // canvas clears on reset


  // Canvas clear
  logic       clr_busy = 1'b1;
  logic [11:0] clr_addr = 12'd0;
  always_ff @(posedge clk) begin
    if (sys_rst || clear_pulse) begin
      clr_busy <= 1'b1;
      clr_addr <= 12'd0;
    end else if (clr_busy) begin
      if (clr_addr == 12'd3135) clr_busy <= 1'b0;
      clr_addr <= clr_addr + 12'd1;
    end
  end

  logic wr_en, wr_data;
  logic [11:0] wr_addr;
  assign wr_en   = clr_busy | paint_we;
  assign wr_addr = clr_busy ? clr_addr : paint_addr;
  assign wr_data = ~clr_busy;

  // Classifier:
  //   nn_canvas  : mirror of the screen canvas
  //   bounding box of the drawing, tracked as cells are painted
  //   centered   : copy of nn_canvas shifted so the box is centered;
  logic paint_wr;
  assign paint_wr = paint_we && !clr_busy;

  // classifier states
  typedef enum logic [2:0] {
    C_IDLE,
    C_COPY,
    C_START,
    C_RUN,
    C_RANK
  } cls_t;
  cls_t cls_state;

  // bounding box of painted cells
  logic [5:0] bb_minx, bb_maxx, bb_miny, bb_maxy;
  logic empty, dirty;
  always_ff @(posedge clk) begin
    if (sys_rst || clear_pulse) begin
      empty <= 1'b1;
      dirty <= 1'b0;
    end else if (paint_wr) begin
      empty <= 1'b0;
      dirty <= 1'b1;
      if (empty || paint_x < bb_minx) bb_minx <= paint_x;
      if (empty || paint_x > bb_maxx) bb_maxx <= paint_x;
      if (empty || paint_y < bb_miny) bb_miny <= paint_y;
      if (empty || paint_y > bb_maxy) bb_maxy <= paint_y;
    end else if (cls_state == C_IDLE && dirty && !empty) begin
      dirty <= 1'b0;  // taken by the classifier below
    end
  end

  // mirrored canvas, read only by the centering copy
  logic [11:0] src_addr;
  logic       src_px;
  canvas_ram nn_canvas (
      .clk(clk),
      .we(wr_en),
      .waddr(wr_addr),
      .wdata(wr_data),
      .raddr(src_addr),
      .rdata(src_px)
  );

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
  logic       have_pred;
  logic [3:0] pred_digit;
  logic [3:0] conf_bars;  // 0..10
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

  // Canvas read address
  // v / 7 for v < 392, as (v * 293) >> 11
  function automatic logic [5:0] div7(input logic [9:0] v);
    logic [19:0] p;
    p = ({10'd0, v} << 8) + ({10'd0, v} << 5) + ({10'd0, v} << 2) + {10'd0, v};
    div7 = p[16:11];
  endfunction

  logic [5:0] cellx0, celly0;
  logic [11:0] rd_addr0;
  logic       in_canvas0;
  assign cellx0     = div7(col0);
  assign celly0     = div7(row0);
  assign rd_addr0   = ({celly0, 6'd0} - {3'd0, celly0, 3'd0}) + {6'd0, cellx0};  // y*56 + x
  assign in_canvas0 = (col0 < 10'd392) && (row0 < 10'd392);

  // digit and confidence bars
  logic [5:0] numrgb1, barrgb1;
  numdisplay numinst (
      .clk(clk),
      .prednum(pred_digit),
      .xpos(col0),
      .ypos(row0),
      .rgb(numrgb1)
  );
  scoredisplay scoreinst (
      .clk  (clk),
      .score(have_pred ? conf_bars : 4'd0),
      .xpos (col0),
      .rgb  (barrgb1)
  );

  // RAM read data + delayed pixel position
  logic canvas_px1;
  canvas_ram cram (
      .clk(clk),
      .we(wr_en),
      .waddr(wr_addr),
      .wdata(wr_data),
      .raddr(rd_addr0),
      .rdata(canvas_px1)
  );

  logic [9:0] col1, row1;
  logic vid1, hs1, vs1, in_canvas1;
  always_ff @(posedge clk) begin
    col1 <= col0;
    row1 <= row0;
    vid1 <= vid0;
    hs1 <= hs0;
    vs1 <= vs0;
    in_canvas1 <= in_canvas0;
  end

  // cursor: 7x7 px square outline centered on the exact cursor point
  // pixel = position * 392 / 57344 = (position * 7) >> 10
  logic [9:0] cpx, cpy;
  always_ff @(posedge clk) begin
    cpx <= 10'(({3'd0, cur_fx, 3'd0} - {3'd0, 3'd0, cur_fx}) >> 10);
    cpy <= 10'(({3'd0, cur_fy, 3'd0} - {3'd0, 3'd0, cur_fy}) >> 10);
  end

  logic [9:0] dxp, dxn, dyp, dyn;
  logic near_x, near_y, edge_x, edge_y, cursor1;
  assign dxp     = col1 - cpx;
  assign dxn     = cpx - col1;
  assign dyp     = row1 - cpy;
  assign dyn     = cpy - row1;
  assign near_x  = (dxp <= 10'd3) || (dxn <= 10'd3);
  assign near_y  = (dyp <= 10'd3) || (dyn <= 10'd3);
  assign edge_x  = (dxp == 10'd3) || (dxn == 10'd3);
  assign edge_y  = (dyp == 10'd3) || (dyn == 10'd3);
  assign cursor1 = near_x && near_y && (edge_x || edge_y);

  // output registers
  localparam logic [5:0] BLACK = 6'b000000;
  localparam logic [5:0] WHITE = 6'b111111;
  localparam logic [5:0] GRAY  = 6'b010101;
  localparam logic [5:0] BLUE  = 6'b000011;
  localparam logic [5:0] GREEN = 6'b001100;

  always_ff @(posedge clk) begin
    hsync <= hs1;
    vsync <= vs1;
    if (!vid1) rgb <= BLACK;
    else if (in_canvas1) begin
      if (cursor1) rgb <= paint_active ? GREEN : BLUE;
      else if (canvas_px1) rgb <= WHITE;
      else rgb <= BLACK;
    end  // gray frame along the canvas's right and bottom edges
    else if ((col1 >= 10'd392 && col1 < 10'd394 && row1 < 10'd394) ||
                 (row1 >= 10'd392 && row1 < 10'd394 && col1 < 10'd394))
      rgb <= GRAY;
    // predicted digit: 452<=x<580, 60<=y<188
    else if (col1 >= 10'd452 && col1 < 10'd580 && row1 >= 10'd60 && row1 < 10'd188)
      rgb <= have_pred ? numrgb1 : BLACK;
    // confidence bars: 421<=x<611, 240<=y<300
    else if (col1 >= 10'd421 && col1 < 10'd611 && row1 >= 10'd240 && row1 < 10'd300) rgb <= barrgb1;
    else rgb <= BLACK;
  end
endmodule

// 3136 x 1-bit canvas
module canvas_ram (
    input  logic       clk,
    input  logic       we,
    input  logic [11:0] waddr,
    input  logic       wdata,
    input  logic [11:0] raddr,
    output logic       rdata
);
  logic   mem[0:3135];
  integer i;
  initial for (i = 0; i < 3136; i = i + 1) mem[i] = 1'b0;

  always_ff @(posedge clk) begin
    if (we) mem[waddr] <= wdata;
    rdata <= mem[raddr];
  end
endmodule
