// This file was originally used for drawing, but was not included
// in our final version. See digit_font.sv for the drawing module

//=====================================================================

/*
All modules in this file are instantiated within the borders in the vga_compositor.sv
file. Ergo, you don't need to worry about pixels being lit incorrectly
outside of the borders.

Both modules register their output (1 clock of latency); vga_compositor.sv feeds them
the stage-0 pixel position so the result lines up with stage 1.

The box positions here must match the border checks in vga_compositor.sv. If you move
a box, change the parameters here AND the borders in vga_compositor.sv.
*/

// Predicted digit, drawn with STROKE-px strokes in a SIZE x SIZE box
// whose top-left corner is (X0, Y0). Defaults: 452<=x<580, 60<=y<188.
module numdisplay #(
    parameter int X0     = 452,  // left edge of the box
    parameter int Y0     = 60,   // top edge of the box
    parameter int SIZE   = 128,  // box width and height
    parameter int STROKE = 8     // stroke thickness
) (
    input  logic       clk,
    input  logic [3:0] prednum,
    input  logic [9:0] xpos,
    input  logic [9:0] ypos,
    output logic [5:0] rgb
);
  // Colors
  localparam logic [5:0] WHITE = 6'b111111;
  localparam logic [5:0] BLACK = 6'b000000;
  localparam logic [5:0] RED = 6'b110000;

  // Box edges
  localparam int X1 = X0 + SIZE;  // right edge  = 580
  localparam int Y1 = Y0 + SIZE;  // bottom edge = 188
  localparam int MID_Y0 = Y0 + SIZE / 2 - STROKE / 2;  // 120
  localparam int MID_Y1 = MID_Y0 + STROKE;  // 128

  // Vertical guide lines for the custom shapes of 1 and 7
  localparam int QUARTER_X = X0 + SIZE / 4;  // 484
  localparam int CENTER_X = X0 + SIZE / 2;  // 516
  localparam int THREEQ_X = X0 + 3 * SIZE / 4;  // 548

  // Shared strokes
  logic top, mid, bot, left, right, upper, lower;
  assign top   = ypos < Y0 + STROKE;  // top bar
  assign mid   = ypos >= MID_Y0 && ypos < MID_Y1;  // middle bar
  assign bot   = ypos >= Y1 - STROKE;  // bottom bar
  assign left  = xpos < X0 + STROKE;  // left side
  assign right = xpos >= X1 - STROKE;  // right side
  assign upper = ypos < MID_Y0;  // above the middle bar
  assign lower = ypos >= MID_Y1;  // below the middle bar

  logic lit;
  always_comb begin
    case (prednum)
      4'd0: lit = top | bot | left | right;
      4'd1:
      lit = (top && xpos >= QUARTER_X && xpos < CENTER_X) |  // diagonal thingy
      (!top && !bot && xpos >= CENTER_X - STROKE && xpos < CENTER_X) |  // stem
      (bot && xpos >= QUARTER_X && xpos < THREEQ_X);  // base
      4'd2: lit = top | mid | bot | (upper & right) | (lower & left);
      4'd3: lit = top | mid | bot | right;
      4'd4: lit = mid | right | (upper & left);
      4'd5: lit = top | mid | bot | (upper & left) | (lower & right);
      4'd6: lit = top | mid | bot | left | (lower & right);
      4'd7:
      lit = (top && xpos < THREEQ_X) |  // top bar
      (xpos >= THREEQ_X - STROKE && xpos < THREEQ_X);  // stem
      4'd8: lit = top | mid | bot | left | right;
      4'd9: lit = top | mid | bot | right | (upper & left);
      default: lit = 1'b0;
    endcase
  end

  always_ff @(posedge clk) begin
    if (prednum > 4'd9) rgb <= RED;  // whole box red if prednum is not 0-9
    else rgb <= lit ? WHITE : BLACK;
  end
endmodule

/*
Scorebars: N_BARS bars, each BAR_W px wide, one every BAR_PITCH px,
starting at X0. Bar k (1..N_BARS) covers
    X0 + BAR_PITCH*(k-1) <= x < X0 + BAR_PITCH*(k-1) + BAR_W
and is lit when score >= k. Defaults: borders 421<=x<611, 240<=y<300
(the y range is handled in vga_compositor.sv).
*/
module scoredisplay #(
    parameter int X0       = 421,  // left edge of the first bar
    parameter int BAR_W    = 10,   // width of each bar
    parameter int BAR_DIST = 20,   // distance between left edges
    parameter int N_BARS   = 10    // number of bars
) (
    input  logic       clk,
    input  logic [3:0] score,
    input  logic [9:0] xpos,
    output logic [5:0] rgb
);
  localparam logic [5:0] WHITE = 6'b111111;
  localparam logic [5:0] BLACK = 6'b000000;

  logic lit;
  always_comb begin
    lit = 1'b0;
    for (int k = 1; k <= N_BARS; k++) begin
      if (score >= k && xpos >= X0 + BAR_DIST * (k - 1) && xpos < X0 + BAR_DIST * (k - 1) + BAR_W)
        lit = 1'b1;
    end
  end

  always_ff @(posedge clk) rgb <= lit ? WHITE : BLACK;
endmodule

/* Status:
Status Borders: 10<=x<60; 411<=y<461
Module
*/







