
// vga module for incrementing the column & row counts + outputting hsync &
// vsync signals when necessary
module vga(
    input logic clk,
    output logic[9:0] column, row,
    output logic hsync, vsync
);
    always_ff @(posedge clk) begin
        if (column < 10'd800) column <= column + 10'd1;
        else column <= 10'd0;
        if (column >= 656 && column < 752) hsync <= 1'b1;
        else hsync <= 1'b0;
        if (column == 10'd800) begin
            if (row < 10'd525) row <= row + 10'd1;
            else row <= 10'd0;
        end
        if (row >= 490 && row < 492) vsync <= 1'b1;
        else vsync <= 1'b0;
    end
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

module patterngen #(parameter width= 10) (
    input logic clk, cursor,
    input logic [3:0] prednum, score,
    input logic [width-1:0] column, row,
    output logic [5:0] rgb
);
    logic [5:0] canrgb, numrgb, barrgb;
    numdisplay numinst(.clk(clk), .prednum(prednum), .xpos(column), .ypos(row), .rgb(numrgb));
    scoredisplay scoreinst(.clk(clk), .score(score), .xpos(column), .rgb(barrgb));

    always_ff @(posedge clk) begin
        // TODO: COPY THE CANVAS FROM MEMORY TO PATTERNGEN, TEMP BLACK OUTPUT
        canrgb <= 6'b000000;
        if (column < 10'd392 & row < 10'd392)begin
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
    input logic osc,
    input logic [3:0] prednum, score,
    input logic [9:0] curx, cury,
    output logic hsync, vsync,
    output logic [5:0] rgb
);
    //initiate clock: MAY NOT BE USED IF CLOCK IS ESTABLISHED ELSEWHERE
    logic clk, locked;
    mypll freqfix(.clock_in(osc), .clock_out(clk), .locked(locked));

    // initiate row & column counting + hysnyc & vsync signals
    logic [9:0] column, row;
    vga vgainst(.clk(clk), .column(column), .row(row), .hsync(hsync), .vsync(vsync));

    // detect if vga pos is within 2 pixels of cursor pos
    logic cursor;
    curcheck curinst(.clk(clk), .column(column), .row(row), .curx(curx), .cury(cury), .cursor(cursor));

    // output a pixel color based on all previous inputs
    patterngen patterninst(.clk(clk), .cursor(cursor), .prednum(prednum), .score(score), .column(column), .row(row), .rgb(rgb));
endmodule