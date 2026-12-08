// rtl_ooo/ooo_fold.v - a branch history folded onto a few bits, for the
// out-of-order core's predictor (rtl_ooo/ooo_bpred.v; docs/OOO.md, "Branch
// prediction").
//
// The first L bits of the history are cut into pieces of W bits (the last
// filled up with zeros), and the pieces are exclusive-ored: bit k of the
// history lands on bit k mod W of the result.
//
// It is written as a chain of whole pieces. A loop over the single bits
// says the same thing, and was what stood in ooo_bpred.v at first; Icarus
// Verilog spent a fifth of its time on the whole core in that loop.
`default_nettype none

module ooo_fold #(
    parameter         GH = 64,          // history bits
    parameter integer L  = 8,           // of which the first L are folded (1 to GH)
    parameter         W  = 4
) (
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [GH-1:0] h,             // (bits L and above are not looked at)
    /* verilator lint_on UNUSEDSIGNAL */
    output wire [W-1:0]  y
);
    localparam N = (L + W - 1) / W;     // pieces
    wire [N*W-1:0] x;
    genvar c;
    generate
        if (N * W > L) begin : pad
            assign x = {{(N*W-L){1'b0}}, h[L-1:0]};
        end else begin : whole
            assign x = h[L-1:0];
        end
        for (c = 0; c < N; c = c + 1) begin : piece
            wire [W-1:0] a;             // pieces 0 to c
            if (c == 0) begin : first
                assign a = x[W-1:0];
            end else begin : more
                assign a = piece[c-1].a ^ x[c*W +: W];
            end
        end
    endgenerate
    assign y = piece[N-1].a;
endmodule

`default_nettype wire
