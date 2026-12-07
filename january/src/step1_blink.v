// step1_blink.v - ladder step 1: one LED blinks. Nothing else is in the
// design: no UART, no memory, no processor, no PLL.
//
// LED 0 changes every 2**24 clock cycles: with the 27 MHz oscillator it is
// on for 0.62 s and off for 0.62 s. The other five LEDs stay dark. (A LED
// is lit by driving its pin low.)
//
// What it proves: the bitstream loads, the tools' idea of the device and
// package is right, the clock pin has a clock of roughly 27 MHz, the LED
// pins are where the constraints say and light on a 0.
`default_nettype none

module step1_blink #(
    parameter BITS = 25             // LED 0 shows the top bit of the counter
) (
    input  wire       clk,
    output wire [5:0] led_n
);
    reg [BITS-1:0] count;
    initial count = {BITS{1'b0}};
    always @(posedge clk)
        count <= count + 1'b1;

    assign led_n = {5'b11111, !count[BITS-1]};
endmodule

`default_nettype wire
