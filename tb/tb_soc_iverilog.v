// Icarus Verilog wrapper: generates clock and reset for tb_soc.
`timescale 1ns/1ps
module tb_soc_iverilog;
    parameter VMODE = 0;        // see tb_soc.v
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_soc #(.VMODE(VMODE)) top (.clk(clk), .rst(rst));
endmodule
