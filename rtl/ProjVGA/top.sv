
// vga module for incrementing the column & row counts + outputting hsync &
// vsync signals when necessary
module vga_controller (
    input  logic       clk_25mhz,  // Must be ~25.175 MHz (25.0 MHz works on most monitors)
    input  logic       rst,
    output logic       hsync,
    output logic       vsync,
    output logic       video_on,
    output logic [9:0] pixel_x,
    output logic [9:0] pixel_y
);

  // Horizontal timing (800 total pixels)
  localparam logic [9:0] H_DISPLAY = 10'd640;
  localparam logic [9:0] H_FRONT   = 10'd16;
  localparam logic [9:0] H_SYNC    = 10'd96;
  localparam logic [9:0] H_BACK    = 10'd48;
  localparam logic [9:0] H_TOTAL   = H_DISPLAY + H_FRONT + H_SYNC + H_BACK; // 800

  // Vertical timing (525 total lines)
  localparam logic [9:0] V_DISPLAY = 10'd480;
  localparam logic [9:0] V_FRONT   = 10'd10;
  localparam logic [9:0] V_SYNC    = 10'd2;
  localparam logic [9:0] V_BACK    = 10'd33;
  localparam logic [9:0] V_TOTAL   = V_DISPLAY + V_FRONT + V_SYNC + V_BACK; // 525

  logic [9:0] h_count;
  logic [9:0] v_count;

  // Horizontal and Vertical Counters
  always_ff @(posedge clk_25mhz) begin
    if (rst) begin
      h_count <= '0;
      v_count <= '0;
    end else begin
      if (h_count == H_TOTAL - 1) begin
        h_count <= '0;
        if (v_count == V_TOTAL - 1) v_count <= '0;
        else v_count <= v_count + 1'b1;
      end else begin
        h_count <= h_count + 1'b1;
      end
    end
  end

  // Active-low sync pulses for 640x480 @ 60Hz
  assign hsync = ~((h_count >= (H_DISPLAY + H_FRONT)) &&
                     (h_count <  (H_DISPLAY + H_FRONT + H_SYNC)));

  assign vsync = ~((v_count >= (V_DISPLAY + V_FRONT)) &&
                     (v_count <  (V_DISPLAY + V_FRONT + V_SYNC)));

  // Active video region
  assign video_on = (h_count < H_DISPLAY) && (v_count < V_DISPLAY);
  assign pixel_x = h_count;
  assign pixel_y = v_count;

endmodule

module curcheck(
    input logic clk,
    input logic [9:0] column, row, curx, cury,
    output logic cursor
);
    logic colchk, rowchk;
    always_ff @(posedge clk) begin
        if (column - curx < 10'd3 | curx - column < 10'd3) colchk <= 1'b1;
        else colchk <= 1'b0;
        if (row - cury < 10'd3 | cury - row < 10'd3) rowchk <= 1'b1;
        else rowchk <= 1'b0;
        if (colchk & rowchk) cursor <= 1'b1;
        else cursor <= 1'b0;
    end
endmodule

module patterngen (
    input logic vid, clk, cursor,
    input logic [3:0] prednum, score,
    input logic [9:0] column, row,
    output logic [5:0] rgb
);
    logic [5:0] canrgb, numrgb, barrgb;
    numdisplay numinst(.clk(clk), .prednum(prednum), .xpos(column), .ypos(row), .rgb(numrgb));
    scoredisplay scoreinst(.clk(clk), .score(score), .xpos(column), .rgb(barrgb));

    always_ff @(posedge clk) begin
        // TODO: COPY THE CANVAS FROM MEMORY TO PATTERNGEN, TEMP BLACK OUTPUT
        canrgb <= 6'b000000;
        if (~vid) rgb <= 6'b000000;
        else if (column < 10'd392 & row < 10'd392)begin
            if (cursor) rgb <= 6'b000011;
            else rgb <= canrgb;
        end else if (column >= 10'd452 & column < 10'd580 & row >= 60 & row <= 188) rgb <= numrgb;
        else if (column >= 10'd421 & column < 10'd611 & row >= 10'd240 & row < 10'd300) rgb <= barrgb;
        else if (column >= 10'd10 & column < 10'd60 & row >= 10'd411 & row < 10'd461) begin
            // TODO: CHECK IF THE STATUS IS STILL A THING OR NOT
            rgb <= 6'b000000;
        end else rgb <= 6'b0000000;
    end
endmodule

// top module for the display, named display to avoid confusion with other top modules
module display(
    input logic osc, rst,
  //  input logic [3:0] prednum, score,
    //input logic [9:0] curx, cury,
    output logic hsync, vsync,
    output logic [5:0] rgb
);
    //initiate clock: MAY NOT BE USED IF CLOCK IS ESTABLISHED ELSEWHERE
    logic clk, locked;
    mypll freqfix(.clock_in(osc), .clock_out(clk), .locked(locked));

    // initiate row & column counting + hysnyc & vsync signals
    logic vid;
    logic [9:0] column, row;
    vga_controller vgainst(.clk_25mhz(clk), .rst(rst), .hsync(hsync), .vsync(vsync), .video_on(vid), .pixel_x(column), .pixel_y(row));

    // detect if vga pos is within 2 pixels of cursor pos
    logic [9:0] tcurx, tcury;
    assign tcurx = 10'd300;
    assign tcury = 10'd100;
    logic cursor;
    curcheck curinst(.clk(clk), .column(column), .row(row), .curx(tcurx), .cury(tcury), .cursor(cursor));

    logic [3:0] tprednum, tscore;
    assign tprednum = 4'd4;
    assign tscore = 4'd2;
    // output a pixel color based on all previous inputs
    patterngen patterninst(.vid(vid), .clk(clk), .cursor(cursor), .prednum(tprednum), .score(tscore), .column(column), .row(row), .rgb(rgb));
endmodule