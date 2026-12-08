// rtl/input/joystick.sv
// ES4 Final Project - Input Conditioning, Cursor Control, and Thick-Brush Painter
// Handles 4-way arcade joystick + 3 pushbuttons (paint, classify, clear)
// for a 28x28 drawing canvas.
module joystick #(
    parameter [0:0]  ACTIVE_LOW           = 1'b1,          // 1 = switches wired to GND with pull-ups
    parameter [0:0]  THICK_BRUSH          = 1'b1,          // 1 = 2x2 thick brush, 0 = 1x1 cell
    parameter [19:0] DEBOUNCE_CYCLES      = 20'd251_750,   // ~10 ms  @ 25.175 MHz VGA clock
    parameter [23:0] INITIAL_DELAY_CYCLES = 24'd3_776_250, // ~150 ms @ 25.175 MHz
    parameter [23:0] REPEAT_CYCLES        = 24'd2_014_000  // ~80 ms  @ 25.175 MHz (~12.5 cells/s)
) (
    input  logic       clk,
    input  logic       rst,            // Active-high synchronous reset
    input  logic       draw_enable,    // From top-level FSM: 1 during DRAW state only

    // Raw physical FPGA pins (arcade joystick microswitches + 3 pushbuttons)
    input  logic       joy_up_raw,
    input  logic       joy_down_raw,
    input  logic       joy_left_raw,
    input  logic       joy_right_raw,
    input  logic       btn_paint_raw,
    input  logic       btn_classify_raw,
    input  logic       btn_clear_raw,

    // To VGA renderer (Onyx)
    output logic [4:0] cursor_x,       // 0..27 (left to right)
    output logic [4:0] cursor_y,       // 0..27 (top to bottom)
    output logic       paint_active,   // 1 while actively painting (for cursor color cue)

    // To canvas memory & top-level FSM (Rhys)
    output logic       paint_we,       // Canvas RAM write enable
    output logic [4:0] paint_x,        // X coordinate being painted (0..27)
    output logic [4:0] paint_y,        // Y coordinate being painted (0..27)
    output logic [9:0] paint_addr,     // Flattened address: paint_y * 28 + paint_x (0..783)
    output logic       classify_pulse, // 1-clock-cycle pulse on Classify press
    output logic       clear_pulse     // 1-clock-cycle pulse on Clear press
);
    localparam [4:0] GRID_MAX   = 5'd27;
    localparam [4:0] CENTER_POS = 5'd14;

    // -------------------------------------------------------------------------
    // 1. 7-channel 2-FF metastability synchronizer + stability-counter debouncer
    // -------------------------------------------------------------------------
    logic [6:0] raw_vec;
    logic [6:0] clean_vec;

    assign raw_vec = {
        btn_clear_raw,
        btn_classify_raw,
        btn_paint_raw,
        joy_right_raw,
        joy_left_raw,
        joy_down_raw,
        joy_up_raw
    };

    genvar i;
    generate
        for (i = 0; i < 7; i = i + 1) begin : gen_sync_db
            logic        sync_ff1;
            logic        sync_ff2;
            logic        norm_in;
            logic [19:0] stable_cnt;
            logic        clean_reg;

            // Two-stage synchronizer absorbs metastability from async switch transitions
            always_ff @(posedge clk) begin
                if (rst) begin
                    sync_ff1 <= ACTIVE_LOW;
                    sync_ff2 <= ACTIVE_LOW;
                end else begin
                    sync_ff1 <= raw_vec[i];
                    sync_ff2 <= sync_ff1;
                end
            end

            // Normalize polarity so 1 always means "pressed / tilted"
            assign norm_in = ACTIVE_LOW ? ~sync_ff2 : sync_ff2;

            // Accept a state change only after norm_in stays steady for DEBOUNCE_CYCLES
            always_ff @(posedge clk) begin
                if (rst) begin
                    stable_cnt <= 20'd0;
                    clean_reg  <= 1'b0;
                end else if (norm_in == clean_reg) begin
                    stable_cnt <= 20'd0;
                end else if (stable_cnt >= DEBOUNCE_CYCLES) begin
                    clean_reg  <= norm_in;
                    stable_cnt <= 20'd0;
                end else begin
                    stable_cnt <= stable_cnt + 20'd1;
                end
            end

            assign clean_vec[i] = clean_reg;
        end
    endgenerate

    logic up_clean, down_clean, left_clean, right_clean;
    logic paint_clean, classify_clean, clear_clean;

    assign {
        clear_clean,
        classify_clean,
        paint_clean,
        right_clean,
        left_clean,
        down_clean,
        up_clean
    } = clean_vec;

    // -------------------------------------------------------------------------
    // 2. Single-cycle rising-edge pulses for one-shot buttons (Classify, Clear)
    // -------------------------------------------------------------------------
    logic classify_prev;
    logic clear_prev;

    always_ff @(posedge clk) begin
        if (rst) begin
            classify_prev <= 1'b0;
            clear_prev    <= 1'b0;
        end else begin
            classify_prev <= classify_clean;
            clear_prev    <= clear_clean;
        end
    end

    assign classify_pulse = classify_clean & ~classify_prev;
    assign clear_pulse    = clear_clean    & ~clear_prev;

    // -------------------------------------------------------------------------
    // 3. Cursor pacing: immediate step on fresh tilt, then steady auto-repeat
    // -------------------------------------------------------------------------
    logic        any_dir;
    logic        any_dir_prev;
    logic [23:0] move_timer;
    logic        move_tick;

    assign any_dir = up_clean | down_clean | left_clean | right_clean;

    always_ff @(posedge clk) begin
        if (rst || !draw_enable) begin
            any_dir_prev <= 1'b0;
            move_timer   <= 24'd0;
            move_tick    <= 1'b0;
        end else begin
            any_dir_prev <= any_dir;
            move_tick    <= 1'b0;

            if (!any_dir) begin
                move_timer <= 24'd0;
            end else if (!any_dir_prev) begin
                // First cycle of a tilt: step immediately, then wait INITIAL_DELAY_CYCLES
                move_tick  <= 1'b1;
                move_timer <= INITIAL_DELAY_CYCLES;
            end else if (move_timer == 24'd0) begin
                // Continuous hold: repeat at REPEAT_CYCLES
                move_tick  <= 1'b1;
                move_timer <= REPEAT_CYCLES;
            end else begin
                move_timer <= move_timer - 24'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 4. Cursor position register (0..27 in X and Y, auto-centered on rst/clear)
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (rst || clear_pulse) begin
            cursor_x <= CENTER_POS;
            cursor_y <= CENTER_POS;
        end else if (draw_enable && move_tick) begin
            // Horizontal axis (0 = left, 27 = right)
            if (left_clean && !right_clean) begin
                if (cursor_x > 5'd0)
                    cursor_x <= cursor_x - 5'd1;
            end else if (right_clean && !left_clean) begin
                if (cursor_x < GRID_MAX)
                    cursor_x <= cursor_x + 5'd1;
            end

            // Vertical axis (0 = top, 27 = bottom — matches VGA scan order & MNIST rows)
            if (up_clean && !down_clean) begin
                if (cursor_y > 5'd0)
                    cursor_y <= cursor_y - 5'd1;
            end else if (down_clean && !up_clean) begin
                if (cursor_y < GRID_MAX)
                    cursor_y <= cursor_y + 5'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 5. Thick-brush painter (writes 2x2 block over 4 cycles for 1-port RAM)
    // -------------------------------------------------------------------------
    logic [1:0] brush_step;

    assign paint_active = draw_enable & paint_clean;

    always_ff @(posedge clk) begin
        if (rst || !paint_active || move_tick) begin
            brush_step <= 2'd0;
        end else begin
            brush_step <= brush_step + 2'd1;
        end
    end

    always_comb begin
        paint_we = 1'b0;
        paint_x  = cursor_x;
        paint_y  = cursor_y;

        if (paint_active) begin
            if (!THICK_BRUSH) begin
                paint_we = 1'b1;
                paint_x  = cursor_x;
                paint_y  = cursor_y;
            end else begin
                case (brush_step)
                    2'd0: begin
                        paint_we = 1'b1;
                        paint_x  = cursor_x;
                        paint_y  = cursor_y;
                    end
                    2'd1: begin
                        if (cursor_x < GRID_MAX) begin
                            paint_we = 1'b1;
                            paint_x  = cursor_x + 5'd1;
                            paint_y  = cursor_y;
                        end
                    end
                    2'd2: begin
                        if (cursor_y < GRID_MAX) begin
                            paint_we = 1'b1;
                            paint_x  = cursor_x;
                            paint_y  = cursor_y + 5'd1;
                        end
                    end
                    2'd3: begin
                        if ((cursor_x < GRID_MAX) && (cursor_y < GRID_MAX)) begin
                            paint_we = 1'b1;
                            paint_x  = cursor_x + 5'd1;
                            paint_y  = cursor_y + 5'd1;
                        end
                    end
                endcase
            end
        end
    end

    // Flattened 1D address: paint_y * 28 + paint_x = (32*y - 4*y) + x
    // Uses pure shift-and-add logic so all UPduino DSP blocks stay free for the NN
    assign paint_addr = ({paint_y, 5'd0} - {3'd0, paint_y, 2'd0}) + {5'd0, paint_x};

endmodule
