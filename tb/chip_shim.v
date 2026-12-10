// chip_shim.v - puts the chip's netlist (build/chip/chip_synth.v, make
// chip) where tb/tb_board.v expects the board's fallback without block RAM
// (FALLBACK = 2, module tn9k_lut), whose SoC the chip is. Same pins.
`default_nettype none
module tn9k_lut (
    input  wire       clk,
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    chip_top chip (
        .clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
        .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n)
    );
endmodule
`default_nettype wire
