/*  UNUSED: First implementation of non-canvas displays. Didn't work: couldn't 
    instantiate within conditionals. Generate functions only allow paths at
    compile time, not wire inputs.



 All modules in this file are instantiated within the borders in the top.sv
file. Ergo, you don't need to worry about pixels being lit incorrectly
outside of the borders. 

 Predicted Number Display:
Number display borders: 452<=x<580; 60<=y<188
10 modules that output color based on current scan position. 
module dis0 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (ypos < 10'd68 | ypos >= 10'd180) rgb = 6'b111111;
        else if (xpos < 10'd460 | xpos >= 10'd572) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis1 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (ypos < 10'd68 & xpos >= 10'd484 & xpos < 10'd516) rgb = 6'b111111;
        else if (ypos >= 10'd68 & ypos < 10'd180 & xpos >= 10'd508 & xpos < 10'd516) rgb = 6'b111111;
        else if (ypos >= 10'd180 & xpos >= 10'd484 & xpos < 10'd548) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis2 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else if (ypos < 10'd120 & xpos >= 10'd572) rgb = 6'b111111;
        else if (ypos >= 10'd128 & xpos < 10'd460) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis3 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (xpos >= 10'd572) rgb = 6'b111111;
        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis4 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (xpos >= 10'd572) rgb = 6'b111111;
        else if (ypos >= 10'd120 & ypos < 10'd128) rgb = 6'b111111;
        else if (xpos < 10'd460 & ypos < 10'd120) rgb = 6'b111111;
        else rgb <= 6'b000000; 
    end
endmodule;

module dis5 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else if (ypos < 10'd120 & xpos < 10'd460) rgb = 6'b111111;
        else if (ypos >= 10'd128 & xpos >= 10'd572) rgb = 6'b111111;
        else rgb <= 6'b000000; 
    end
endmodule;

module dis6 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (xpos < 10'd460) rgb <= 6'b111111;
        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else if (xpos >= 10'd572 & ypos >= 10'd128) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis7 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (ypos < 10'd68 & xpos < 10'd548) rgb = 6'b111111;
        else if (xpos >= 10'd540 & xpos < 10'd548) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis8 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (xpos < 10'd460 | xpos >= 10'd572) rgb = 6'b111111;
        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else rgb = 6'b000000; 
    end
endmodule;

module dis9 (
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_comb begin
        if (xpos >= 10'd572) rgb = 6'b111111;
        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
        else if (xpos < 10'd460 & ypos < 10'd120) rgb <= 6'b111111;
        else rgb = 6'b000000;
    end
endmodule;

// Module that instantiates the proper number module depending on predicted
// number from neural network.
module numgen #(parameter prednum = 0) (
    input logic clk,
    input logic [3:0] prednum,
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    always_ff @(posedge clk) begin
        case(prednum)
            4'd0: dis0 inst0(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd1: dis1 inst1(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd2: dis2 inst2(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd3: dis3 inst3(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd4: dis4 inst4(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd5: dis5 inst5(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd6: dis6 inst6(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd7: dis7 inst7(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd8: dis8 inst8(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            4'd9: dis9 inst9(.xpos(xpos), .ypos(ypos), .rgb(rgb));
            default: rgb <= 6'b000000; //outputs nothing if prednum is not 0-9.
        endcase
    end
endmodule



 Scorebars:
Scorebar borders: 421<=x<611; 240<=y<300
Module does binary sorting using xpos to determine whether it is on a potential
score bar and uses the value of score to determine if turning on the pixel is 
valid 
module scoredisplay (
    input logic clk,
    input logic [3:0] score,
    input logic [9:0] xpos,
    output logic [5:0] rgb
);
    always_ff @(posedge clk) begin
        if (xpos < 10'd521) begin //5 on the left
            if (xpos < 10'd481) begin //3 on the left
                if (score >= 4'd1 & xpos < 10'd431) rgb <= 6'b111111;
                else if (score >= 4'd2 & xpos >= 10'd441 & xpos < 10'd451) rgb <= 6'b111111;
                else if (score >= 4'd3 & xpos >= 10'd461 & xpos < 10'd471) rgb <= 6'b111111;
                else rgb <= 6'b000000;
            end else begin // 2 on the right
                if (score >= 4'd4 & xpos < 10'd471) rgb <= 6'b111111;
                else if (score >= 4'd5 & xpos >= 10'd481 & xpos < 10'd491)
                else rgb <= 6'b000000;
            end
        end else begin //5 on the right
            if (xpos < 10'd581) begin //3 on the left
                if (score >= 4'd6 & xpos < 10'd531) rgb <= 6'b111111;
                else if (score >= 4'd7 & xpos >= 10'd541 & xpos < 10'd551) rgb <= 6'b111111;
                else if (score >= 4'd8 & xpos >= 10'd561 & xpos < 10'd571) rgb <= 6'b111111;
                else rgb <= 6'b000000;
            end else begin //2 on the right
                if (score >= 4'd9 & xpos < 10'd591) rgb = 6'b111111;
                else if (score >= 4'd10 & xpos >= 10'd601) rgb = 6'b111111;
                else rgb <= 6'b000000;
            end
        end
    end
endmodule



 Status:
Status Borders: 10<=x<60; 411<=y<461
Module 

*/