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

  logic clear_pulse, copy_start;
  logic [11:0] rd_addr0, src_addr;
  logic canvas_px1, src_px;
  logic [5:0] bb_minx, bb_maxx, bb_miny, bb_maxy;
  logic empty, dirty;
  assign clear_pulse = 1'b0;  // canvas clears on reset

  canvas canvas (
      .clk(clk),
      .sys_rst(sys_rst),
      .clear_pulse(clear_pulse),
      .cur_fx(cur_fx),
      .cur_fy(cur_fy),
      .paint_active(paint_active),
      .copy_start(copy_start),
      .rd_addr0(rd_addr0),
      .src_addr(src_addr),
      .canvas_px1(canvas_px1),
      .src_px(src_px),
      .bb_minx(bb_minx),
      .bb_maxx(bb_maxx),
      .bb_miny(bb_miny),
      .bb_maxy(bb_maxy),
      .empty(empty),
      .dirty(dirty)
  );

  logic have_pred;
  logic [3:0] pred_digit, conf_bars;
  classifier classifier (
      .clk(clk),
      .sys_rst(sys_rst),
      .clear_pulse(clear_pulse),
      .empty(empty),
      .dirty(dirty),
      .bb_minx(bb_minx),
      .bb_maxx(bb_maxx),
      .bb_miny(bb_miny),
      .bb_maxy(bb_maxy),
      .src_px(src_px),
      .copy_start(copy_start),
      .src_addr(src_addr),
      .have_pred(have_pred),
      .pred_digit(pred_digit),
      .conf_bars(conf_bars)
  );

  vga_compositor compositor (
      .clk(clk),
      .col0(col0),
      .row0(row0),
      .vid0(vid0),
      .hs0(hs0),
      .vs0(vs0),
      .cur_fx(cur_fx),
      .cur_fy(cur_fy),
      .paint_active(paint_active),
      .have_pred(have_pred),
      .pred_digit(pred_digit),
      .conf_bars(conf_bars),
      .canvas_px1(canvas_px1),
      .rd_addr0(rd_addr0),
      .hsync(hsync),
      .vsync(vsync),
      .rgb(rgb)
  );
endmodule
