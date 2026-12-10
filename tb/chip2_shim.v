// chip2_shim.v - puts the second chip (asic/chip2_top.v, make chip2: the
// CPU and the GPU), as RTL or as its netlist, where tb/tb_board.v expects
// the board's fallback without block RAM (FALLBACK = 2, module tn9k_lut).
// Same pins but the video outputs, which the board testbench does not
// watch: the test program reads the framebuffer back through the
// processor's bus and prints it (sw/chip2gpu).
`default_nettype none
module tn9k_lut (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    /* verilator lint_off PINCONNECTEMPTY */
    chip2_top chip (
        .clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
        .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n),
        .vid_r(), .vid_g(), .vid_b(), .vid_hsync(), .vid_vsync(), .vid_de()
    );
    /* verilator lint_on PINCONNECTEMPTY */
endmodule
`default_nettype wire
