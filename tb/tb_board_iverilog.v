// Icarus Verilog wrapper: generates the clock for tb_board.
`timescale 1ns/1ps
module tb_board_iverilog;
    reg clk = 0;
    always #5 clk = ~clk;
    tb_board top (.clk(clk));
endmodule
