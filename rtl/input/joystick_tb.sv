// rtl/input/joystick_tb.sv
// Self-checking simulation testbench for rtl/input/joystick.sv
`timescale 1ns/1ps

module joystick_tb;
    logic       clk = 1'b0;
    logic       rst;
    logic       draw_enable;

    logic       joy_up_raw, joy_down_raw, joy_left_raw, joy_right_raw;
    logic       btn_paint_raw, btn_classify_raw, btn_clear_raw;

    logic [4:0] cursor_x, cursor_y;
    logic       paint_active;
    logic       paint_we;
    logic [4:0] paint_x, paint_y;
    logic [9:0] paint_addr;
    logic       classify_pulse, clear_pulse;

    integer     errors = 0;
    integer     pulse_cnt;
    logic [3:0] brush_seen;

    // 25 MHz test clock (40 ns period)
    always #20 clk = ~clk;

    // Scaled timing parameters for fast simulation
    joystick #(
        .ACTIVE_LOW           (1'b1),
        .THICK_BRUSH          (1'b1),
        .DEBOUNCE_CYCLES      (20'd5),
        .INITIAL_DELAY_CYCLES (24'd8),
        .REPEAT_CYCLES        (24'd4)
    ) dut (
        .clk              (clk),
        .rst              (rst),
        .draw_enable      (draw_enable),
        .joy_up_raw       (joy_up_raw),
        .joy_down_raw     (joy_down_raw),
        .joy_left_raw     (joy_left_raw),
        .joy_right_raw    (joy_right_raw),
        .btn_paint_raw    (btn_paint_raw),
        .btn_classify_raw (btn_classify_raw),
        .btn_clear_raw    (btn_clear_raw),
        .cursor_x         (cursor_x),
        .cursor_y         (cursor_y),
        .paint_active     (paint_active),
        .paint_we         (paint_we),
        .paint_x          (paint_x),
        .paint_y          (paint_y),
        .paint_addr       (paint_addr),
        .classify_pulse   (classify_pulse),
        .clear_pulse      (clear_pulse)
    );

    task automatic step(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    task automatic check_pos(input [4:0] exp_x, input [4:0] exp_y, input [127:0] label);
        begin
            if (cursor_x !== exp_x || cursor_y !== exp_y) begin
                $display("FAIL [%0s]: expected (%0d,%0d), got (%0d,%0d)",
                         label, exp_x, exp_y, cursor_x, cursor_y);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        // Default released state (active-low = 1)
        rst              = 1'b1;
        draw_enable      = 1'b1;
        joy_up_raw       = 1'b1;
        joy_down_raw     = 1'b1;
        joy_left_raw     = 1'b1;
        joy_right_raw    = 1'b1;
        btn_paint_raw    = 1'b1;
        btn_classify_raw = 1'b1;
        btn_clear_raw    = 1'b1;

        step(3);
        rst = 1'b0;
        step(2);

        // 1. Reset centers cursor at (14, 14)
        check_pos(5'd14, 5'd14, "reset_center");

        // 2. Mechanical bounce shorter than DEBOUNCE_CYCLES is rejected
        joy_right_raw = 1'b0; step(3);
        joy_right_raw = 1'b1; step(10);
        check_pos(5'd14, 5'd14, "bounce_reject");

        // 3. Diagonal push (Right + Up): immediate step, initial delay, then repeat
        joy_right_raw = 1'b0;
        joy_up_raw    = 1'b0;
        step(10); // 2 sync + 6 debounce + 1 move_tick + 1 cursor update
        check_pos(5'd15, 5'd13, "diag_first_step");

        step(9);  // Initial delay (8) + tick/update
        check_pos(5'd16, 5'd12, "diag_after_init_delay");

        step(5);  // Auto-repeat interval (4 + 1)
        check_pos(5'd17, 5'd11, "diag_repeat");

        joy_right_raw = 1'b1;
        joy_up_raw    = 1'b1;
        step(12);

        // 4. Thick 2x2 brush writes all 4 cells around (17, 11) with valid paint_addr
        btn_paint_raw = 1'b0;
        step(9);
        brush_seen = 4'b0000;
        repeat (4) begin
            if (paint_we) begin
                if (paint_addr !== (paint_y * 10'd28 + {5'd0, paint_x})) begin
                    $display("FAIL [paint_addr]: (%0d,%0d) gave addr %0d",
                             paint_x, paint_y, paint_addr);
                    errors = errors + 1;
                end
                if (paint_x == 5'd17 && paint_y == 5'd11) brush_seen[0] = 1'b1;
                if (paint_x == 5'd18 && paint_y == 5'd11) brush_seen[1] = 1'b1;
                if (paint_x == 5'd17 && paint_y == 5'd12) brush_seen[2] = 1'b1;
                if (paint_x == 5'd18 && paint_y == 5'd12) brush_seen[3] = 1'b1;
            end
            step(1);
        end
        if (brush_seen !== 4'b1111) begin
            $display("FAIL [thick_brush]: expected 4'b1111, got %b", brush_seen);
            errors = errors + 1;
        end
        btn_paint_raw = 1'b1;
        step(10);

        // 5. Edge clamping at (27, 27) + brush stays strictly inside bounds
        joy_right_raw = 1'b0;
        joy_down_raw  = 1'b0;
        step(150);
        check_pos(5'd27, 5'd27, "clamp_bottom_right");

        btn_paint_raw = 1'b0;
        step(9);
        repeat (4) begin
            if (paint_we && (paint_x > 5'd27 || paint_y > 5'd27)) begin
                $display("FAIL [edge_paint]: out of bounds (%0d,%0d)", paint_x, paint_y);
                errors = errors + 1;
            end
            step(1);
        end
        joy_right_raw = 1'b1;
        joy_down_raw  = 1'b1;
        btn_paint_raw = 1'b1;
        step(12);

        // 6. Classify button produces exactly 1 pulse even when held down
        btn_classify_raw = 1'b0;
        pulse_cnt = 0;
        repeat (25) begin
            step(1);
            if (classify_pulse) pulse_cnt = pulse_cnt + 1;
        end
        if (pulse_cnt != 1) begin
            $display("FAIL [classify_pulse]: expected 1 pulse, got %0d", pulse_cnt);
            errors = errors + 1;
        end
        btn_classify_raw = 1'b1;
        step(12);

        // 7. draw_enable = 0 locks out movement & painting (THINKING / RESULT states)
        draw_enable   = 1'b0;
        joy_left_raw  = 1'b0;
        btn_paint_raw = 1'b0;
        repeat (25) begin
            step(1);
            if (paint_we) begin
                $display("FAIL [draw_lock]: paint_we asserted while draw_enable=0");
                errors = errors + 1;
            end
        end
        check_pos(5'd27, 5'd27, "draw_lock_pos");
        joy_left_raw  = 1'b1;
        btn_paint_raw = 1'b1;
        step(12);

        // 8. Clear still fires 1 pulse during RESULT (draw_enable=0) & re-centers cursor
        btn_clear_raw = 1'b0;
        pulse_cnt = 0;
        repeat (25) begin
            step(1);
            if (clear_pulse) pulse_cnt = pulse_cnt + 1;
        end
        if (pulse_cnt != 1) begin
            $display("FAIL [clear_pulse]: expected 1 pulse, got %0d", pulse_cnt);
            errors = errors + 1;
        end
        check_pos(5'd14, 5'd14, "clear_recenter");

        if (errors == 0)
            $display("ALL JOYSTICK TESTS PASSED");
        else
            $display("JOYSTICK TESTS FAILED WITH %0d ERRORS", errors);

        $finish;
    end
endmodule
