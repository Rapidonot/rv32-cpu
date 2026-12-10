// chip2_top.v - the pipeline SoC with the GPU as a chip, for the layout of
// roadmap X6 (docs/CHIP.md, "The second chip").
//
// The chip of X3 (asic/chip_top.v) with the GPU beside the core, connected
// as the simulation SoC connects it (soc/rv32_soc.v compiled with SOC_GPU:
// it reads RAM through the data port in the cycles the processor leaves
// free and draws into the video device's framebuffer). Memories are built
// from flip-flops and logic, as on the first chip, so they are small:
//
//   RAM            1 KiB (256 words), soc/soc_ram_lut.v
//   framebuffer    32 x 16 pixels of 4 bits, in soc/soc_video.v, shown 4
//                  times enlarged in the 720 x 480 picture (27 MHz)
//   depth buffer   32 x 16 of 16 bits, inside gpu/rtl/gpu.v
//
// The video output pins carry the palette's four bits per colour (the
// SoC's eight-bit outputs repeat them), with the syncs and data enable.
// Reset as on the first chip: held from any cycle the button reads
// pressed until it has read released for 2**16 cycles.
//
// SOC_GPU must be defined for every file (asic/synth2.ys, make chip2).
// Nothing in rtl/, gpu/ or soc/ is changed for this.
`default_nettype none

module chip2_top #(
    parameter [15:0] UART_DIV = 16'd233     // 27 MHz / 234 = 115385 baud
) (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n,
    output wire [3:0] vid_r,
    output wire [3:0] vid_g,
    output wire [3:0] vid_b,
    output wire       vid_hsync,
    output wire       vid_vsync,
    output wire       vid_de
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

    /* verilator lint_off UNUSEDSIGNAL */
    // The low four bits of each colour repeat the high four (a 12-bit palette).
    wire [7:0] r8, g8, b8;
    /* verilator lint_on UNUSEDSIGNAL */
    assign vid_r = r8[7:4];
    assign vid_g = g8[7:4];
    assign vid_b = b8[7:4];

    rv32_soc #(
        .RAM_WORDS   (256),
        .RAM_AW      (8),
        .RAM_KIND    (2),
        .BOOT_LOGIC  (1),
        .BOOT_LO     ("build/boot-chip2/boot_lo.hex"),
        .BOOT_HI     ("build/boot-chip2/boot_hi.hex"),
        .UART_DIV    (UART_DIV),
        .PMP_ENTRIES (0),
        .MUL_FAST    (0),
        .MUL_BITS    (4),
        .RVC         (1),
        .BPRED       (1),
        .BOOT_ROM    (1),
        .VIDEO       (1),
        .FB_W        (32),
        .FB_H        (16),
        .FB_AW       (9),
        .FB_SCALE    (4)
    ) soc (
        .clk       (clk),
        .rst       (rst),
        .uart_tx   (uart_tx),
        .uart_rx   (uart_rx),
        .gpio_out  (gpio_out),
        .gpio_in   ({btn_rst_n, btn_user_n}),
        .vid_r     (r8),
        .vid_g     (g8),
        .vid_b     (b8),
        .vid_hsync (vid_hsync),
        .vid_vsync (vid_vsync),
        .vid_de    (vid_de),
        /* verilator lint_off PINCONNECTEMPTY */
        // No disk on this chip.
        .disk_en   (), .disk_addr (), .disk_wstrb (), .disk_wdata (),
        /* verilator lint_on PINCONNECTEMPTY */
        .disk_rdata (32'd0), .disk_bytes (32'd0)
    );
endmodule

`default_nettype wire
