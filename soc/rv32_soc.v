// rv32_soc.v - the system on chip: core, RAM, UART, timer, GPIO, video.
//
// Memory map (docs/SOC.md has the register details):
//   0x0001_0000  boot ROM, only with BOOT_ROM = 1; execution then starts
//                here (instruction fetches only)                soc_bootrom.v
//   0x0200_0000  timer and software interrupt (CLINT layout)   soc_timer.v
//   0x1000_0000  UART (its receive interrupt is the external interrupt) soc_uart.v
//   0x1001_0000  GPIO: 0x0 outputs (LEDs), 0x4 inputs (buttons)
//   0x1002_0000  size of the disk in bytes, read only (0: there is none)
//   0x2000_0000  framebuffer, one pixel per word, only with VIDEO = 1
//   0x2002_0000  video registers and palette                    soc_video.v
//   0x2005_0000  the neural engine's registers, only if compiled with
//                SOC_NPU defined                             npu/npu.v
//   0x2004_0000  the GPU's registers, only if compiled with SOC_GPU
//                defined (and VIDEO = 1)                     gpu/rtl/gpu.v
//   0x3000_0000  the disk's contents, only with DISK = 1: a memory outside
//                the SoC, reached through the disk_* ports
//   0x8000_0000  RAM, RAM_WORDS * 4 bytes; execution starts here unless
//                there is a boot ROM
// Anything else answers with a bus error, which the core turns into an
// access fault.
//
// Every device answers in the cycle after the request (block RAM timing) and
// is always ready, so a request is accepted the moment the core offers it.
// The one exception exists only with the GPU: a request for a pixel waits
// while the GPU is drawing, because the framebuffer's port is then the GPU's.
//
// The GPU (docs/GPU.md) is not a parameter but a macro, SOC_GPU: everything
// about it in this file and in soc_video.v is between `ifdef SOC_GPU and
// `endif, so that a build without it (every build for the board) reads
// exactly the source it read before the GPU existed, and synthesis and
// place and route cannot come out differently because of it.
//
// Several cores (docs/MP.md) are a macro in the same way: compiled with
// The neural engine (docs/NPU.md; its registers at 0x2005_0000, 16 words)
// is a macro too, SOC_NPU, for the same reason: everything about it is
// between `ifdef SOC_NPU and `endif. It reads and writes RAM through the
// data port in cycles the processor leaves free (after the GPU, if both
// ask); the processor never waits for it. A word it writes is shown to
// the processor as another core's write is (mp_snoop_*), so that a
// reservation on it ends and the out-of-order core's caches drop it.
//
// SOC_MP defined as a number of two or more, that many pipelines
// (rtl_mp/mp_cores.v) stand where the one core does, sharing the data bus
// below through rtl_mp/mp_bus.v; the RAM has an instruction port for each
// (rtl_mp/mp_ram.v), the timer block an msip and an mtimecmp for each
// (rtl_mp/mp_timer.v), and the UART's interrupt goes to all of them.
// Simulation only, and without a boot ROM (BOOT_ROM = 0): only hart 0's
// fetches would reach it.
`default_nettype none

module rv32_soc #(
    parameter        RAM_WORDS   = 4096,    // 16 KiB
    parameter        RAM_AW      = 12,      // RAM_WORDS <= 2**RAM_AW
    parameter [15:0] UART_DIV    = 16'd233, // clock cycles per bit - 1
    parameter        PMP_ENTRIES = 0,
    parameter        MUL_FAST    = 0,
    parameter        MUL_BITS    = 4,
    parameter        RVC         = 1,
    parameter        BPRED       = 1,
    // 1: the core has supervisor and user modes and paging, which the
    // operating system (os/, docs/OS.md) needs. The SoC's interrupts stay
    // machine interrupts; machine-mode firmware passes them on.
    parameter        SUPERVISOR  = 0,
    // 1: the disk_* ports lead to a disk: a memory of up to 64 MiB that
    // keeps its contents without power, read and written a word at a time
    // with the timing of the RAM. In simulation the testbench is that
    // memory (tb/tb_soc.v). 0: the size register reads 0 and nothing is
    // at the disk's addresses.
    parameter        DISK        = 0,
    // 1: a ROM of BOOT_WORDS words at 0x0001_0000 holds the UART bootloader
    // (sw/boot) and the core starts there. Its contents come from two files
    // of 16-bit hex words, the low and the high half of each instruction
    // (scripts/build_boot.py writes them).
    parameter        BOOT_ROM    = 0,
    parameter        BOOT_AW     = 8,       // 2**BOOT_AW words
    parameter        BOOT_LO     = "build/boot/boot_lo.hex",
    parameter        BOOT_HI     = "build/boot/boot_hi.hex",
    // How the memories are built: 0 is the design; the others are fallbacks
    // for a board on which its block RAM does not work (docs/FPGA.md,
    // "Fallbacks").
    //   RAM_KIND   0: soc_ram.v   1: soc_ram_banks.v (2048 x 8 blocks)
    //              2: soc_ram_lut.v (no block RAM; RAM_WORDS at most 128)
    //   BOOT_LOGIC 1: the boot ROM is built from LUTs
    /* verilator lint_off UNUSEDPARAM */
    // (not used with SOC_MP: the memory is then rtl_mp/mp_ram.v)
    parameter        RAM_KIND    = 0,
    /* verilator lint_on UNUSEDPARAM */
    parameter        BOOT_LOGIC  = 0,
    // 1: the framebuffer and video timing of soc_video.v, whose header
    // explains the parameters below. The clock must then be the pixel clock
    // of the video mode (27 MHz for the default, 720x480p).
    parameter        VIDEO       = 0,
    parameter        FB_W        = 160,
    parameter        FB_H        = 120,
    parameter        FB_AW       = 15,
    parameter        FB_SCALE    = 4,
    parameter        H_ACTIVE    = 720,
    parameter        H_FP        = 16,
    parameter        H_SYNC      = 62,
    parameter        H_BP        = 60,
    parameter        V_ACTIVE    = 480,
    parameter        V_FP        = 9,
    parameter        V_SYNC      = 6,
    parameter        V_BP        = 30
) (
    input  wire       clk,
    input  wire       rst,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] gpio_out,
    input  wire [1:0] gpio_in,
    // Picture (all zero without VIDEO): 8 bits per colour, sync active low,
    // vid_de high while the colours are a pixel of the screen.
    output wire [7:0] vid_r,
    output wire [7:0] vid_g,
    output wire [7:0] vid_b,
    output wire       vid_hsync,
    output wire       vid_vsync,
    output wire       vid_de,
    // The disk (DISK = 1): a request in every cycle disk_en is high, for
    // the word disk_addr, written where disk_wstrb is set; disk_rdata is
    // that word in the next cycle. disk_bytes is its size and must not
    // change.
    output wire        disk_en,
    output wire [23:0] disk_addr,
    output wire [3:0]  disk_wstrb,
    output wire [31:0] disk_wdata,
    input  wire [31:0] disk_rdata,
    input  wire [31:0] disk_bytes
);
    localparam [31:0] RAM_BASE  = 32'h8000_0000;
    localparam [31:0] BOOT_BASE = 32'h0001_0000;

    wire        ibus_req_valid, ibus_rsp_err;
    wire        dbus_req_valid;
    wire [31:0] ibus_rsp_rdata, ibus_ram_rdata, ibus_rom_rdata, dbus_req_wdata;
    // Bus addresses are word-aligned: bits 1:0 are always zero and unused.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] ibus_req_addr, dbus_req_addr;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [3:0]  dbus_req_wstrb;
`ifdef SOC_MP
    localparam NC = `SOC_MP;        // cores
    wire [NC-1:0]  irq_software, irq_timer;
    // Hart 0's instruction port is the one below, as with one core; these
    // are the other harts'.
    wire [NC-2:0]          ix_req_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [32*(NC-1)-1:0]   ix_req_addr;     // word-aligned, as above
    /* verilator lint_on UNUSEDSIGNAL */
    wire [32*(NC-1)-1:0]   ix_rsp_rdata;
    reg  [NC-2:0]          ix_rsp_valid, ix_err_q;
    wire [RAM_AW*(NC-1)-1:0] ix_word;
    wire [NC-2:0]          ix_in_ram;
    wire        irq_uart;
`else
    wire        irq_software, irq_timer, irq_uart;
`endif
`ifdef SOC_GPU
    wire        gpu_busy;           // the GPU is drawing
    wire        d_stall;            // the processor's request waits for it
`endif
`ifdef SOC_NPU
    wire        n_wr;               // the neural engine writes a word of RAM
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] n_addr;             // word-aligned: bits 1:0 are not used
    /* verilator lint_on UNUSEDSIGNAL */
`endif

    reg         ibus_rsp_valid, dbus_rsp_valid;
    reg         i_err_q;
    reg         i_rom_q;            // the boot ROM answers the fetch
    reg         d_err_q;
    reg  [1:0]  d_sel_q;            // which device answers
    reg  [31:0] d_reg_q;            // read data from a register (not RAM)

    localparam [1:0] SEL_RAM = 2'd0, SEL_REG = 2'd1, SEL_PIX = 2'd2, SEL_DISK = 2'd3;   // values of d_sel_q

    wire [31:0] dbus_ram_rdata, dbus_pix_rdata;
    wire        dbus_rsp_err   = d_err_q;
    wire [31:0] dbus_rsp_rdata = (d_sel_q == SEL_RAM)  ? dbus_ram_rdata :
                                 (d_sel_q == SEL_PIX)  ? dbus_pix_rdata :
                                 (d_sel_q == SEL_DISK) ? disk_rdata : d_reg_q;

`ifdef SOC_MP
    mp_cores #(
        .N           (NC),
        .RESET_PC    (RAM_BASE),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED),
        .SUPERVISOR  (SUPERVISOR)
    ) cores (
        .clk            (clk),
        .rst            (rst),
        .ibus_req_valid ({ix_req_valid, ibus_req_valid}),
        .ibus_req_addr  ({ix_req_addr, ibus_req_addr}),
        .ibus_rsp_valid ({ix_rsp_valid, ibus_rsp_valid}),
        .ibus_rsp_err   ({ix_err_q, ibus_rsp_err}),
        .ibus_rsp_rdata ({ix_rsp_rdata, ibus_rsp_rdata}),
        .dbus_req_valid (dbus_req_valid),
 `ifdef SOC_GPU
        .dbus_req_ready (!d_stall),
 `else
        .dbus_req_ready (1'b1),
 `endif
        .dbus_req_addr  (dbus_req_addr),
        .dbus_req_wdata (dbus_req_wdata),
        .dbus_req_wstrb (dbus_req_wstrb),
        .dbus_rsp_valid (dbus_rsp_valid),
        .dbus_rsp_err   (dbus_rsp_err),
        .dbus_rsp_rdata (dbus_rsp_rdata),
`ifdef SOC_NPU
        .x_snoop_valid (n_wr), .x_snoop_word (n_addr[31:2]),
`else
        .x_snoop_valid (1'b0), .x_snoop_word (30'd0),
`endif
        .irq_software (irq_software), .irq_timer (irq_timer),   // a bit for each hart
        .irq_external (irq_uart)
    );

    // The other harts' fetches: RAM only, answered in the next cycle.
    genvar gi;
    generate
        for (gi = 0; gi < NC - 1; gi = gi + 1) begin : g_ix
            wire [29:0] w = ix_req_addr[32*gi + 2 +: 30] - RAM_BASE[31:2];
            assign ix_word[RAM_AW*gi +: RAM_AW] = w[RAM_AW-1:0];
            assign ix_in_ram[gi]                = w < RAM_WORDS;
        end
    endgenerate
    always @(posedge clk) begin
        if (rst)
            ix_rsp_valid <= {(NC-1){1'b0}};
        else begin
            ix_rsp_valid <= ix_req_valid;
            ix_err_q     <= ~ix_in_ram;
        end
    end
`else
    rv32_core #(
        .RESET_PC    (BOOT_ROM != 0 ? BOOT_BASE : RAM_BASE),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED),
        .SUPERVISOR  (SUPERVISOR)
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
`ifdef SOC_GPU
        .dbus_req_ready (!d_stall),
`else
        .dbus_req_ready (1'b1),
`endif
        .dbus_req_addr  (dbus_req_addr),
        .dbus_req_wdata (dbus_req_wdata),
        .dbus_req_wstrb (dbus_req_wstrb),
        .dbus_rsp_valid (dbus_rsp_valid),
        .dbus_rsp_err   (dbus_rsp_err),
        .dbus_rsp_rdata (dbus_rsp_rdata),
        .irq_software   (irq_software),
        .irq_timer      (irq_timer),
        .irq_external   (irq_uart),
        /* verilator lint_off PINCONNECTEMPTY */
        // The retire trace is for simulation testbenches of the core alone.
        .rvfi_valid     (), .rvfi_trap      (), .rvfi_cause     (), .rvfi_tval      (),
        .rvfi_csr_wen   (), .rvfi_csr_addr  (), .rvfi_csr_wdata (), .rvfi_insn      (),
        .rvfi_pc_rdata  (), .rvfi_pc_wdata  (), .rvfi_rd_addr   (), .rvfi_rd_wdata  (),
        .rvfi_mem_addr  (), .rvfi_mem_rmask (), .rvfi_mem_wmask (), .rvfi_mem_rdata (),
        .rvfi_mem_wdata (), .rvfi_rs1_addr  (), .rvfi_rs2_addr  (), .rvfi_rs1_rdata (),
        .rvfi_rs2_rdata (),
        // (The page-table walker's reads are ordinary reads here.)
        .dbus_req_ptw   (), .rvfi_mem_pword1 (), .rvfi_mem_pword2 (),
        // One core: the lock on the data bus is always its own, and no
        // other core stores.
        .mp_lock_req    (),
        /* verilator lint_on PINCONNECTEMPTY */
        .mp_lock_grant  (1'b1),
`ifdef SOC_NPU
        // (The neural engine does: its writes are shown as another core's.)
        .mp_snoop_valid (n_wr),
        .mp_snoop_word  (n_addr[31:2])
`else
        .mp_snoop_valid (1'b0),
        .mp_snoop_word  (30'd0)
`endif
    );
`endif

    // ------------------------------------------------------ address decode
    // Word index into RAM (wraps for addresses below the base, which then
    // fail the range check).
    wire [29:0] i_word   = ibus_req_addr[31:2] - RAM_BASE[31:2];
    wire [29:0] d_word   = dbus_req_addr[31:2] - RAM_BASE[31:2];
    wire        i_in_ram = i_word < RAM_WORDS;
    wire        i_in_rom = BOOT_ROM != 0 &&
                           ibus_req_addr[31:BOOT_AW+2] == BOOT_BASE[31:BOOT_AW+2];
    wire        d_in_ram = d_word < RAM_WORDS;

    wire        d_timer  = dbus_req_addr[31:16] == 16'h0200;
    wire        d_uart   = dbus_req_addr[31:4]  == 28'h1000_000;
    wire        d_gpio   = dbus_req_addr[31:3]  == 29'h0200_2000;       // 0x1001_0000, 0x1001_0004
    // Video: pixels at 0x2000_0000 (up to 2**15 words), registers at
    // 0x2002_0000.
    wire        d_pix    = VIDEO != 0 && dbus_req_addr[31:17] == 15'h1000;
    wire        d_vreg   = VIDEO != 0 && dbus_req_addr[31:17] == 15'h1001;
`ifdef SOC_GPU
    // The GPU: its registers; and while it draws, the processor waits
    // with any request for a pixel.
    wire        d_gpu    = dbus_req_addr[31:4] == 28'h2004_000;
    assign      d_stall  = gpu_busy && d_pix;
    wire        d_fire   = dbus_req_valid && !d_stall;
`else
    wire        d_fire   = dbus_req_valid;
`endif
`ifdef SOC_NPU
    wire        d_npu    = dbus_req_addr[31:6] == 26'h080_1400;         // 0x2005_0000, 16 words
`endif
    // Disk: its size register always exists; its contents are the 64 MiB
    // at 0x3000_0000, as far as the disk goes.
    wire        d_dsize  = dbus_req_addr[31:2] == 30'h0400_8000;        // 0x1002_0000
    wire [31:0] disk_size = DISK != 0 ? disk_bytes : 32'd0;
    wire        d_disk   = DISK != 0 && dbus_req_addr[31:26] == 6'b0011_00 &&
                           {6'd0, dbus_req_addr[25:2], 2'b00} < disk_size;
    assign disk_en    = d_fire && d_disk;
    assign disk_addr  = dbus_req_addr[25:2];
    assign disk_wstrb = dbus_req_wstrb;
    assign disk_wdata = dbus_req_wdata;

`ifdef SOC_GPU
    // ------------------------------------------------- the GPU's bus master
    // It reads RAM, and only RAM, through the data port in cycles in which
    // the processor does not use the bus; the processor never waits for it.
    wire        g_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] g_addr;             // word-aligned: bits 1:0 are not used
    /* verilator lint_on UNUSEDSIGNAL */
    reg         g_ready, g_err;
    wire [29:0] g_word   = g_addr[31:2] - RAM_BASE[31:2];
    wire        g_in_ram = g_word < RAM_WORDS;
    wire        g_gnt    = g_valid && !g_ready && !d_fire;
 `define SOC_RAM_B_EN    ((d_fire && d_in_ram) || (g_gnt && g_in_ram))
 `define SOC_RAM_B_ADDR  (g_gnt ? g_word[RAM_AW-1:0] : d_word[RAM_AW-1:0])
 `define SOC_RAM_B_WSTRB (g_gnt ? 4'b0000 : dbus_req_wstrb)
`else
 `define SOC_RAM_B_EN    d_fire && d_in_ram
 `define SOC_RAM_B_ADDR  d_word[RAM_AW-1:0]
 `define SOC_RAM_B_WSTRB dbus_req_wstrb
`endif

`ifdef SOC_NPU
    // --------------------------------------- the neural engine's bus master
    // As the GPU's, with writes; when both ask in a free cycle the GPU goes
    // first.
    wire        n_valid, n_we;
    wire [31:0] n_wdata;
    reg         n_ready, n_err;
    wire [29:0] n_word   = n_addr[31:2] - RAM_BASE[31:2];
    wire        n_in_ram = n_word < RAM_WORDS;
 `ifdef SOC_GPU
    wire        n_gnt    = n_valid && !n_ready && !d_fire && !g_gnt;
 `else
    wire        n_gnt    = n_valid && !n_ready && !d_fire;
 `endif
    // The RAM's data port is the engine's when it is granted, and else
    // whose it was without the engine.
 `define SOC_RAM_B_EN2    ((`SOC_RAM_B_EN) || (n_gnt && n_in_ram))
 `define SOC_RAM_B_ADDR2  (n_gnt ? n_word[RAM_AW-1:0] : `SOC_RAM_B_ADDR)
 `define SOC_RAM_B_WSTRB2 (n_gnt ? {4{n_we}} : `SOC_RAM_B_WSTRB)
 `define SOC_RAM_B_WDATA  (n_gnt ? n_wdata : dbus_req_wdata)
    assign      n_wr     = n_gnt && n_we && n_in_ram;
`else
 `define SOC_RAM_B_EN2    `SOC_RAM_B_EN
 `define SOC_RAM_B_ADDR2  `SOC_RAM_B_ADDR
 `define SOC_RAM_B_WSTRB2 `SOC_RAM_B_WSTRB
 `define SOC_RAM_B_WDATA  dbus_req_wdata
`endif

    // -------------------------------------------------------------- devices
    // One of three memories with the same ports (the block has one name
    // whichever it is, so that the path to the memory does not depend on
    // the kind).
    generate
`ifdef SOC_MP
        if (1) begin : g_ram
            mp_ram #(.N(NC), .WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
                .clk     (clk),
                .a_addr  ({ix_word, i_word[RAM_AW-1:0]}),
                .a_rdata ({ix_rsp_rdata, ibus_ram_rdata}),
                .b_en    (`SOC_RAM_B_EN2),
                .b_addr  (`SOC_RAM_B_ADDR2),
                .b_wstrb (`SOC_RAM_B_WSTRB2),
                .b_wdata (`SOC_RAM_B_WDATA),
                .b_rdata (dbus_ram_rdata)
            );
        end
`else
        if (RAM_KIND == 0) begin : g_ram
            soc_ram #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
                .clk     (clk),
                .a_addr  (i_word[RAM_AW-1:0]),
                .a_rdata (ibus_ram_rdata),
                .b_en    (`SOC_RAM_B_EN2),
                .b_addr  (`SOC_RAM_B_ADDR2),
                .b_wstrb (`SOC_RAM_B_WSTRB2),
                .b_wdata (`SOC_RAM_B_WDATA),
                .b_rdata (dbus_ram_rdata)
            );
        end else if (RAM_KIND == 1) begin : g_ram
            soc_ram_banks #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
                .clk     (clk),
                .a_addr  (i_word[RAM_AW-1:0]),
                .a_rdata (ibus_ram_rdata),
                .b_en    (`SOC_RAM_B_EN2),
                .b_addr  (`SOC_RAM_B_ADDR2),
                .b_wstrb (`SOC_RAM_B_WSTRB2),
                .b_wdata (`SOC_RAM_B_WDATA),
                .b_rdata (dbus_ram_rdata)
            );
        end else begin : g_ram
            soc_ram_lut #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
                .clk     (clk),
                .a_addr  (i_word[RAM_AW-1:0]),
                .a_rdata (ibus_ram_rdata),
                .b_en    (`SOC_RAM_B_EN2),
                .b_addr  (`SOC_RAM_B_ADDR2),
                .b_wstrb (`SOC_RAM_B_WSTRB2),
                .b_wdata (`SOC_RAM_B_WDATA),
                .b_rdata (dbus_ram_rdata)
            );
        end
`endif
    endgenerate

    generate
        if (BOOT_ROM != 0) begin : g_boot
            if (BOOT_LOGIC == 0) begin : g_rom
                soc_bootrom #(.AW(BOOT_AW), .HEX_LO(BOOT_LO), .HEX_HI(BOOT_HI)) rom (
                    .clk   (clk),
                    .addr  (ibus_req_addr[BOOT_AW+1:2]),
                    .rdata (ibus_rom_rdata)
                );
            end else begin : g_rom
                soc_bootrom_logic #(.AW(BOOT_AW), .HEX_LO(BOOT_LO), .HEX_HI(BOOT_HI)) rom (
                    .clk   (clk),
                    .addr  (ibus_req_addr[BOOT_AW+1:2]),
                    .rdata (ibus_rom_rdata)
                );
            end
        end else begin : g_noboot
            assign ibus_rom_rdata = 32'd0;
        end
    endgenerate
    assign ibus_rsp_rdata = i_rom_q ? ibus_rom_rdata : ibus_ram_rdata;

    wire [31:0] timer_rdata, uart_rdata;
    wire        timer_exists;

`ifdef SOC_MP
  `ifdef MP_BIG
    // Two kinds of core (rtl_mp/mp_cores.v): the timer block says which.
    mp_timer #(.N(NC), .BIG(`MP_BIG)) timer (
  `else
    mp_timer #(.N(NC)) timer (
  `endif
`else
    soc_timer timer (
`endif
        .clk          (clk),
        .rst          (rst),
        .sel          (d_fire && d_timer),
        .addr         (dbus_req_addr[15:2]),
        .wstrb        (dbus_req_wstrb),
        .wdata        (dbus_req_wdata),
        .rdata        (timer_rdata),
        .exists       (timer_exists),
        .irq_software (irq_software),
        .irq_timer    (irq_timer)
    );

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
        .irq   (irq_uart)
    );

    // GPIO: outputs are a register; inputs go through two flip-flops because
    // buttons are not synchronous to the clock.
    reg  [5:0] gpio_out_q;
    reg  [1:0] gpio_in_s1, gpio_in_s2;
    assign gpio_out = gpio_out_q;
    wire [31:0] gpio_rdata = dbus_req_addr[2] ? {30'd0, gpio_in_s2} : {26'd0, gpio_out_q};

`ifdef SOC_GPU
    // The GPU. It draws through the video device's framebuffer port, so it
    // is of use only with VIDEO = 1.
    wire [31:0]      gpu_rdata;
    /* verilator lint_off UNUSEDSIGNAL */
    // Its framebuffer port has no reader without VIDEO.
    wire [FB_AW-1:0] gfb_addr;
    wire             gfb_we;
    wire [3:0]       gfb_wdata;
    /* verilator lint_on UNUSEDSIGNAL */
    gpu #(.FB_W(FB_W), .FB_H(FB_H), .FB_AW(FB_AW)) gpu (
        .clk       (clk),
        .rst       (rst),
        .reg_sel   (d_fire && d_gpu),
        .reg_addr  (dbus_req_addr[3:2]),
        .reg_wstrb (dbus_req_wstrb),
        .reg_wdata (dbus_req_wdata),
        .reg_rdata (gpu_rdata),
        .m_valid   (g_valid),
        .m_addr    (g_addr),
        .m_ready   (g_ready),
        .m_err     (g_err),
        .m_rdata   (dbus_ram_rdata),
        .fb_addr   (gfb_addr),
        .fb_we     (gfb_we),
        .fb_wdata  (gfb_wdata),
        .fb_rdata  (dbus_pix_rdata[3:0]),
        .busy      (gpu_busy)
    );
`endif

`ifdef SOC_NPU
    // The neural engine (npu/npu.v, docs/NPU.md).
    wire [31:0] npu_rdata;
    /* verilator lint_off UNUSEDSIGNAL */
    wire        npu_busy;           // programs poll its CTRL register
    /* verilator lint_on UNUSEDSIGNAL */
    npu npu (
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
        .m_rdata   (dbus_ram_rdata),
        .busy      (npu_busy)
    );
`endif

    // Video.
    wire [31:0] video_rdata;
    wire        video_exists;
    generate
        if (VIDEO != 0) begin : g_video
            soc_video #(
                .FB_W(FB_W), .FB_H(FB_H), .FB_AW(FB_AW), .SCALE(FB_SCALE),
                .H_ACTIVE(H_ACTIVE), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
                .V_ACTIVE(V_ACTIVE), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP)
            ) video (
                .clk       (clk),
                .rst       (rst),
                .sel_pix   (d_fire && d_pix),
                .sel_reg   (d_fire && d_vreg),
                .addr      (dbus_req_addr[16:2]),
                .we        (dbus_req_wstrb[0]),
                .wdata     (dbus_req_wdata[11:0]),
                .rdata_pix (dbus_pix_rdata),
                .rdata_reg (video_rdata),
                .exists    (video_exists),
`ifdef SOC_GPU
                .g_en      (gpu_busy),
                .g_addr    (gfb_addr),
                .g_we      (gfb_we),
                .g_wdata   (gfb_wdata),
`endif
                .vid_r     (vid_r),
                .vid_g     (vid_g),
                .vid_b     (vid_b),
                .vid_hsync (vid_hsync),
                .vid_vsync (vid_vsync),
                .vid_de    (vid_de)
            );
        end else begin : g_novideo
            assign dbus_pix_rdata = 32'd0;
            assign video_rdata    = 32'd0;
            assign video_exists   = 1'b0;
            assign vid_r          = 8'd0;
            assign vid_g          = 8'd0;
            assign vid_b          = 8'd0;
            assign vid_hsync      = 1'b1;
            assign vid_vsync      = 1'b1;
            assign vid_de         = 1'b0;
        end
    endgenerate

`ifdef SOC_GPU
    wire d_reg_ok = (d_timer && timer_exists) || d_uart || d_gpio || d_dsize || d_disk || d_gpu ||
 `ifdef SOC_NPU
                    d_npu ||
 `endif
                    ((d_pix || d_vreg) && video_exists);
`else
    wire d_reg_ok = (d_timer && timer_exists) || d_uart || d_gpio || d_dsize || d_disk ||
 `ifdef SOC_NPU
                    d_npu ||
 `endif
                    ((d_pix || d_vreg) && video_exists);
`endif

    always @(posedge clk) begin
        gpio_in_s1 <= gpio_in;
        gpio_in_s2 <= gpio_in_s1;
        if (rst) begin
            ibus_rsp_valid <= 1'b0;
            dbus_rsp_valid <= 1'b0;
            gpio_out_q     <= 6'd0;
`ifdef SOC_GPU
            g_ready        <= 1'b0;
`endif
`ifdef SOC_NPU
            n_ready        <= 1'b0;
`endif
        end else begin
`ifdef SOC_GPU
            g_ready        <= g_gnt;
            g_err          <= !g_in_ram;
`endif
`ifdef SOC_NPU
            n_ready        <= n_gnt;
            n_err          <= !n_in_ram;
`endif
            ibus_rsp_valid <= ibus_req_valid;
            i_err_q        <= !(i_in_ram || i_in_rom);
            i_rom_q        <= i_in_rom;

            dbus_rsp_valid <= d_fire;
            d_err_q        <= !(d_in_ram || d_reg_ok);
            d_sel_q        <= d_in_ram ? SEL_RAM : d_pix ? SEL_PIX : d_disk ? SEL_DISK : SEL_REG;
            d_reg_q        <= d_timer ? timer_rdata :
                              d_uart  ? uart_rdata  :
                              d_vreg  ? video_rdata :
`ifdef SOC_GPU
                              d_gpu   ? gpu_rdata   :
`endif
`ifdef SOC_NPU
                              d_npu   ? npu_rdata   :
`endif
                              d_dsize ? disk_size   : gpio_rdata;

            if (d_fire && d_gpio && !dbus_req_addr[2] && dbus_req_wstrb[0])
                gpio_out_q <= dbus_req_wdata[5:0];
        end
    end

    assign ibus_rsp_err = i_err_q;
endmodule

`undef SOC_RAM_B_EN
`undef SOC_RAM_B_ADDR
`undef SOC_RAM_B_WSTRB
`undef SOC_RAM_B_WDATA
`undef SOC_RAM_B_EN2
`undef SOC_RAM_B_ADDR2
`undef SOC_RAM_B_WSTRB2
`default_nettype wire
