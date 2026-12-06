// Icarus Verilog wrapper: generates clock and reset for tb_top.
`timescale 1ns/1ps
module tb_iverilog;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_top top (.clk(clk), .rst(rst));
endmodule
