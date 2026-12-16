// npu_chip_shim.v - the neural engine's gate-level netlist (roadmap N2:
// asic/synth_npu.ys, or the routed netlist of its layout) under the name
// and parameters npu/tb_npu.v instantiates, so that scripts/npu_test.py
// --netlist runs the engine's own cases on it. The parameters must be the
// ones the netlist was synthesized with; INFO (register 13) reports those,
// and the cases check it.
//
// npu/tb_npu.v clears the RTL's memories (dut.amem, dut.wmem, dut.omem) at
// time 0. The netlist's memories are flip-flops without those names, so
// the arrays below take the testbench's writes, and the netlist's
// flip-flops start at 0 instead: scripts/npu_test.py builds it
// with the option --x-initial 0, which gives every variable 0 at the start.
`default_nettype none

module npu #(
    parameter N    = 8,
    parameter AW_A = 5,
    parameter AW_W = 6,
    parameter AW_O = 3
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        reg_sel,
    input  wire [3:0]  reg_addr,
    input  wire        reg_we,
    input  wire [31:0] reg_wdata,
    output wire [31:0] reg_rdata,
    output wire        m_valid,
    output wire [31:0] m_addr,
    output wire        m_we,
    output wire [31:0] m_wdata,
    input  wire        m_ready,
    input  wire        m_err,
    input  wire [31:0] m_rdata,
    output wire        busy
);
    /* verilator lint_off UNUSEDSIGNAL */
    reg [N*8-1:0]  amem [0:(1<<AW_A)-1];
    reg [N*8-1:0]  wmem [0:(1<<AW_W)-1];
    reg [N*32-1:0] omem [0:(1<<AW_O)-1];
    /* verilator lint_on UNUSEDSIGNAL */

    npu_chip chip (
        .clk(clk), .rst(rst), .reg_sel(reg_sel), .reg_addr(reg_addr), .reg_we(reg_we),
        .reg_wdata(reg_wdata), .reg_rdata(reg_rdata), .m_valid(m_valid), .m_addr(m_addr),
        .m_we(m_we), .m_wdata(m_wdata), .m_ready(m_ready), .m_err(m_err), .m_rdata(m_rdata),
        .busy(busy)
    );
endmodule
