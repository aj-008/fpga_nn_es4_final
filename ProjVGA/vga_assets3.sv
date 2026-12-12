
//  Num display & score bar modules combined into assets module
module assets (
    input logic clk,
    input logic [3:0] prednum, score,
    input logic [9:0] xpos, ypos,
    output logic [5:0] rgb
);
    // Scorebar borders: 421<=x<611; 240<=y<300
    always_ff @(posedge clk) begin
        if (xpos >= 421 & xpos < 611 & ypos >= 240 & ypos < 300) begin
            if (xpos < 10'd521) begin //5 on the left
                if (xpos < 10'd481) begin //3 on the left
                    if (score >= 4'd1 & xpos < 10'd431) rgb <= 6'b111111;
                    else if (score >= 4'd2 & xpos >= 10'd441 & xpos < 10'd451) rgb <= 6'b111111;
                    else if (score >= 4'd3 & xpos >= 10'd461 & xpos < 10'd471) rgb <= 6'b111111;
                    else rgb <= 6'b000000;
                end else begin // 2 on the right
                    if (score >= 4'd4 & xpos < 10'd491) rgb <= 6'b111111;
                    else if (score >= 4'd5 & xpos >= 10'd501 & xpos < 10'd511) rgb <= 6'b111111;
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
        //  Number display borders: 452<=x<580; 60<=y<188
        end else if (xpos >= 452 & xpos < 580 & ypos >= 60 & ypos < 188) begin
            case(prednum)
                4'd0:   if (ypos < 10'd68 | ypos >= 10'd180) rgb = 6'b111111;
                        else if (xpos < 10'd460 | xpos >= 10'd572) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd1:   if (ypos < 10'd68 & xpos >= 10'd484 & xpos < 10'd516) rgb = 6'b111111;
                        else if (ypos >= 10'd68 & ypos < 10'd180 & xpos >= 10'd508 & xpos < 10'd516) rgb = 6'b111111;
                        else if (ypos >= 10'd180 & xpos >= 10'd484 & xpos < 10'd548) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd2:   if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else if (ypos < 10'd120 & xpos >= 10'd572) rgb = 6'b111111;
                        else if (ypos >= 10'd128 & xpos < 10'd460) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd3:   if (xpos >= 10'd572) rgb = 6'b111111;
                        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd4:   if (xpos >= 10'd572) rgb = 6'b111111;
                        else if (ypos >= 10'd120 & ypos < 10'd128) rgb = 6'b111111;
                        else if (xpos < 10'd460 & ypos < 10'd120) rgb = 6'b111111;
                        else rgb <= 6'b000000; 
                4'd5:   if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else if (ypos < 10'd120 & xpos < 10'd460) rgb = 6'b111111;
                        else if (ypos >= 10'd128 & xpos >= 10'd572) rgb = 6'b111111;
                        else rgb <= 6'b000000; 
                4'd6:   if (xpos < 10'd460) rgb = 6'b111111;
                        else if (ypos >= 10'd128 & xpos >= 10'd572) rgb = 6'b111111;
                        else if(ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else rgb <= 6'b000000; 
                4'd7:   if (ypos < 10'd68 & xpos < 10'd548) rgb = 6'b111111;
                        else if (xpos >= 10'd540 & xpos < 10'd548) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd8:   if (xpos < 10'd460 | xpos >= 10'd572) rgb = 6'b111111;
                        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else rgb = 6'b000000; 
                4'd9:   if (xpos >= 10'd572) rgb = 6'b111111;
                        else if (ypos < 10'd68 | (ypos >= 10'd120 & ypos < 10'd128) | ypos >= 10'd180) rgb = 6'b111111;
                        else if (xpos < 10'd460 & ypos < 10'd120) rgb <= 6'b111111;
                        else rgb = 6'b000000;
                default: rgb <= 6'b110000; //outputs red if prednum is not 0-9.
            endcase
        end else rgb <= 6'b000000;
    end
endmodule 