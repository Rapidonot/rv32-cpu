// rv32_soc.v - the system on chip: core, RAM, UART, timer, GPIO.
//
// Memory map (docs/SOC.md has the register details):
//   0x0001_0000  boot ROM, only with BOOT_ROM = 1; execution then starts
//                here (instruction fetches only)                soc_bootrom.v
//   0x0200_0000  timer and software interrupt (CLINT layout)   soc_timer.v
//   0x1000_0000  UART (its receive interrupt is the external interrupt) soc_uart.v
//   0x1001_0000  GPIO: 0x0 outputs (LEDs), 0x4 inputs (buttons)
//   0x8000_0000  RAM, RAM_WORDS * 4 bytes; execution starts here unless
//                there is a boot ROM
// Anything else answers with a bus error, which the core turns into an
// access fault.
//
// Every device answers in the cycle after the request (block RAM timing) and
// is always ready, so a request is accepted the moment the core offers it.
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
    // 1: a ROM of BOOT_WORDS words at 0x0001_0000 holds the UART bootloader
    // (sw/boot) and the core starts there. Its contents come from two files
    // of 16-bit hex words, the low and the high half of each instruction
    // (scripts/build_boot.py writes them).
    parameter        BOOT_ROM    = 0,
    parameter        BOOT_AW     = 8,       // 2**BOOT_AW words
    parameter        BOOT_LO     = "build/boot/boot_lo.hex",
    parameter        BOOT_HI     = "build/boot/boot_hi.hex"
) (
    input  wire       clk,
    input  wire       rst,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] gpio_out,
    input  wire [1:0] gpio_in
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
    wire        irq_software, irq_timer, irq_uart;

    reg         ibus_rsp_valid, dbus_rsp_valid;
    reg         i_err_q;
    reg         i_rom_q;            // the boot ROM answers the fetch
    reg         d_err_q;
    reg  [1:0]  d_sel_q;            // which device answers
    reg  [31:0] d_reg_q;            // read data from a register (not RAM)

    localparam [1:0] SEL_RAM = 2'd0, SEL_REG = 2'd1;    // values of d_sel_q

    wire [31:0] dbus_ram_rdata;
    wire        dbus_rsp_err   = d_err_q;
    wire [31:0] dbus_rsp_rdata = (d_sel_q == SEL_RAM) ? dbus_ram_rdata : d_reg_q;

    rv32_core #(
        .RESET_PC    (BOOT_ROM != 0 ? BOOT_BASE : RAM_BASE),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED)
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
        .rvfi_rs2_rdata ()
        /* verilator lint_on PINCONNECTEMPTY */
    );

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
    wire        d_fire   = dbus_req_valid;

    // -------------------------------------------------------------- devices
    soc_ram #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
        .clk     (clk),
        .a_addr  (i_word[RAM_AW-1:0]),
        .a_rdata (ibus_ram_rdata),
        .b_en    (d_fire && d_in_ram),
        .b_addr  (d_word[RAM_AW-1:0]),
        .b_wstrb (dbus_req_wstrb),
        .b_wdata (dbus_req_wdata),
        .b_rdata (dbus_ram_rdata)
    );

    generate
        if (BOOT_ROM != 0) begin : g_boot
            soc_bootrom #(.AW(BOOT_AW), .HEX_LO(BOOT_LO), .HEX_HI(BOOT_HI)) rom (
                .clk   (clk),
                .addr  (ibus_req_addr[BOOT_AW+1:2]),
                .rdata (ibus_rom_rdata)
            );
        end else begin : g_noboot
            assign ibus_rom_rdata = 32'd0;
        end
    endgenerate
    assign ibus_rsp_rdata = i_rom_q ? ibus_rom_rdata : ibus_ram_rdata;

    wire [31:0] timer_rdata, uart_rdata;
    wire        timer_exists;

    soc_timer timer (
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

    wire d_reg_ok = (d_timer && timer_exists) || d_uart || d_gpio;

    always @(posedge clk) begin
        gpio_in_s1 <= gpio_in;
        gpio_in_s2 <= gpio_in_s1;
        if (rst) begin
            ibus_rsp_valid <= 1'b0;
            dbus_rsp_valid <= 1'b0;
            gpio_out_q     <= 6'd0;
        end else begin
            ibus_rsp_valid <= ibus_req_valid;
            i_err_q        <= !(i_in_ram || i_in_rom);
            i_rom_q        <= i_in_rom;

            dbus_rsp_valid <= d_fire;
            d_err_q        <= !(d_in_ram || d_reg_ok);
            d_sel_q        <= d_in_ram ? SEL_RAM : SEL_REG;
            d_reg_q        <= d_timer ? timer_rdata :
                              d_uart  ? uart_rdata  : gpio_rdata;

            if (d_fire && d_gpio && !dbus_req_addr[2] && dbus_req_wstrb[0])
                gpio_out_q <= dbus_req_wdata[5:0];
        end
    end

    assign ibus_rsp_err = i_err_q;
endmodule

`default_nettype wire
