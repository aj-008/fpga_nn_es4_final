module vga_compositor (
    input  logic        clk,
    input  logic [9:0]  col0, row0,
    input  logic        vid0, hs0, vs0,
    input  logic [15:0] cur_fx, cur_fy,
    input  logic        paint_active,
    input  logic        have_pred,
    input  logic [3:0]  pred_digit, conf_bars,
    input  logic        canvas_px1,
    output logic [11:0] rd_addr0,
    output logic        hsync, vsync,
    output logic [5:0]  rgb
);
  // Canvas read address
  // v / 7 for v < 392, as (v * 293) >> 11
  function automatic logic [5:0] div7(input logic [9:0] v);
    logic [19:0] p;
    p = ({10'd0, v} << 8) + ({10'd0, v} << 5) + ({10'd0, v} << 2) + {10'd0, v};
    div7 = p[16:11];
  endfunction

  logic [5:0] cellx0, celly0;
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
