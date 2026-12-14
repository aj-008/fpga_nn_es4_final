`ifndef ES4_BRUSH_SVH
`define ES4_BRUSH_SVH

function automatic logic [5:0] brush_origin(input logic [15:0] p, input integer size);
  logic [15:0] q;
  q = p < 16'((size - 1) * 512) ? 16'd0 : p - 16'((size - 1) * 512);
  brush_origin = q[15:10] > 6'(56 - size) ? 6'(56 - size) : q[15:10];
endfunction

`endif
