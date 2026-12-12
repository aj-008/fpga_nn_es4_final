module mouse_reader #(
  parameter CLK_HZ = 100_000_000 // set this to your fpga clock!
) (
  input logic clk,
  input logic rst,
  inout wire mouse_clk,  // inout bc we have to talk to the mouse too
  inout wire mouse_data,
  output logic btn_left,
  output logic btn_right,
  output logic btn_middle,
  output logic signed [8:0] dx,
  output logic signed [8:0] dy,
  output logic update
);

  localparam int T_POWER   = CLK_HZ;           // 1 s, let the mouse boot
  localparam int T_INHIBIT = CLK_HZ / 8_000;   // 125 us, hold clk low to request send
  localparam int T_RTS     = CLK_HZ / 100_000; // 10 us, data low before releasing clk
  localparam int T_REPLY   = CLK_HZ / 40;      // 25 ms, max wait for mouse
  localparam int T_FRAME   = CLK_HZ / 500;     // 2 ms, max gap between clk edges
  localparam logic [7:0] CMD_ENABLE = 8'hF4;   // enable data reporting
  localparam logic [7:0] ACK = 8'hFA;

  logic clk_s1, clk_s2, clk_filt, clk_prev;
  logic data_s1, data_s2;
  logic [7:0] clk_hist;

  // sync mouse_clk to fpga clk, use 2 ff to make sure we dont have
  // a metastable value at pin when we read it. 
  // then only change clk_filt after 8 matching samples so noise isnt an edge.
  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin  // reset values - rst held low
      clk_s1 <= 1'b1;
      clk_s2 <= 1'b1;
      clk_hist <= 8'hFF;
      clk_filt <= 1'b1;
      clk_prev <= 1'b1;
      data_s1 <= 1'b1;
      data_s2 <= 1'b1;
    end else begin
      clk_s1 <= mouse_clk;
      clk_s2 <= clk_s1;
      clk_hist <= {clk_hist[6:0], clk_s2};
      if (clk_hist == 8'hFF) clk_filt <= 1'b1;
      else if (clk_hist == 8'h00) clk_filt <= 1'b0;
      clk_prev <= clk_filt;
      data_s1 <= mouse_data;
      data_s2 <= data_s1;
    end
  end
  
  // synced clk, when we sample a falling edge between two samples. 
  logic mouse_fall;
  assign mouse_fall = clk_prev && !clk_filt; // current mouse_clk is low, last was high

  logic [7:0] mouse_frame; // clean frame
  logic done; // confirm pkg recieved correcly

  // init: wait, send 0xF4, wait for ack, then just listen
  typedef enum logic [2:0] {POWER, INHIBIT, RTS, SEND, WAIT_ACK, STREAM} state_t;
  state_t state;
  logic [31:0] timer;
  logic [3:0] tx_index;
  logic tx_bit;
  logic [9:0] tx_frame; // {stop, odd parity, data}
  assign tx_frame = {1'b1, ~^CMD_ENABLE, CMD_ENABLE};

  // open drain: only ever pull low or let go, never drive high
  assign mouse_clk  = (state == INHIBIT || state == RTS) ? 1'b0 : 1'bz;
  assign mouse_data = (state == RTS || (state == SEND && !tx_bit)) ? 1'b0 : 1'bz;

  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin
      state <= POWER;
      timer <= '0;
      tx_index <= 4'd0;
      tx_bit <= 1'b0;
    end else begin
      timer <= timer + 1;
      case (state)
        POWER: if (timer >= T_POWER) begin
          state <= INHIBIT;
          timer <= '0;
        end
        INHIBIT: if (timer >= T_INHIBIT) begin
          state <= RTS;
          timer <= '0;
        end
        RTS: if (timer >= T_RTS) begin
          state <= SEND;
          timer <= '0;
          tx_index <= 4'd0;
          tx_bit <= 1'b0; // start bit
        end
        SEND: begin // mouse makes the clock, we change data on falling edges
          if (mouse_fall) begin
            if (tx_index == 4'd10) begin // mouse acks the frame on this edge
              state <= data_s2 ? POWER : WAIT_ACK;
              timer <= '0;
            end else begin
              tx_bit <= tx_frame[tx_index];
              tx_index <= tx_index + 4'd1;
            end
          end else if (timer >= T_REPLY) begin // no mouse, try again
            state <= POWER;
            timer <= '0;
          end
        end
        WAIT_ACK: begin
          if (done && mouse_frame == ACK) state <= STREAM;
          else if (timer >= T_REPLY) begin
            state <= POWER;
            timer <= '0;
          end
        end
        default: timer <= '0; // STREAM
      endcase
    end
  end

  logic [10:0] raw_frame; // get raw frame
  logic [3:0] index; // counter for data frame
  logic [31:0] idle; // clocks since last mouse_clk edge

  logic sending;
  assign sending = (state == INHIBIT || state == RTS || state == SEND);

  always_ff @(posedge clk or negedge rst) begin
    if (!rst) begin
      raw_frame <= 11'b0;
      index <= 4'b0;
      mouse_frame <= 8'b0;
      done <= 1'b0;
      idle <= '0;
    end else begin 
      done <= 1'b0;
      if (mouse_fall) idle <= '0;
      else if (idle < T_REPLY) idle <= idle + 1;
      
      if (sending) begin
        index <= 4'd0; // those edges are our own command
      end else if (mouse_fall) begin
        if (index != 4'd0 || data_s2 == 1'b0) begin // msg starts with 1'b0
          raw_frame[index] <= data_s2; //load data into the frame

          if (index == 4'd10) begin //if on last index, confirm and end loop
            // start, stop and odd parity all have to be right
            if (raw_frame[0] == 1'b0 && data_s2 == 1'b1 && ^raw_frame[9:1]) begin
              mouse_frame <= raw_frame[8:1]; // load the correct frame
              done <= 1'b1;
            end
            index <= 4'd0; // if frame not correct, just reset.
          end else begin
            index <= index + 4'd1; // increment by one
          end 
        end
      end else if (idle >= T_FRAME) begin
        index <= 4'd0; // lost an edge, start over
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
      if (state != STREAM) begin
        pkt_state <= 2'd0; // ignore the ack and self test bytes
      end else if (done) begin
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
            // the sign bits come in the first pkt, max out if overflow
            dx <= b0_status[6] ? {b0_status[4], {8{~b0_status[4]}}} : {b0_status[4], b1_dx};
            dy <= b0_status[7] ? {b0_status[5], {8{~b0_status[5]}}} : {b0_status[5], mouse_frame};
            update <= 1'b1;
            pkt_state <= 2'd0;
          end
          default: pkt_state <= 2'd0;
        endcase
      end else if (idle >= T_REPLY) begin
        pkt_state <= 2'd0; // dropped a byte, resync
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
  output logic [5:0] mouse_x,
  output logic [5:0] mouse_y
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
      mouse_x <= 6'(width / 2);
      mouse_y <= 6'(height / 2);
    end else if (update) begin
      raw_x <= next_x;
      raw_y <= next_y;
      mouse_x <= 6'(next_x);
      mouse_y <= 6'(next_y);
    end
  end
endmodule

module vga_driver_test(  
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


endmodule
