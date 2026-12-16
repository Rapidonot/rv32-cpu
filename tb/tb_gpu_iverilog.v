// Clock and reset for tb_gpu under Icarus Verilog (Verilator's come from
// tb/sim_gpu.cpp).
`default_nettype none
`timescale 1ns/1ps
module tb_gpu_iverilog;
    parameter SETUP = 0;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;
    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 1'b0;
    end
    tb_gpu #(.SETUP(SETUP)) tb (.clk(clk), .rst(rst));
endmodule
