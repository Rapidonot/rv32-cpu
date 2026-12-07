// Icarus Verilog wrapper: generates the clock for tb_board.
`timescale 1ns/1ps
module tb_board_iverilog;
    reg clk = 0;
    always #5 clk = ~clk;
    /* The HDMI pins exist only on the design with video (tb_vboard.v). */
    wire       tmds_clk_p, tmds_clk_n, picture;
    wire [2:0] tmds_d_p, tmds_d_n;
    tb_board top (.clk(clk), .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
                  .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n), .picture(picture),
                  .hold_finish(1'b0));
endmodule
