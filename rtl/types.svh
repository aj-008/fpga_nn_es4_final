`ifndef ES4_TYPES_SVH
`define ES4_TYPES_SVH

typedef struct packed {
  logic [15:0] x, y;
  logic pen;
} cursor_t;

typedef struct packed {
  logic [5:0] min_x, max_x, min_y, max_y;
} bounds_t;

typedef struct packed {
  logic valid;
  logic [3:0] digit;
  logic [69:0] bars;
} result_t;

`endif
