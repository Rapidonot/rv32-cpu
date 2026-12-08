// Icarus Verilog wrapper: generates clock and reset for tb_top.
`timescale 1ns/1ps
module tb_iverilog;
    parameter SUPERVISOR = 0;       // passed to the core (iverilog -Ptb_iverilog.SUPERVISOR=1)
    parameter OOO = 0;              // the core is the out-of-order one (see tb_top.v)
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_top #(.SUPERVISOR(SUPERVISOR), .OOO(OOO)) top (.clk(clk), .rst(rst));
endmodule
