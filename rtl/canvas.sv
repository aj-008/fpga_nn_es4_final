`include "rtl/types.svh"
`include "rtl/brush.svh"

module canvas #(
    parameter int BRUSH_SIZE = 4
) (
    input  logic        clk,
    input  logic        sys_rst, clear_pulse,
    input  cursor_t     cursor,
    input  logic        copy_start,
    input  logic [11:0] rd_addr0, src_addr,
    output logic        canvas_px1, src_px,
    output bounds_t     bounds,
    output logic        empty, dirty
);
  localparam int BRUSH_BITS = BRUSH_SIZE > 1 ? $clog2(BRUSH_SIZE) : 1;
  logic [BRUSH_BITS-1:0] brush_x, brush_y;
  always_ff @(posedge clk) begin
    if (sys_rst || !cursor.pen) begin
      brush_x <= '0;
      brush_y <= '0;
    end else if (brush_x == BRUSH_BITS'(BRUSH_SIZE - 1)) begin
      brush_x <= '0;
      brush_y <= brush_y == BRUSH_BITS'(BRUSH_SIZE - 1) ? '0 : brush_y + 1'b1;
    end else brush_x <= brush_x + 1'b1;
  end

  logic paint_we;
  logic [5:0] paint_x, paint_y;
  logic [11:0] paint_addr;
  always_ff @(posedge clk) begin  // registered for timing
    paint_x  <= brush_origin(cursor.x, BRUSH_SIZE) + 6'(brush_x);
    paint_y  <= brush_origin(cursor.y, BRUSH_SIZE) + 6'(brush_y);
    paint_we <= cursor.pen && !sys_rst;
  end
  assign paint_addr  = ({paint_y, 6'd0} - {3'd0, paint_y, 3'd0}) + {6'd0, paint_x};  // y*56 + x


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

  logic paint_wr;
  assign paint_wr = paint_we && !clr_busy;

  // bounding box of painted cells
  always_ff @(posedge clk) begin
    if (sys_rst || clear_pulse) begin
      empty <= 1'b1;
      dirty <= 1'b0;
    end else if (paint_wr) begin
      empty <= 1'b0;
      dirty <= 1'b1;
      if (empty || paint_x < bounds.min_x) bounds.min_x <= paint_x;
      if (empty || paint_x > bounds.max_x) bounds.max_x <= paint_x;
      if (empty || paint_y < bounds.min_y) bounds.min_y <= paint_y;
      if (empty || paint_y > bounds.max_y) bounds.max_y <= paint_y;
    end else if (copy_start) begin
      dirty <= 1'b0;  // taken by the classifier
    end
  end

  // mirrored canvas, read only by the centering copy
  canvas_ram nn_canvas (
      .clk(clk),
      .we(wr_en),
      .waddr(wr_addr),
      .wdata(wr_data),
      .raddr(src_addr),
      .rdata(src_px)
  );

  canvas_ram cram (
      .clk(clk),
      .we(wr_en),
      .waddr(wr_addr),
      .wdata(wr_data),
      .raddr(rd_addr0),
      .rdata(canvas_px1)
  );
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
