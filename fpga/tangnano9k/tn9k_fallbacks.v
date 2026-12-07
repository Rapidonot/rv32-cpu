// tn9k_fallbacks.v - variants of tn9k_top.v for a board on which the design
// itself does not work (docs/FPGA.md, "Fallbacks"; january/START_HERE.md
// says when to try which). Same pins, same bootloader protocol.
//
//   tn9k_banks  RAM in block RAMs of 2048 x 8 instead of 8192 x 2
//               (soc/soc_ram_banks.v). Everything else as the design.
//   tn9k_lut    no block RAM at all: 512 bytes of RAM in LUT RAM
//               (soc/soc_ram_lut.v) and the boot ROM in LUTs. The
//               bootloader for it is built for 512 bytes (build/boot-lut/).
//               Runs programs of a few hundred bytes: sw/tiny.
//   tn9k_slow   the design on half the clock: 13.5 MHz from a flip-flop
//               that divides the oscillator. The UART divider is halved,
//               so the bit rate is the same.
`default_nettype none

module tn9k_banks #(
    parameter PMP_ENTRIES = 0,      // as in tn9k_top.v
    parameter MUL_FAST    = 0
) (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    tn9k_top #(.PMP_ENTRIES(PMP_ENTRIES), .MUL_FAST(MUL_FAST), .RAM_KIND(1)) top (
        .clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
        .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n)
    );
endmodule

module tn9k_lut #(
    parameter PMP_ENTRIES = 0,      // as in tn9k_top.v
    parameter MUL_FAST    = 0
) (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    tn9k_top #(
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST   (MUL_FAST),
        .RAM_WORDS  (128),
        .RAM_AW     (7),
        .RAM_KIND   (2),
        .BOOT_LOGIC (1),
        .BOOT_LO    ("build/boot-lut/boot_lo.hex"),
        .BOOT_HI    ("build/boot-lut/boot_hi.hex")
    ) top (
        .clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
        .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n)
    );
endmodule

module tn9k_slow #(
    parameter PMP_ENTRIES = 0,      // as in tn9k_top.v
    parameter MUL_FAST    = 0
) (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    // 13.5 MHz / 117 = 115385 baud, as the design's 27 MHz / 234.
    tn9k_top #(.PMP_ENTRIES(PMP_ENTRIES), .MUL_FAST(MUL_FAST), .CLK_HALF(1), .UART_DIV(16'd116)) top (
        .clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
        .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n)
    );
endmodule

`default_nettype wire
