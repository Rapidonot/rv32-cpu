// Icarus Verilog wrapper: generates clock and reset for tb_top.
`timescale 1ns/1ps
module tb_iverilog;
    parameter SUPERVISOR = 0;       // passed to the core (iverilog -Ptb_iverilog.SUPERVISOR=1)
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_top #(.SUPERVISOR(SUPERVISOR)) top (.clk(clk), .rst(rst));
endmodule
