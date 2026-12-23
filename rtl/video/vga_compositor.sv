`include "rtl/types.svh"
`include "rtl/brush.svh"

module vga_compositor #(
    parameter int BRUSH_SIZE = 4
) (
    input  logic           clk,
    input  logic    [ 9:0] col0,
    row0,
    input  logic           vid0,
    hs0,
    vs0,
    input  cursor_t        cursor,
    input  result_t        result,
    input  logic           canvas_px1,
    output logic    [11:0] rd_addr0,
    output logic           hsync,
    vsync,
    output logic    [ 5:0] rgb
);
  // Canvas read address
  // v / 7 for v < 392, as (v * 293) >> 11
  function automatic logic [5:0] div7(input logic [9:0] v);
    logic [19:0] p;
    p = ({10'd0, v} << 8) + ({10'd0, v} << 5) + ({10'd0, v} << 2) + {10'd0, v};
    div7 = p[16:11];
  endfunction

  logic [5:0] cellx0, celly0;
  logic in_canvas0;
  assign cellx0     = div7(col0);
  assign celly0     = div7(row0);
  assign rd_addr0   = ({celly0, 6'd0} - {3'd0, celly0, 3'd0}) + {6'd0, cellx0};  // y*56 + x
  assign in_canvas0 = (col0 < 10'd392) && (row0 < 10'd392);

  // digit and score bars
  logic font_small0, font_px1;
  logic [3:0] font_digit0;
  logic [4:0] font_x0, font_y0;
  logic [ 3:0] bar_digit0;
  logic [ 6:0] bar_width1;
  logic [69:0] score_bars;
  assign score_bars = result.bars;
  logic bar_winner1, valid1;
  assign bar_digit0 = row0[8:5] - 4'd1;

  assign font_small0 = col0 < 10'd508;
  assign font_digit0 = font_small0 ? bar_digit0 : result.digit;
  assign font_x0 = font_small0 ? 5'(col0 - 10'd408) : 5'((col0 - 10'd508) >> 2);
  assign font_y0 = font_small0 ? row0[4:0] - 5'd8 : 5'((row0 - 10'd132) >> 2);
  digit_font font (
      .clk(clk),
      .small_font(font_small0),
      .digit(font_digit0),
      .x(font_x0),
      .y(font_y0),
      .pixel(font_px1)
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
    bar_width1 <= result.valid && bar_digit0 < 4'd10 ? score_bars[bar_digit0*7+:7] : 7'd0;
    bar_winner1 <= result.valid && bar_digit0 == result.digit;
    valid1 <= result.valid;
  end

  // cursor: outline of the brush footprint, kept inside the canvas
  logic [9:0] cpx, cpy;
  logic pen1;
  always_ff @(posedge clk) begin
    cpx  <= 10'(brush_origin(cursor.x, BRUSH_SIZE)) * 10'd7;
    cpy  <= 10'(brush_origin(cursor.y, BRUSH_SIZE)) * 10'd7;
    pen1 <= cursor.pen;
  end

  logic near_x, near_y, edge_x, edge_y, cursor1;
  assign near_x  = col1 >= cpx && col1 < cpx + 10'(BRUSH_SIZE * 7);
  assign near_y  = row1 >= cpy && row1 < cpy + 10'(BRUSH_SIZE * 7);
  assign edge_x  = col1 == cpx || col1 == cpx + 10'(BRUSH_SIZE * 7 - 1);
  assign edge_y  = row1 == cpy || row1 == cpy + 10'(BRUSH_SIZE * 7 - 1);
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
      if (cursor1) rgb <= pen1 ? GREEN : BLUE;
      else if (canvas_px1) rgb <= WHITE;
      else rgb <= BLACK;
    end  // gray frame along the canvas's right and bottom edges
    else if ((col1 >= 10'd392 && col1 < 10'd394 && row1 < 10'd394) ||
                 (row1 >= 10'd392 && row1 < 10'd394 && col1 < 10'd394))
      rgb <= GRAY;
    else if (col1 >= 10'd508 && col1 < 10'd636 && row1 >= 10'd132 && row1 < 10'd260)
      rgb <= valid1 && font_px1 ? WHITE : BLACK;
    else if (row1 >= 10'd32 && row1 < 10'd352) begin
      if (col1 >= 10'd408 && col1 < 10'd424 && row1[4:0] >= 5'd8 && row1[4:0] < 5'd24)
        rgb <= font_px1 ? (bar_winner1 ? GREEN : WHITE) : BLACK;
      else if (col1 >= 10'd432 && col1 < 10'd496 && row1[4:0] >= 5'd10 && row1[4:0] < 5'd22) begin
        if (col1 - 10'd432 < {3'd0, bar_width1}) rgb <= bar_winner1 ? GREEN : WHITE;
        else rgb <= GRAY;
      end else rgb <= BLACK;
    end else rgb <= BLACK;
  end
endmodule
