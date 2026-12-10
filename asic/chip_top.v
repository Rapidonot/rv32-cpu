// chip_top.v - the pipeline SoC as a chip, for the layout of roadmap X3
// (docs/CHIP.md).
//
// The SoC is the one of the board's fallback without block RAM
// (tn9k_lut in fpga/tangnano9k/tn9k_fallbacks.v): the pipeline core, 512
// bytes of RAM (soc/soc_ram_lut.v) and the UART bootloader's ROM, both
// built from ordinary logic, because the open process's flow gives this
// design no memory blocks it can use as they are. Same parameters, same
// pins, same bootloader; only the reset differs from tn9k_top.v:
//
// A chip has no configuration that sets its flip-flops, so nothing here
// relies on an initial value. The reset button (or a power-on reset
// circuit on the board) must be held low for a moment after power-up: the
// SoC is held in reset from any cycle the button reads pressed until it
// has read released for 2**16 cycles, as on the FPGA.
//
// Nothing in rtl/ or soc/ is changed for this; the flow reads them as
// they are.
`default_nettype none

module chip_top #(
    parameter [15:0] UART_DIV = 16'd233     // 27 MHz / 234 = 115385 baud
) (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    reg        btn_s1, btn_s2;                  // synchroniser; 0 = pressed
    reg [16:0] rst_cnt;
    wire       rst = !rst_cnt[16];

    always @(posedge clk) begin
        btn_s1 <= btn_rst_n;
        btn_s2 <= btn_s1;
        if (!btn_s2)
            rst_cnt <= 17'd0;
        else if (rst)
            rst_cnt <= rst_cnt + 17'd1;
    end

    wire [5:0] gpio_out;
    assign led_n = ~gpio_out;

    rv32_soc #(
        .RAM_WORDS   (128),
        .RAM_AW      (7),
        .RAM_KIND    (2),
        .BOOT_LOGIC  (1),
        .BOOT_LO     ("build/boot-lut/boot_lo.hex"),
        .BOOT_HI     ("build/boot-lut/boot_hi.hex"),
        .UART_DIV    (UART_DIV),
        .PMP_ENTRIES (0),
        .MUL_FAST    (0),
        .MUL_BITS    (4),
        .RVC         (1),
        .BPRED       (1),
        .BOOT_ROM    (1)
    ) soc (
        .clk      (clk),
        .rst      (rst),
        .uart_tx  (uart_tx),
        .uart_rx  (uart_rx),
        .gpio_out (gpio_out),
        .gpio_in  ({btn_rst_n, btn_user_n}),
        /* verilator lint_off PINCONNECTEMPTY */
        // No video and no disk on this chip.
        .vid_r    (), .vid_g (), .vid_b (), .vid_hsync (), .vid_vsync (), .vid_de (),
        .disk_en  (), .disk_addr (), .disk_wstrb (), .disk_wdata (),
        /* verilator lint_on PINCONNECTEMPTY */
        .disk_rdata (32'd0), .disk_bytes (32'd0)
    );
endmodule

`default_nettype wire
