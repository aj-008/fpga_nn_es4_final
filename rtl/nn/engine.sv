module nn_engine (
    input  logic             clk,
    input  logic             rst,
    input  logic             start,
    output logic             busy,
    output logic             done,
    output logic [      5:0] feat_addr,
    input  logic [      7:0] feat_data,
    output logic [      3:0] digit,
    output logic [10*16-1:0] scores
);

  // Constants
  localparam int W_DEPTH   = 8320;
  localparam int B_DEPTH   = 138;
  localparam int ACC_WIDTH = 20;

  typedef enum logic [2:0] {
    S_IDLE,
    S_MAC,
    S_WAIT,
    S_WRITE,
    S_DONE
  } state_t;

  state_t state, next_state;

  logic [1:0] layer;
  logic [5:0] n;  //output neuraon
  logic [5:0] i;  //index within neuron
  logic [$clog2(W_DEPTH)-1:0] w_addr;  //weight
  logic [$clog2(B_DEPTH)-1:0] b_addr;  //bias

  // current layer sizes and all the layers
  logic [6:0] n_in, n_out;
  logic last_input, last_neuron, last_layer;

  // Collect the weights and biases from rom
  logic signed [ 7:0] w_data;
  logic signed [15:0] b_data;

  rom #(
      .WIDTH(8),
      .DEPTH(W_DEPTH),
      .FILE ("mem/w.mem")
  ) u_wrom (
      .clk,
      .addr(w_addr),
      .data(w_data)
  );

  rom #(
      .WIDTH(16),
      .DEPTH(B_DEPTH),
      .FILE ("mem/b.mem")
  ) u_brom (
      .clk,
      .addr(b_addr),
      .data(b_data)
  );

  // This is all for saving in between values for hidden layers
  logic [7:0] act_mem[0:127];
  logic [6:0] act_rd_addr, act_wr_addr;  // {half, index}
  logic [7:0] act_rd_data, act_wr_data;
  logic act_we;


  // multipy accumulate stuff
  logic mac_en, mac_clr;
  logic        [          7:0] mac_a;
  logic signed [ACC_WIDTH-1:0] acc_out;

  // We have to decide what the input to the mac is depending on the layer 
  // in the network, either pull from .mem file, or use a past value
  // from an internal node

  mac #(
      .IN_WIDTH (8),
      .ACC_WIDTH(ACC_WIDTH)
  ) u_mac (
      .clk,
      .en     (mac_en),
      .clr_acc(mac_clr),
      .a      (mac_a),
      .b      (w_data),
      .acc_out(acc_out)
  );

  logic signed [15:0] y;

  requant u_rq (
      .acc (acc_out),
      .bias(b_data),
      .relu(layer != 2'd2),
      .y   (y)
  );

  // needs logic to pick highest value, can go in digit output
  logic signed [15:0] best;



  // I put a reset in here, we may want a reset button on the screen
  // that triggers a clear or something, idk
  always_ff @(posedge clk) begin
    if (rst) state <= S_IDLE;
    else state <= next_state;
  end

  // logic to set next state
  always_comb begin
    next_state = state;

    case (state)
      S_IDLE: begin
        if (start) next_state = S_MAC;
      end

      S_MAC: begin
        if (last_input) next_state = S_WAIT;
      end

      S_WAIT: begin
        next_state = S_WRITE;
      end

      S_WRITE: begin
        if (last_neuron && last_layer) next_state = S_DONE;
        else next_state = S_MAC;
      end

      S_DONE: begin
        if (!start) next_state = S_IDLE;  // hold done until start is released
      end

      default: next_state = S_IDLE;
    endcase
  end

  assign busy = (state != S_IDLE) && (state != S_DONE);
  assign done = (state == S_DONE);

  // probably update the counters to go forward in memory
endmodule
