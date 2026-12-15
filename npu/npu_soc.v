// npu_soc.v - the pipeline core (rtl/, unchanged) with the neural engine
// (npu/npu.v) beside it, for the engine's demo (roadmap N1, docs/NPU.md).
//
// Nothing in soc/ is changed for this: the parts are used as they are
// (soc/soc_ram.v, soc/soc_uart.v) and joined here the way soc/rv32_soc.v
// joins the GPU when compiled with SOC_GPU. The engine reaches RAM, and
// only RAM, through the RAM's data port in the cycles the processor does
// not use it; the processor never waits for it.
//
//   0x1000_0000   UART (soc/soc_uart.v), as in the SoC
//   0x2005_0000   the engine's registers, 16 words (npu/npu.v)
//   0x8000_0000   RAM, RAM_WORDS x 4 bytes; the core starts here
//
// Anything else is a bus error. No timer, no interrupts: the demo polls.
`default_nettype none

module npu_soc #(
    parameter        RAM_WORDS = 32768,
    parameter        RAM_AW    = 15,
    parameter [15:0] UART_DIV  = 16'd233,
    parameter        MUL_FAST  = 1,
    parameter        PMP_ENTRIES = 0,   // as soc/rv32_soc.v (linted with 4, as it is)
    parameter        NPU_N     = 8
) (
    input  wire clk,
    input  wire rst,
    output wire uart_tx,
    input  wire uart_rx,
    output wire npu_busy
);
    localparam [31:0] RAM_BASE = 32'h8000_0000;

    wire        ibus_req_valid, dbus_req_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] ibus_req_addr, dbus_req_addr;   // byte addresses: bits 1:0 are not used
    /* verilator lint_on UNUSEDSIGNAL */
    wire [31:0] dbus_req_wdata;
    wire [3:0]  dbus_req_wstrb;
    reg         ibus_rsp_valid, dbus_rsp_valid;
    wire        ibus_rsp_err, dbus_rsp_err;
    wire [31:0] ibus_rsp_rdata, dbus_rsp_rdata;

    rv32_core #(
        .RESET_PC    (RAM_BASE),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .RVC         (1),
        .BPRED       (1),
        .SUPERVISOR  (0)
    ) core (
        .clk            (clk),
        .rst            (rst),
        .ibus_req_valid (ibus_req_valid),
        .ibus_req_ready (1'b1),
        .ibus_req_addr  (ibus_req_addr),
        .ibus_rsp_valid (ibus_rsp_valid),
        .ibus_rsp_err   (ibus_rsp_err),
        .ibus_rsp_rdata (ibus_rsp_rdata),
        .dbus_req_valid (dbus_req_valid),
        .dbus_req_ready (1'b1),
        .dbus_req_addr  (dbus_req_addr),
        .dbus_req_wdata (dbus_req_wdata),
        .dbus_req_wstrb (dbus_req_wstrb),
        .dbus_rsp_valid (dbus_rsp_valid),
        .dbus_rsp_err   (dbus_rsp_err),
        .dbus_rsp_rdata (dbus_rsp_rdata),
        .irq_software   (1'b0),
        .irq_timer      (1'b0),
        .irq_external   (1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        // The retire trace is for testbenches of the core alone.
        .rvfi_valid     (), .rvfi_trap      (), .rvfi_cause     (), .rvfi_tval      (),
        .rvfi_csr_wen   (), .rvfi_csr_addr  (), .rvfi_csr_wdata (), .rvfi_insn      (),
        .rvfi_pc_rdata  (), .rvfi_pc_wdata  (), .rvfi_rd_addr   (), .rvfi_rd_wdata  (),
        .rvfi_mem_addr  (), .rvfi_mem_rmask (), .rvfi_mem_wmask (), .rvfi_mem_rdata (),
        .rvfi_mem_wdata (), .rvfi_rs1_addr  (), .rvfi_rs2_addr  (), .rvfi_rs1_rdata (),
        .rvfi_rs2_rdata (),
        .dbus_req_ptw   (), .rvfi_mem_pword1 (), .rvfi_mem_pword2 (),
        .mp_lock_req    (),
        /* verilator lint_on PINCONNECTEMPTY */
        .mp_lock_grant  (1'b1),
        .mp_snoop_valid (1'b0),
        .mp_snoop_word  (30'd0)
    );

    // ------------------------------------------------------ address decode
    wire [29:0] i_word   = ibus_req_addr[31:2] - RAM_BASE[31:2];
    wire [29:0] d_word   = dbus_req_addr[31:2] - RAM_BASE[31:2];
    wire        i_in_ram = i_word < RAM_WORDS;
    wire        d_in_ram = d_word < RAM_WORDS;
    wire        d_uart   = dbus_req_addr[31:4] == 28'h1000_000;
    wire        d_npu    = dbus_req_addr[31:6] == 26'h080_1400;   // 0x2005_0000
    wire        d_fire   = dbus_req_valid;

    // --------------------------------------------- the engine's bus master
    // As the GPU's in soc/rv32_soc.v, with writes.
    wire        n_valid, n_we;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] n_addr;             // word-aligned: bits 1:0 are not used
    /* verilator lint_on UNUSEDSIGNAL */
    wire [31:0] n_wdata;
    reg         n_ready, n_err;
    wire [29:0] n_word   = n_addr[31:2] - RAM_BASE[31:2];
    wire        n_in_ram = n_word < RAM_WORDS;
    wire        n_gnt    = n_valid && !n_ready && !d_fire;

    wire [31:0] ram_b_rdata;
    soc_ram #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
        .clk     (clk),
        .a_addr  (i_word[RAM_AW-1:0]),
        .a_rdata (ibus_rsp_rdata),
        .b_en    ((d_fire && d_in_ram) || (n_gnt && n_in_ram)),
        .b_addr  (n_gnt ? n_word[RAM_AW-1:0] : d_word[RAM_AW-1:0]),
        .b_wstrb (n_gnt ? {4{n_we}} : dbus_req_wstrb),
        .b_wdata (n_gnt ? n_wdata : dbus_req_wdata),
        .b_rdata (ram_b_rdata)
    );

    wire [31:0] uart_rdata;
    /* verilator lint_off UNUSEDSIGNAL */
    wire        uart_irq;           // no interrupts here
    /* verilator lint_on UNUSEDSIGNAL */
    soc_uart #(.DIV_RESET(UART_DIV)) uart (
        .clk   (clk),
        .rst   (rst),
        .sel   (d_fire && d_uart),
        .addr  (dbus_req_addr[3:2]),
        .wstrb (dbus_req_wstrb[1:0]),
        .wdata (dbus_req_wdata[15:0]),
        .rdata (uart_rdata),
        .tx    (uart_tx),
        .rx    (uart_rx),
        .irq   (uart_irq)
    );

    wire [31:0] npu_rdata;
    npu #(.N(NPU_N)) npu (
        .clk       (clk),
        .rst       (rst),
        .reg_sel   (d_fire && d_npu),
        .reg_addr  (dbus_req_addr[5:2]),
        .reg_we    (dbus_req_wstrb != 4'b0000),
        .reg_wdata (dbus_req_wdata),
        .reg_rdata (npu_rdata),
        .m_valid   (n_valid),
        .m_addr    (n_addr),
        .m_we      (n_we),
        .m_wdata   (n_wdata),
        .m_ready   (n_ready),
        .m_err     (n_err),
        .m_rdata   (ram_b_rdata),
        .busy      (npu_busy)
    );

    // ------------------------------------------------------------ responses
    reg        i_err_q, d_err_q, d_ram_q;
    reg [31:0] d_reg_q;
    always @(posedge clk) begin
        if (rst) begin
            ibus_rsp_valid <= 1'b0;
            dbus_rsp_valid <= 1'b0;
            n_ready        <= 1'b0;
        end else begin
            ibus_rsp_valid <= ibus_req_valid;
            i_err_q        <= !i_in_ram;
            dbus_rsp_valid <= d_fire;
            d_err_q        <= !(d_in_ram || d_uart || d_npu);
            d_ram_q        <= d_in_ram;
            d_reg_q        <= d_uart ? uart_rdata : npu_rdata;
            n_ready        <= n_gnt;
            n_err          <= !n_in_ram;
        end
    end
    assign ibus_rsp_err   = i_err_q;
    assign dbus_rsp_err   = d_err_q;
    assign dbus_rsp_rdata = d_ram_q ? ram_b_rdata : d_reg_q;
endmodule

`default_nettype wire
