// tn9k_top.v - top level for the Sipeed Tang Nano 9K (GW1NR-LV9QN88PC6/I5).
//
// The SoC with 32 KiB of RAM and the UART bootloader in the boot ROM, on the
// board's 27 MHz oscillator (no PLL), its USB serial bridge, six LEDs and
// two buttons. Pins are in tn9k.cst; docs/FPGA.md says where each fact about
// the board comes from.
//
//   btn_rst_n   one button: resets the SoC, which brings the bootloader back
//   btn_user_n  the other: bit 0 of the GPIO inputs (1 = released, as the
//               pin reads); bit 1 reads the reset button, so it is 1
//               whenever a program can look
//   led_n       GPIO outputs 5:0, inverted: Sipeed's LED example lights a
//               LED by driving its pin low
`default_nettype none

module tn9k_top #(
    // The core's configuration for the board; docs/FPGA.md has the figures
    // behind each choice.
    parameter PMP_ENTRIES = 0,
    parameter MUL_FAST    = 0,
    parameter MUL_BITS    = 4,
    parameter RVC         = 1,
    parameter BPRED       = 1
) (
    input  wire       clk,          // 27 MHz
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    // Reset: held from configuration, and from any moment the reset button
    // reads pressed, until the button has read released for 2**16 cycles
    // (2.4 ms, which also covers contact bounce). The flip-flops below rely
    // on their initial values, which the FPGA gives them at configuration.
    reg        btn_s1, btn_s2;                  // synchroniser; 0 = pressed
    reg [16:0] rst_cnt;
    wire       rst = !rst_cnt[16];

    // Initial values in an initial block, not on the declarations: version
    // 5.054 of Verilator warns (PROCASSINIT) about a declaration initialiser
    // on a register that an always block also assigns. Synthesis treats both
    // forms as the flip-flop's value at configuration.
    initial begin
        btn_s1  = 1'b0;
        btn_s2  = 1'b0;
        rst_cnt = 17'd0;
    end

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
        .RAM_WORDS   (8192),        // 32 KiB: 16 of the 26 block RAMs
        .RAM_AW      (13),
        .UART_DIV    (16'd233),     // 27 MHz / 234 = 115385 baud (115200 + 0.16%)
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED),
        .BOOT_ROM    (1)
    ) soc (
        .clk      (clk),
        .rst      (rst),
        .uart_tx  (uart_tx),
        .uart_rx  (uart_rx),
        .gpio_out (gpio_out),
        .gpio_in  ({btn_rst_n, btn_user_n}),
        /* verilator lint_off PINCONNECTEMPTY */
        // No video in this design (tn9k_video_top.v has it).
        .vid_r    (), .vid_g (), .vid_b (), .vid_hsync (), .vid_vsync (), .vid_de ()
        /* verilator lint_on PINCONNECTEMPTY */
    );
endmodule

`default_nettype wire
