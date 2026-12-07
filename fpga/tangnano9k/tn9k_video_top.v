// tn9k_video_top.v - the Tang Nano 9K design with a picture on the HDMI
// connector: tn9k_top.v plus the SoC's framebuffer (soc/soc_video.v), sent as
// DVI.
//
// The video mode is 720x480p at 59.94 Hz, whose pixel clock is the board's
// 27 MHz. DVI sends ten bits per pixel on each of three wire pairs, so a
// PLL makes 135 MHz (five times the pixel clock; the serialisers put out a
// bit on each clock edge) and a divider makes the pixel clock back from it,
// in step with the fast clock. The whole SoC runs on that pixel clock.
//
// This file is the one place with vendor primitives (none are allowed under
// rtl/): rPLL, CLKDIV, OSER10 and ELVDS_OBUF, used the way Apicula's DVI
// example for this board uses them (docs/FPGA.md, "Video", has the sources).
// tb/gowin_video_sim.v has this project's own simulation models of them.
//
// Pins and buttons as in tn9k_top.v; tmds_* are the HDMI connector.
`default_nettype none

module tn9k_video_top #(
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
    output wire [5:0] led_n,
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n
);
    // ---------------------------------------------------------------- clocks
    // 27 MHz * (FBDIV_SEL + 1) / (IDIV_SEL + 1) = 135 MHz; the oscillator
    // inside the PLL runs at 135 MHz * ODIV_SEL = 540 MHz. Values from
    // Apicula's gowin_pll for this device.
    wire clk_x5, pll_lock, clk_pix;

    /* verilator lint_off PINCONNECTEMPTY */
    rPLL #(
        .FCLKIN    ("27"),
        .IDIV_SEL  (0),
        .FBDIV_SEL (4),
        .ODIV_SEL  (4),
        .DEVICE    ("GW1N-9C")
    ) pll (
        .CLKIN    (clk),
        .CLKFB    (1'b0),
        .RESET    (1'b0),
        .RESET_P  (1'b0),
        .FBDSEL   (6'd0),
        .IDSEL    (6'd0),
        .ODSEL    (6'd0),
        .PSDA     (4'd0),
        .DUTYDA   (4'd0),
        .FDLY     (4'd0),
        .CLKOUT   (clk_x5),
        .LOCK     (pll_lock),
        .CLKOUTP  (),
        .CLKOUTD  (),
        .CLKOUTD3 ()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    CLKDIV #(.DIV_MODE("5")) pix_div (
        .HCLKIN (clk_x5),
        .RESETN (pll_lock),
        .CALIB  (1'b0),
        .CLKOUT (clk_pix)
    );

    // ----------------------------------------------------------------- reset
    // As in tn9k_top.v, on the pixel clock: held from configuration, while
    // the PLL is not locked, and from any moment the reset button reads
    // pressed, until all is well for 2**16 cycles.
    reg        ok_s1, ok_s2;                    // synchroniser; 0 = hold reset
    reg [16:0] rst_cnt;
    wire       rst = !rst_cnt[16];

    initial begin
        ok_s1   = 1'b0;
        ok_s2   = 1'b0;
        rst_cnt = 17'd0;
    end

    always @(posedge clk_pix) begin
        ok_s1 <= btn_rst_n && pll_lock;
        ok_s2 <= ok_s1;
        if (!ok_s2)
            rst_cnt <= 17'd0;
        else if (rst)
            rst_cnt <= rst_cnt + 17'd1;
    end

    // ------------------------------------------------------------------- SoC
    wire [5:0] gpio_out;
    assign led_n = ~gpio_out;

    wire [7:0] vid_r, vid_g, vid_b;
    wire       vid_hsync, vid_vsync, vid_de;

    rv32_soc #(
        .RAM_WORDS   (8192),
        .RAM_AW      (13),
        .UART_DIV    (16'd233),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED),
        .BOOT_ROM    (1),
        .VIDEO       (1)
    ) soc (
        .clk       (clk_pix),
        .rst       (rst),
        .uart_tx   (uart_tx),
        .uart_rx   (uart_rx),
        .gpio_out  (gpio_out),
        .gpio_in   ({btn_rst_n, btn_user_n}),
        .vid_r     (vid_r),
        .vid_g     (vid_g),
        .vid_b     (vid_b),
        .vid_hsync (vid_hsync),
        .vid_vsync (vid_vsync),
        .vid_de    (vid_de),
        /* verilator lint_off PINCONNECTEMPTY */
        // No disk on the board.
        .disk_en   (), .disk_addr (), .disk_wstrb (), .disk_wdata (),
        /* verilator lint_on PINCONNECTEMPTY */
        .disk_rdata (32'd0), .disk_bytes (32'd0)
    );

    // ------------------------------------------------------------------- DVI
    // Channel 0 carries blue and, between pixels, the two sync signals;
    // channels 1 and 2 carry green and red. The clock pair carries the pixel
    // clock, made by a fourth serialiser so that it leaves the chip the same
    // way as the data: five ones, five zeros.
    wire [9:0] code_b, code_g, code_r;

    tmds_encoder enc_b (.clk(clk_pix), .rst(rst), .de(vid_de), .d(vid_b),
                        .c({vid_vsync, vid_hsync}), .q(code_b));
    tmds_encoder enc_g (.clk(clk_pix), .rst(rst), .de(vid_de), .d(vid_g),
                        .c(2'b00), .q(code_g));
    tmds_encoder enc_r (.clk(clk_pix), .rst(rst), .de(vid_de), .d(vid_r),
                        .c(2'b00), .q(code_r));

    // The serialisers are reset only while the PLL is not locked, so that
    // the reset button does not interrupt the signal to the monitor.
    reg  ser_s1, ser_rst;
    initial begin
        ser_s1  = 1'b1;
        ser_rst = 1'b1;
    end
    always @(posedge clk_pix) begin
        ser_s1  <= !pll_lock;
        ser_rst <= ser_s1;
    end

    wire [3:0] ser;                 // {clock, red, green, blue}

    OSER10 ser_b (.PCLK(clk_pix), .FCLK(clk_x5), .RESET(ser_rst), .Q(ser[0]),
                  .D0(code_b[0]), .D1(code_b[1]), .D2(code_b[2]), .D3(code_b[3]), .D4(code_b[4]),
                  .D5(code_b[5]), .D6(code_b[6]), .D7(code_b[7]), .D8(code_b[8]), .D9(code_b[9]));
    OSER10 ser_g (.PCLK(clk_pix), .FCLK(clk_x5), .RESET(ser_rst), .Q(ser[1]),
                  .D0(code_g[0]), .D1(code_g[1]), .D2(code_g[2]), .D3(code_g[3]), .D4(code_g[4]),
                  .D5(code_g[5]), .D6(code_g[6]), .D7(code_g[7]), .D8(code_g[8]), .D9(code_g[9]));
    OSER10 ser_r (.PCLK(clk_pix), .FCLK(clk_x5), .RESET(ser_rst), .Q(ser[2]),
                  .D0(code_r[0]), .D1(code_r[1]), .D2(code_r[2]), .D3(code_r[3]), .D4(code_r[4]),
                  .D5(code_r[5]), .D6(code_r[6]), .D7(code_r[7]), .D8(code_r[8]), .D9(code_r[9]));
    OSER10 ser_c (.PCLK(clk_pix), .FCLK(clk_x5), .RESET(ser_rst), .Q(ser[3]),
                  .D0(1'b1), .D1(1'b1), .D2(1'b1), .D3(1'b1), .D4(1'b1),
                  .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0), .D9(1'b0));

    ELVDS_OBUF out_b (.I(ser[0]), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    ELVDS_OBUF out_g (.I(ser[1]), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    ELVDS_OBUF out_r (.I(ser[2]), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
    ELVDS_OBUF out_c (.I(ser[3]), .O(tmds_clk_p),  .OB(tmds_clk_n));
endmodule

`default_nettype wire
