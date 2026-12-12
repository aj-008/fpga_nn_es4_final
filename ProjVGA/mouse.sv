/*module mouse_reader(
  input logic clk,
  input logic rst,
  input logic mouse_clk,
  input logic mouse_data,
  output logic btn_left,
  output logic btn_middle,
  output logic btn_right,
  output logic signed [8:0] dx,
  output logic signed [8:0] dy,
  output logic update
);
  
  logic clk_s1, clk_s2, clk_prev;
  logic data_s1, data_s2;
  
  // sync mouse_clk to fpga clk, use 2 ff to make sure we dont have
  // a metastable value at pin when we read it. 
  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin  // reset values - rst held low
      clk_s1 <= 1'b1;
      clk_s2 <= 1'b1;
      clk_prev <= 1'b1;
      data_s1 <= 1'b1;
      data_s2 <= 1'b1;
    end else begin
      clk_s1 <= mouse_clk;
      clk_s2 <= clk_s1;
      clk_prev <= clk_s2;
      data_s1 <= mouse_data;
      data_s2 <= data_s1;
    end
  end
  
  // synced clk, when we sample a falling edge between two samples. 
  logic mouse_fall;
  assign mouse_fall = clk_prev && !clk_s2; // current mouse_clk is low, last was high
  
  logic [10:0] raw_frame; // get raw frame
  logic [3:0] index; // counter for data frame
  logic [7:0] mouse_frame; // clean frame
  logic done; // confirm pkg recieved correcly

  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin
      raw_frame <= 11'b0;
      index <= 4'b0;
      mouse_frame <= 8'b0;
      done <= 1'b0;
    end else begin 
      done <= 1'b0;
      
      if (mouse_fall) begin
        if (index == 4'b0 && data_s2 == 1'b1) begin
          index <= 4'd0; // prevent false start, msg starts with 1'b0
        end else begin
          raw_frame[index] <= data_s2; //load data into the frame

          if (index == 4'd10) begin //if on last index, confirm and end loop
            if (raw_frame[0] == 1'b0 && data_s2 == 1'b1) begin
              mouse_frame <= raw_frame[8:1]; // load the correct frame
              done <= 1'b1;
            end
            index <= 4'd0; // if frame not correct, just reset.
          end else begin
            index <= index + 4'd1; // increment by one
          end 
        end
      end
    end
  end
  
  // collect the 3 byte from the mouse frame.
  logic [1:0] pkt_state; // counts which frame we are processing(status/btns, dx, dy)
  logic [7:0] b0_status; // stores status/btns frame ass we wait for rest.
  logic [7:0] b1_dx; // stores dx frame while we wait for rest.
  // dont need to declare dy since it is the last frame, will will just load
  // it from mouse_frame.
  
  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin
      pkt_state <= 2'b0;
      b0_status <= 8'b0;
      b1_dx <= 8'b0;
      btn_right <= 1'b0;
      btn_left <= 1'b0;
      btn_middle <= 1'b0;
      dx <= '0;
      dy <= '0;
      update <= 1'b0;
    end else begin
      update <= 1'b0;
      if (done) begin
        case(pkt_state)
          2'd0: begin // first load first frame
            if (mouse_frame[3]) begin
              b0_status <= mouse_frame;
              pkt_state <= 2'd1;
            end
          end
          2'd1: begin // then second frame
            b1_dx <= mouse_frame;
            pkt_state <= 2'd2;
          end
          2'd2: begin // then all the outputs are tied in
            btn_left <= b0_status[0];
            btn_right <= b0_status[1];
            btn_middle <= b0_status[2];
            dx <= $signed({b0_status[4], b1_dx}); // the signed bit come in the third pkt
            dy <= $signed({b0_status[5], mouse_frame});
            update <= 1'b1;
            pkt_state <= 2'd0;
          end
          default: pkt_state <= 2'd0;
        endcase
      end
    end
  end
endmodule


module cursor_status #(
  parameter height = 28,
  parameter width = 28
) (
  input logic clk,
  input logic rst,
  input logic signed [8:0] dx,
  input logic signed [8:0] dy,
  input logic update,
  output logic [9:0] mouse_x,
  output logic [9:0] mouse_y
);
  // 28x28 screen
  // internal variables (signed so we can check < 0 before clamping)
  logic signed [15:0] raw_x;
  logic signed [15:0] raw_y;
  logic signed [15:0] next_x;
  logic signed [15:0] next_y;

  always_comb begin
    next_x = raw_x + {{7{dx[8]}}, dx};
    next_y = raw_y - {{7{dy[8]}}, dy};

    // for x
    if (next_x < 0) begin
      next_x = 0;
    end else if (next_x >= width) begin
      next_x = width - 1;
    end

    // for y
    if (next_y < 0) begin
      next_y = 0;
    end else if (next_y >= height) begin
      next_y = height - 1;
    end
  end

  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin
      raw_x <= width / 2;
      raw_y <= height / 2;
      mouse_x <= 10'(width / 2);
      mouse_y <= 10'(height / 2);
    end else if (update) begin
      raw_x <= next_x;
      raw_y <= next_y;
      mouse_x <= 10'(next_x);
      mouse_y <= 10'(next_y);
    end
  end
endmodule

/*module vga_driver_test(  
  input logic clk,

  input logic btn_right,
  input logic btn_left,
  input logic btn_middle,
  input logic [5:0] mouse_x,
  input logic [5:0] mouse_y,

  output logic [3:0] red,
  output logic [3:0] green,
  output logic [3:0] blue,

  output logic hsync,
  output logic vsync
);


endmodule */