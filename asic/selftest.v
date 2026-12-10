// selftest.v - a small block for the self-test of the layout flow
// (make chip-layout-selftest, scripts/chip_selftest.py): a 16-bit LFSR fed by
// an input byte and a running sum, so it has flip-flops, a clock tree, adders
// and pins on every side. Not part of the chip.
`default_nettype none
module selftest (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  d,
    output reg  [15:0] q,
    output wire        p
);
    reg [15:0] c;
    always @(posedge clk) begin
        if (rst) begin
            q <= 16'h1;
            c <= 16'h0;
        end else begin
            q <= {q[14:0], q[15] ^ q[13] ^ q[12] ^ q[10]} ^ {8'h0, d};
            c <= c + q;
        end
    end
    assign p = ^c;
endmodule
`default_nettype wire
