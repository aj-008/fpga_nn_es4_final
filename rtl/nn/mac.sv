module mac #(
    parameter int IN_WIDTH  = 8,
    parameter int ACC_WIDTH = 20
) (
    input logic clk,
    input logic en,
    input logic clr_acc,
    input logic [IN_WIDTH-1:0] a,  // activations are unsigned
    input logic signed [IN_WIDTH-1:0] b,  // weights are signed
    output logic signed [ACC_WIDTH-1:0] acc_out
);
  logic signed [2*IN_WIDTH-1:0] product;
  logic product_en, product_clr;

  always_ff @(posedge clk) begin
    product_en <= en;
    product_clr <= clr_acc;
    if (en) product <= $signed({1'b0, a}) * b;
    if (product_en) acc_out <= product_clr ? ACC_WIDTH'(product) : acc_out + ACC_WIDTH'(product);
  end
endmodule
