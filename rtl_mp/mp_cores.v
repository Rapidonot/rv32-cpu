// mp_cores.v - N cores (rtl/rv32_core.v, or rtl_ooo's) and the bus between them
// (mp_bus.v), with the ports one core has towards a SoC: an instruction
// port for each core, one data bus for all of them (docs/MP.md).
// soc/rv32_soc.v uses it in place of its core when compiled with SOC_MP.
//
// With OOO_L2S=<n> (out-of-order cores only: rtl_ooo/rv32_core.v has the
// ports for it then) a second-level cache of 2^n lines that the cores
// share stands between all of this and the ports below
// (rtl_ooo/ooo_l2s.v; docs/OOO.md, "A second level the cores share").
`default_nettype none

module mp_cores #(
    parameter        N           = 2,
    parameter [31:0] RESET_PC    = 32'h8000_0000,
    parameter        PMP_ENTRIES = 4,
    parameter        MUL_FAST    = 1,
    parameter        MUL_BITS    = 4,
    parameter        RVC         = 1,
    parameter        BPRED       = 1,
    parameter        SUPERVISOR  = 0
) (
    input  wire            clk,
    input  wire            rst,
    // Instruction ports, core i in bit i (or bits 32*i +: 32). Always ready.
    output wire [N-1:0]    ibus_req_valid,
    output wire [32*N-1:0] ibus_req_addr,
    input  wire [N-1:0]    ibus_rsp_valid,
    input  wire [N-1:0]    ibus_rsp_err,
    input  wire [32*N-1:0] ibus_rsp_rdata,
    // The data bus the cores share.
    output wire            dbus_req_valid,
    input  wire            dbus_req_ready,
    output wire [31:0]     dbus_req_addr,
    output wire [31:0]     dbus_req_wdata,
    output wire [3:0]      dbus_req_wstrb,
    input  wire            dbus_rsp_valid,
    input  wire            dbus_rsp_err,
    input  wire [31:0]     dbus_rsp_rdata,
    // A write to RAM by something that is not a core (the SoC's neural
    // engine, in a cycle the bus is free): every core is shown the word,
    // as it is shown another core's. Tie to 0 if there is none.
    input  wire            x_snoop_valid,
    input  wire [29:0]     x_snoop_word,
    // Interrupt requests: software and timer per hart, the external one to
    // every hart (whichever has it enabled takes it).
    input  wire [N-1:0]    irq_software,
    input  wire [N-1:0]    irq_timer,
    input  wire            irq_external
);
    wire [N-1:0]    c_req_valid, c_req_ready, c_rsp_valid, c_rsp_err;
    wire [32*N-1:0] c_req_addr, c_req_wdata, c_rsp_rdata;
    wire [4*N-1:0]  c_req_wstrb;
    wire [N-1:0]    c_lock_req, c_lock_grant, c_snoop_valid;
    wire [30*N-1:0] c_snoop_word;
    // The cores' instruction ports and the bus's one port, which are this
    // module's own unless a shared second level stands between.
    wire [N-1:0]    ci_req_valid, ci_rsp_valid, ci_rsp_err;
    wire [32*N-1:0] ci_req_addr, ci_rsp_rdata;
    wire            b_req_valid, b_req_ready, b_rsp_valid, b_rsp_err;
    wire [31:0]     b_req_addr, b_req_wdata, b_rsp_rdata;
    wire [3:0]      b_req_wstrb;
`ifdef OOO_L2S
    wire [N-1:0]    ci_rsp_fast;
    wire            b_rsp_fast;
    ooo_l2s #(.N(N), .L2_BITS(`OOO_L2S)) l2s (
        .clk          (clk),
        .rst          (rst),
        .c_req_valid  (b_req_valid),
        .c_req_ready  (b_req_ready),
        .c_req_addr   (b_req_addr),
        .c_req_wdata  (b_req_wdata),
        .c_req_wstrb  (b_req_wstrb),
        .c_rsp_valid  (b_rsp_valid),
        .c_rsp_fast   (b_rsp_fast),
        .c_rsp_err    (b_rsp_err),
        .c_rsp_rdata  (b_rsp_rdata),
        .m_req_valid  (dbus_req_valid),
        .m_req_ready  (dbus_req_ready),
        .m_req_addr   (dbus_req_addr),
        .m_req_wdata  (dbus_req_wdata),
        .m_req_wstrb  (dbus_req_wstrb),
        .m_rsp_valid  (dbus_rsp_valid),
        .m_rsp_err    (dbus_rsp_err),
        .m_rsp_rdata  (dbus_rsp_rdata),
        .ci_req_valid (ci_req_valid),
        .ci_req_addr  (ci_req_addr),
        .ci_rsp_valid (ci_rsp_valid),
        .ci_rsp_fast  (ci_rsp_fast),
        .ci_rsp_err   (ci_rsp_err),
        .ci_rsp_rdata (ci_rsp_rdata),
        .mi_req_valid (ibus_req_valid),
        .mi_req_addr  (ibus_req_addr),
        .mi_rsp_valid (ibus_rsp_valid),
        .mi_rsp_err   (ibus_rsp_err),
        .mi_rsp_rdata (ibus_rsp_rdata),
        .x_en         (x_snoop_valid),
        .x_word       (x_snoop_word)
    );
`else
    assign ibus_req_valid = ci_req_valid;
    assign ibus_req_addr  = ci_req_addr;
    assign ci_rsp_valid   = ibus_rsp_valid;
    assign ci_rsp_err     = ibus_rsp_err;
    assign ci_rsp_rdata   = ibus_rsp_rdata;
    assign dbus_req_valid = b_req_valid;
    assign b_req_ready    = dbus_req_ready;
    assign dbus_req_addr  = b_req_addr;
    assign dbus_req_wdata = b_req_wdata;
    assign dbus_req_wstrb = b_req_wstrb;
    assign b_rsp_valid    = dbus_rsp_valid;
    assign b_rsp_err      = dbus_rsp_err;
    assign b_rsp_rdata    = dbus_rsp_rdata;
`endif

    // One core, as text: with MP_BIG the same parameters and ports are
    // given to two different modules, and Verilog has no other way to say
    // that once. (No comments inside: the retire trace, left open, is for
    // testbenches of the cores alone.)
`ifdef OOO_L2S
 `define MP_CORE_L2S .ibus_rsp_fast (ci_rsp_fast[g]), .dbus_rsp_fast (b_rsp_fast),
`else
 `define MP_CORE_L2S
`endif
`define MP_CORE(MOD) \
            MOD #( \
                .RESET_PC    (RESET_PC), \
                .PMP_ENTRIES (PMP_ENTRIES), \
                .MUL_FAST    (MUL_FAST), \
                .MUL_BITS    (MUL_BITS), \
                .RVC         (RVC), \
                .BPRED       (BPRED), \
                .SUPERVISOR  (SUPERVISOR), \
                .HARTID      (g) \
            ) core ( \
                .clk            (clk), \
                .rst            (rst), \
                .ibus_req_valid (ci_req_valid[g]), \
                .ibus_req_ready (1'b1), \
                .ibus_req_addr  (ci_req_addr[32*g +: 32]), \
                .ibus_rsp_valid (ci_rsp_valid[g]), \
                .ibus_rsp_err   (ci_rsp_err[g]), \
                .ibus_rsp_rdata (ci_rsp_rdata[32*g +: 32]), \
                `MP_CORE_L2S \
                .dbus_req_valid (c_req_valid[g]), \
                .dbus_req_ready (c_req_ready[g]), \
                .dbus_req_addr  (c_req_addr[32*g +: 32]), \
                .dbus_req_wdata (c_req_wdata[32*g +: 32]), \
                .dbus_req_wstrb (c_req_wstrb[4*g +: 4]), \
                .dbus_rsp_valid (c_rsp_valid[g]), \
                .dbus_rsp_err   (c_rsp_err[g]), \
                .dbus_rsp_rdata (c_rsp_rdata[32*g +: 32]), \
                .mp_lock_req    (c_lock_req[g]), \
                .mp_lock_grant  (c_lock_grant[g]), \
                .mp_snoop_valid (c_snoop_valid[g] || x_snoop_valid), \
                .mp_snoop_word  (x_snoop_valid ? x_snoop_word : c_snoop_word[30*g +: 30]), \
                .irq_software   (irq_software[g]), \
                .irq_timer      (irq_timer[g]), \
                .irq_external   (irq_external), \
                .rvfi_valid     (), .rvfi_trap      (), .rvfi_cause     (), .rvfi_tval      (), \
                .rvfi_csr_wen   (), .rvfi_csr_addr  (), .rvfi_csr_wdata (), .rvfi_insn      (), \
                .rvfi_pc_rdata  (), .rvfi_pc_wdata  (), .rvfi_rd_addr   (), .rvfi_rd_wdata  (), \
                .rvfi_mem_addr  (), .rvfi_mem_rmask (), .rvfi_mem_wmask (), .rvfi_mem_rdata (), \
                .rvfi_mem_wdata (), .rvfi_rs1_addr  (), .rvfi_rs2_addr  (), .rvfi_rs1_rdata (), \
                .rvfi_rs2_rdata (), \
                .dbus_req_ptw   (), .rvfi_mem_pword1 (), .rvfi_mem_pword2 () \
            );

    // With MP_BIG=<k> (roadmap X11; docs/MP.md, "Fast cores and small
    // cores") harts 0 to k-1 are rv32_core, which in that build is the
    // out-of-order core, and the others are the pipeline under the name the
    // build gives its copy (rv32_ecore, scripts/pe_gen.py). Both keep the
    // rules of the one bus (mp_bus.v), so nothing else here differs.
    genvar g;
    /* verilator lint_off PINCONNECTEMPTY */
    generate
        for (g = 0; g < N; g = g + 1) begin : hart
`ifdef MP_BIG
            if (g < `MP_BIG) begin : big
                `MP_CORE(rv32_core)
            end else begin : little
                `MP_CORE(rv32_ecore)
            end
`else
            `MP_CORE(rv32_core)
`endif
        end
    endgenerate
    /* verilator lint_on PINCONNECTEMPTY */
`undef MP_CORE
`undef MP_CORE_L2S

    /* verilator lint_off PINCONNECTEMPTY */
    mp_bus #(.N(N)) bus (
        .clk           (clk),
        .rst           (rst),
        .c_req_valid   (c_req_valid),
        .c_req_ready   (c_req_ready),
        .c_req_addr    (c_req_addr),
        .c_req_wdata   (c_req_wdata),
        .c_req_wstrb   (c_req_wstrb),
        .c_rsp_valid   (c_rsp_valid),
        .c_rsp_err     (c_rsp_err),
        .c_rsp_rdata   (c_rsp_rdata),
        .c_lock_req    (c_lock_req),
        .c_lock_grant  (c_lock_grant),
        .c_snoop_valid (c_snoop_valid),
        .c_snoop_word  (c_snoop_word),
        .mask          ({N{1'b1}}),
        .m_req_valid   (b_req_valid),
        .m_req_ready   (b_req_ready),
        .m_req_addr    (b_req_addr),
        .m_req_wdata   (b_req_wdata),
        .m_req_wstrb   (b_req_wstrb),
        .m_req_core    (),
        .m_rsp_valid   (b_rsp_valid),
        .m_rsp_err     (b_rsp_err),
        .m_rsp_rdata   (b_rsp_rdata)
    );
    /* verilator lint_on PINCONNECTEMPTY */
endmodule

`default_nettype wire
