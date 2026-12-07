// tb_vboard.v - simulation top for the board design with HDMI
// (fpga/tangnano9k/tn9k_video_top.v), as RTL or as the netlist after
// synthesis: tb_board.v (the computer on the serial cable) plus a monitor
// on the HDMI connector.
//
// `fast` is the only clock from outside: 135 MHz, five times the pixel
// clock, which the board's PLL would make (tb/gowin_video_sim.v says how the
// PLL model gets it). The board's 27 MHz oscillator is that divided by
// five, as on the real board the PLL's output is five times the oscillator.
//
// The monitor (tb/tmds_monitor.v) decodes the four wire pairs back into a
// picture, and tb/video_capture.v records frames from it exactly as it does
// from the SoC's video signals in tb/tb_soc.v: with +frames=<prefix>, one
// frame after each form feed the program sends. So the same checks
// (scripts/video.py) apply to what comes out of the connector.
//
// Plusargs: those of tb_board.v, and +frames=<prefix>. Cycle counts in the
// RESULT line are oscillator cycles.
`default_nettype none

module tb_vboard (
    input wire fast
);
    // The oscillator: high for two of every five fast cycles.
    reg [2:0] div;
    reg       osc;
    initial begin
        div = 3'd0;
        osc = 1'b0;
    end
    always @(posedge fast) begin
        div <= (div == 3'd4) ? 3'd0 : div + 3'd1;
        osc <= div < 3'd2;
    end

    wire       tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    wire       picture, capture_busy;
    reg        picture_q, started;

    tb_board #(.VIDEO(1)) pc (
        .clk        (osc),
        .tmds_clk_p (tmds_clk_p),
        .tmds_clk_n (tmds_clk_n),
        .tmds_d_p   (tmds_d_p),
        .tmds_d_n   (tmds_d_n),
        .picture    (picture),
        .hold_finish (capture_busy || picture != picture_q)
    );

    wire       pclk, de, hsync, vsync;
    wire [7:0] r, g, b;
    /* verilator lint_off PINCONNECTEMPTY */
    tmds_monitor monitor (
        .fast   (fast),
        .clk_p  (tmds_clk_p),
        .clk_n  (tmds_clk_n),
        .d_p    (tmds_d_p),
        .d_n    (tmds_d_n),
        .pclk   (pclk),
        .locked (),
        .de     (de),
        .hsync  (hsync),
        .vsync  (vsync),
        .r      (r),
        .g      (g),
        .b      (b)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // `picture` changes level in the oscillator's clock domain; turn each
    // change into one cycle of the recovered pixel clock.
    initial begin
        picture_q = 1'b0;
        started   = 1'b0;
    end
    always @(posedge pclk) begin
        picture_q <= picture;
        started   <= 1'b1;
    end

    video_capture capture (
        .clk   (pclk),
        .rst   (!started),
        .arm   (picture != picture_q),
        .de    (de),
        .hsync (hsync),
        .vsync (vsync),
        .r     (r),
        .g     (g),
        .b     (b),
        .busy  (capture_busy)
    );
endmodule

`default_nettype wire
