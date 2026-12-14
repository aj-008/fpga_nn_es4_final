module requant (
    input logic clk,
    input logic signed [19:0] acc,
    input logic signed [15:0] bias,
    input logic relu,
    output logic signed [15:0] y
);
  logic signed [12:0] rounded;
  logic signed [16:0] biased;
  always_comb begin
    // Keep the original 20-bit rounding overflow when narrowing the sum.
    rounded = $signed(acc[19:7]) + $signed({12'b0, acc[6]});
    biased = {{4{rounded[12]}}, rounded} + {bias[15], bias};
  end
  always_ff @(posedge clk) begin
    if (!relu) y <= biased[15:0];
    else if (biased < 0) y <= '0;
    else if (biased > 255) y <= 16'd255;
    else y <= biased[15:0];
  end
endmodule

