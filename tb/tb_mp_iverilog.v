// Icarus Verilog wrapper: generates clock and reset for tb_mp.
`timescale 1ns/1ps
module tb_mp_iverilog;
    parameter NHARTS = 2;           // iverilog -Ptb_mp_iverilog.NHARTS=4
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_mp #(.NHARTS(NHARTS)) top (.clk(clk), .rst(rst));
endmodule
