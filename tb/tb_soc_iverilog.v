// Icarus Verilog wrapper: generates clock and reset for tb_soc.
`timescale 1ns/1ps
module tb_soc_iverilog;
    parameter VMODE = 0;        // see tb_soc.v
    parameter SUPERVISOR  = 0;
    parameter RAM_WORDS   = 16384;
    parameter RAM_AW      = 14;
    parameter PMP_ENTRIES = 0;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
    end
    tb_soc #(.VMODE(VMODE), .SUPERVISOR(SUPERVISOR), .RAM_WORDS(RAM_WORDS), .RAM_AW(RAM_AW),
             .PMP_ENTRIES(PMP_ENTRIES)) top (.clk(clk), .rst(rst));
endmodule
