// tb_npu_iverilog.v - clock and reset for tb_npu under Icarus Verilog (the
// Verilator build drives them from npu/sim_npu.cpp).
`default_nettype none
`timescale 1ns/1ps

module tb_npu_iverilog;
    parameter N = 8, AW_A = 10, AW_W = 10, AW_O = 6;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = !clk;
    initial begin
        repeat (4) @(posedge clk);
        rst <= 1'b0;
    end
    tb_npu #(.N(N), .AW_A(AW_A), .AW_W(AW_W), .AW_O(AW_O)) tb (.clk(clk), .rst(rst));
endmodule
