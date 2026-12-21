/*
* The goal of this file is to turn the analog joystick
* into a cursor with a button. The pins are:
* - 3.3V
* - GND
* - SW
* - VRX
* - VRY
* The inputs to the switch -> LM339AN comparator that outputs
* a high or low based on whether the stick voltage for an axis
* is above or below the RC node's voltage (10nF + 15KOhm)
*
* To hold the node at a specific voltage, fb_[axis] must be high
* a fraction (V/3.3), so counting how often fb is high gives the
* voltage. (essentially creating an adc pin)
*/
module joystick (
    input  logic        clk,
    input  logic        rst,
    input  logic        cmp_x,    // X
    input  logic        cmp_y,    // Y
    input  logic        sw,       // button
    output logic        fb_x,     // X RC node
    output logic        fb_y,     // Y RC node
    output logic [ 4:0] cell_x,   // cell under cursor, 0..27 (left -> right)
    output logic [ 4:0] cell_y,   // cell under cursor, 0..27 (top -> bottom)
    output logic [15:0] pos_x,    // exact position (0..57343)
    output logic [15:0] pos_y,
    output logic        pen,      // 1 = drawing, triggered by sw
    output logic [ 9:0] adc_x,    // debug: live X reading, 0..512
    output logic [ 9:0] center_x  // debug: X rest position measured at reset
);
  localparam logic [15:0] POS_MAX    = 16'd57343;  // 28 * 2048 - 1
  localparam logic [15:0] POS_CENTER = 16'd28672;  // cell 14
  localparam logic [ 9:0] DEADZONE   = 10'd40;     // of ~256 full scale

  // Switch
  logic sw1, sw2, sw_clean, sw_prev;
  logic [17:0] sw_cnt;  // sized for a 10.4ms debounce
  always_ff @(posedge clk) begin
    sw1 <= ~sw;  // 1 = pressed
    sw2 <= sw1;  // sync
    if (rst) begin
      sw_cnt   <= '0;
      sw_clean <= 1'b0;
      sw_prev  <= 1'b0;
      pen      <= 1'b0;
    end else begin
      if (sw2 == sw_clean) sw_cnt <= '0;
      else if (&sw_cnt) begin
        sw_clean <= sw2;
        sw_cnt   <= '0;
      end else sw_cnt <= sw_cnt + 1'b1;
      sw_prev <= sw_clean;
      if (sw_clean && !sw_prev) pen <= ~pen;  // on press edge detection
    end
  end

  // ADC inputs
  logic [9:0] adc_y;
  logic       valid;
  sd_adc adcx (
      .clk(clk),
      .rst(rst),
      .cmp_raw(cmp_x),
      .fb(fb_x),
      .value(adc_x),
      .valid(valid)
  );
  sd_adc adcy (
      .clk(clk),
      .rst(rst),
      .cmp_raw(cmp_y),
      .fb(fb_y),
      .value(adc_y),
      .valid()  // we only use valid on the x pos because the counters reset at the same time
  );

  // Rest position: average of 16 readings, after skipping the first 16
  // (RC settling). Keep the stick centered at reset.
  logic [5:0] cal_cnt;
  logic       ready;
  logic [13:0] sum_x, sum_y;
  logic [9:0] center_y;
  always_ff @(posedge clk) begin
    if (rst) begin
      cal_cnt <= '0;
      ready   <= 1'b0;
      sum_x   <= '0;
      sum_y   <= '0;
    end else if (valid && !ready) begin
      cal_cnt <= cal_cnt + 1'b1;
      if (cal_cnt[4]) begin  // readings 16..31
        sum_x <= sum_x + {4'd0, adc_x};
        sum_y <= sum_y + {4'd0, adc_y};
      end
      if (cal_cnt == 6'd32) begin
        center_x <= sum_x[13:4];
        center_y <= sum_y[13:4];
        ready    <= 1'b1;
      end
    end
  end

  // Movement is pipelined over 4 cycles for timing:
  //   deflection -> speed -> add/subtract -> clamp
  function automatic logic [9:0] speed(input logic [9:0] mag);
    speed = (mag >> 4) + ((mag > 10'd96) ? ((mag - 10'd96) >> 2) : 10'd0);
  endfunction

  logic v1, v2, v3;
  logic neg_x, neg_y;
  logic [9:0] mag_x, mag_y, step_x, step_y;
  logic [16:0] up_x, up_y;
  logic [15:0] dn_x, dn_y;
  logic under_x, under_y;

  always_ff @(posedge clk) begin
    if (rst) begin
      v1 <= 1'b0;
      v2 <= 1'b0;
      v3 <= 1'b0;
      pos_x <= POS_CENTER;
      pos_y <= POS_CENTER;
    end else begin
      v1 <= valid && ready;
      v2 <= v1;
      v3 <= v2;

      // 1: direction and size of deflection
      if (valid) begin
        neg_x <= adc_x < center_x;
        neg_y <= adc_y < center_y;
        mag_x <= (adc_x < center_x) ? center_x - adc_x : adc_x - center_x;
        mag_y <= (adc_y < center_y) ? center_y - adc_y : adc_y - center_y;
      end
      // 2: speed
      if (v1) begin
        if (mag_x > DEADZONE || mag_y > DEADZONE) begin
          step_x <= speed(mag_x) << 2;
          step_y <= speed(mag_y) << 2;
        end else begin
          step_x <= 10'd0;
          step_y <= 10'd0;
        end
      end
      // 3: candidate positions
      if (v2) begin
        up_x    <= {1'b0, pos_x} + {7'd0, step_x};
        up_y    <= {1'b0, pos_y} + {7'd0, step_y};
        dn_x    <= pos_x - {6'd0, step_x};
        dn_y    <= pos_y - {6'd0, step_y};
        under_x <= pos_x < {6'd0, step_x};
        under_y <= pos_y < {6'd0, step_y};
      end
      // 4: clamp to the canvas
      if (v3) begin
        if (neg_x) pos_x <= under_x ? 16'd0 : dn_x;
        else pos_x <= (up_x > {1'b0, POS_MAX}) ? POS_MAX : up_x[15:0];
        if (neg_y) pos_y <= under_y ? 16'd0 : dn_y;
        else pos_y <= (up_y > {1'b0, POS_MAX}) ? POS_MAX : up_y[15:0];
      end
    end
  end

  assign cell_x = pos_x[15:11];
  assign cell_y = pos_y[15:11];
endmodule

/*
* ADC module:
* s1 and s2 act as a ff sync on the raw comparator output.
* div is used to sample this output 100 times per second (4us)
*  - The RC constant is 150us, so each step can move the node
*  voltage a little without it draining
*
* acc then counts the number of ones
* n counts 512 samples (trigger on &n == true), and the total from acc
* goes out as value (2ms reading)
*/
module sd_adc (
    input  logic       clk,
    input  logic       rst,
    input  logic       cmp_raw,  // 1 when input voltage > RC node
    output logic       fb,       // charges/discharges the RC node
    output logic [9:0] value,    // 0..512
    output logic       valid     // pulse on each new value
);
  logic s1, s2;
  always_ff @(posedge clk) begin
    s1 <= cmp_raw;
    s2 <= s1;
  end

  logic [6:0] div;
  logic [8:0] n;
  logic [9:0] acc;
  always_ff @(posedge clk) begin
    valid <= 1'b0;
    if (rst) begin
      div   <= '0;
      n     <= '0;
      acc   <= '0;
      fb    <= 1'b0;
      value <= 10'd256;
    end else if (div == 7'd99) begin
      div <= '0;
      fb  <= s2;
      n   <= n + 1'b1;
      if (&n) begin
        value <= acc + s2;
        acc   <= '0;
        valid <= 1'b1;
      end else begin
        acc <= acc + s2;
      end
    end else begin
      div <= div + 1'b1;
    end
  end
endmodule
