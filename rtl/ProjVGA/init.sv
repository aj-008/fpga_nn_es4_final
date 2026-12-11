module vga_controller (
    input  logic       clk_25mhz,  // Must be ~25.175 MHz (25.0 MHz works on most monitors)
    input  logic       rst,
    output logic       hsync,
    output logic       vsync,
    output logic       video_on,
    output logic [9:0] pixel_x,
    output logic [9:0] pixel_y
);

  // Horizontal timing (800 total pixels)
  localparam int H_DISPLAY = 640;
  localparam int H_FRONT   = 16;
  localparam int H_SYNC    = 96;
  localparam int H_BACK    = 48;
  localparam int H_TOTAL   = H_DISPLAY + H_FRONT + H_SYNC + H_BACK; // 800

  // Vertical timing (525 total lines)
  localparam int V_DISPLAY = 480;
  localparam int V_FRONT   = 10;
  localparam int V_SYNC    = 2;
  localparam int V_BACK    = 33;
  localparam int V_TOTAL   = V_DISPLAY + V_FRONT + V_SYNC + V_BACK; // 525

  logic [9:0] h_count;
  logic [9:0] v_count;

  // Horizontal and Vertical Counters
  always_ff @(posedge clk_25mhz) begin
    if (rst) begin
      h_count <= '0;
      v_count <= '0;
    end else begin
      if (h_count == H_TOTAL - 1) begin
        h_count <= '0;
        if (v_count == V_TOTAL - 1) v_count <= '0;
        else v_count <= v_count + 1'b1;
      end else begin
        h_count <= h_count + 1'b1;
      end
    end
  end

  // Active-low sync pulses for 640x480 @ 60Hz
  assign hsync = ~((h_count >= (H_DISPLAY + H_FRONT)) &&
                     (h_count <  (H_DISPLAY + H_FRONT + H_SYNC)));

  assign vsync = ~((v_count >= (V_DISPLAY + V_FRONT)) &&
                     (v_count <  (V_DISPLAY + V_FRONT + V_SYNC)));

  // Active video region
  assign video_on = (h_count < H_DISPLAY) && (v_count < V_DISPLAY);
  assign pixel_x = h_count;
  assign pixel_y = v_count;

endmodule
