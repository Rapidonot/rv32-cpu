// tb_npu_soc_iverilog.v - clock and reset for tb_npu_soc under Icarus Verilog (the
// Verilator build drives them from npu/sim_npu_soc.cpp).
`default_nettype none
`timescale 1ns/1ps

module tb_npu_soc_iverilog;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = !clk;
    initial begin
        repeat (4) @(posedge clk);
        rst <= 1'b0;
    end
    tb_npu_soc tb (.clk(clk), .rst(rst));
endmodule
