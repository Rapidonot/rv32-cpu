// Icarus Verilog wrapper: generates clock and reset for tb_soc.
`timescale 1ns/1ps
module tb_soc_iverilog;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_soc top (.clk(clk), .rst(rst));
endmodule
