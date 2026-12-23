module digit_font (
    input  logic       clk,
    input  logic       small_font,
    input  logic [3:0] digit,
    input  logic [4:0] x,
    y,
    output logic       pixel
);
  logic [31:0] rows[0:479];
  logic [8:0] row_addr;
  logic [31:0] row_data;
  logic [4:0] bit_index;
  logic valid;

  initial $readmemh("mem/digits.mem", rows);
  assign row_addr = small_font ? 9'd320 + {1'b0, digit, y[3:0]} : {digit, y};
  always_ff @(posedge clk) begin
    row_data <= rows[row_addr];
    bit_index <= 5'd31 - x;
    valid <= digit < 4'd10;
  end
  assign pixel = valid && row_data[bit_index];
endmodule
