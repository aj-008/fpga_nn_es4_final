module canvas (
    input  logic        clk,
    input  logic        sys_rst, clear_pulse,
    input  logic [15:0] cur_fx, cur_fy,
    input  logic        paint_active,
    input  logic        copy_start,
    input  logic [11:0] rd_addr0, src_addr,
    output logic        canvas_px1, src_px,
    output logic [5:0]  bb_minx, bb_maxx, bb_miny, bb_maxy,
    output logic        empty, dirty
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

  logic paint_we;
  logic [5:0] paint_x, paint_y;
  logic [11:0] paint_addr;
  always_ff @(posedge clk) begin  // registered for timing
    paint_x  <= brush_origin(cur_fx) + {4'd0, brush_step[1:0]};
    paint_y  <= brush_origin(cur_fy) + {4'd0, brush_step[3:2]};
    paint_we <= paint_active && !sys_rst;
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
      if (empty || paint_x < bb_minx) bb_minx <= paint_x;
      if (empty || paint_x > bb_maxx) bb_maxx <= paint_x;
      if (empty || paint_y < bb_miny) bb_miny <= paint_y;
      if (empty || paint_y > bb_maxy) bb_maxy <= paint_y;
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
