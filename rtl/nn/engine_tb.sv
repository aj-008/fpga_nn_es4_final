`timescale 1ns / 1ps

module engine_tb;
  localparam int N_VEC = 20;
  localparam int N_PX  = 784;

  logic             clk = 1'b0;
  logic             rst = 1'b1;
  logic             start = 1'b0;
  logic             busy;
  logic             done;
  logic [      9:0] px_addr;
  logic             px_data;
  logic [      3:0] digit;
  logic [10*16-1:0] scores;

  // 1-cycle sync canvas (matches ebr)
  logic        canvas [0:N_PX-1];
  logic        all_px [0:N_VEC*N_PX-1];
  logic signed [15:0] exp_logits [0:N_VEC*10-1];
  logic [      3:0] exp_preds  [0:N_VEC-1];

  always #5 clk = ~clk;

  always_ff @(posedge clk) begin
    px_data <= (px_addr < N_PX) ? canvas[px_addr] : 1'b0;
  end

  nn_engine dut (
      .clk    (clk),
      .reset  (rst),
      .start  (start),
      .busy   (busy),
      .done   (done),
      .px_addr(px_addr),
      .px_data(px_data),
      .digit  (digit),
      .scores (scores)
  );

  int v, k, d, cycles;
  int mismatches;
  logic signed [15:0] got_s, exp_s;

  initial begin
    $readmemh("mem/oracle_px.mem", all_px);
    $readmemh("mem/oracle_logits.mem", exp_logits);
    $readmemh("mem/oracle_preds.mem", exp_preds);

    mismatches = 0;
    repeat (4) @(posedge clk);
    rst = 1'b0;
    @(posedge clk);

    for (v = 0; v < N_VEC; v = v + 1) begin
      for (k = 0; k < N_PX; k = k + 1) begin
        canvas[k] = all_px[v * N_PX + k];
      end

      start  = 1'b1;
      cycles = 0;
      @(posedge clk);
      start = 1'b0;

      while (!done) begin
        @(posedge clk);
        cycles = cycles + 1;
        if (cycles > 500000) begin
          $fatal(1, "TIMEOUT on vector %0d", v);
        end
      end

      for (d = 0; d < 10; d = d + 1) begin
        got_s = scores[d*16+:16];
        exp_s = exp_logits[v * 10 + d];
        if (got_s !== exp_s) begin
          $display("MISMATCH vec=%0d digit=%0d got=%0d exp=%0d", v, d, got_s, exp_s);
          mismatches = mismatches + 1;
        end
      end

      if (digit !== exp_preds[v]) begin
        $display("PRED MISMATCH vec=%0d got=%0d exp=%0d", v, digit, exp_preds[v]);
        mismatches = mismatches + 1;
      end else if (v == 0 || v == N_VEC - 1) begin
        $display("PASS vec=%0d pred=%0d cycles=%0d", v, digit, cycles);
      end

      // check clean return to idle
      @(posedge clk);
      if (done || busy) begin
        $fatal(1, "Engine did not return to idle after vec %0d (done=%0b busy=%0b)", v, done, busy);
      end
    end

    if (mismatches > 0) begin
      $fatal(1, "FAILED with %0d mismatches across %0d vectors", mismatches, N_VEC);
    end
    $display("all %0d vectors are the same yay! (%0d cycles/inference)", N_VEC, cycles);
    $finish;
  end
endmodule
