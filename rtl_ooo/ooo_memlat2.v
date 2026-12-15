// rtl_ooo/ooo_memlat2.v - a memory that takes its time, with two times
// (roadmap X9; docs/OOO.md, "A second level the cores share").
//
// ooo_memlat.v for a build in which the second-level cache is not in the
// core but on the bus the cores share (rtl_ooo/ooo_l2s.v, OOO_L2S). Like
// it this is a model and not a part of the core: the bus answers in the
// cycle after a request, and says with the answer whether the shared
// cache gave it (in_fast) or memory did. The core is handed the first
// FAST_LAT cycles after it arrived and the second LAT cycles after, so
// that what the core sees is a cache that answers FAST_LAT + 1 cycles
// after a request and a memory that answers LAT + 1 cycles after it.
//
// The answers leave in the order they arrived, because the core knows
// whose an answer is by counting: an answer of the cache's that arrives
// behind one of memory's waits behind it, and leaves in the cycle after
// it at the earliest. (ooo_l2_side.v keeps the same order for the cache
// that is in the core.)
//
// A line of LAT registers, as in ooo_memlat.v; each answer moves one
// place a cycle and leaves from the last. Memory's answer enters at the
// first place. The cache's enters FAST_LAT places from the end, or, if
// an answer is still before that place, at the place the youngest of
// them is leaving: the places before the youngest are empty, since one
// answer arrives in a cycle and every one moves.
//
// LAT = 0: wires, whatever in_fast says. FAST_LAT >= LAT: every answer
// LAT cycles late. FAST_LAT = 0 with a LAT that is not is taken as 1 (the
// line has no way round it).
`default_nettype none

module ooo_memlat2 #(
    parameter LAT      = 0,             // cycles added to an answer of memory's
    parameter FAST_LAT = 0              // ... and to one of the shared cache's
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,        // the answer as the bus gives it
    input  wire        in_fast,         // ... from the shared second level
    input  wire        in_err,
    input  wire [31:0] in_rdata,
    output wire        out_valid,       // ... and as the core is given it
    output wire        out_err,
    output wire [31:0] out_rdata
);
    generate
        if (LAT == 0) begin : none
            assign out_valid = in_valid;
            assign out_err   = in_err;
            assign out_rdata = in_rdata;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused = &{1'b0, clk, rst, in_fast, 1'b0};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : slow
            localparam LAST = LAT - 1;
            // The place an answer of the cache's enters at if nothing is
            // in its way.
            localparam integer P = (LAT <= FAST_LAT) ? 0 : (FAST_LAT == 0) ? LAST : LAT - FAST_LAT;
            reg [LAST:0] v;             // v[i]: an answer i + 1 places along
            reg [LAST:0] e;
            reg [31:0]   d [0:LAST];
            integer      i;

            // The youngest answer in the line: the lowest place taken (LAT
            // if none is).
            integer      k;
            reg [31:0]   low;
            always @* begin
                low = LAT;
                for (k = LAST; k >= 0; k = k - 1)
                    if (v[k])
                        low = k;
            end
            wire [31:0]  fast_at = (low < P) ? low : P;
            wire [31:0]  at      = in_fast ? fast_at : 32'd0;

            always @(posedge clk) begin
                for (i = LAST; i > 0; i = i - 1) begin
                    v[i] <= !rst && v[i-1];
                    e[i] <= e[i-1];
                    d[i] <= d[i-1];
                end
                v[0] <= 1'b0;
                // (After the moves, so that it is what the place holds:
                // the place is empty before, and what moves into it is
                // nothing.)
                if (!rst && in_valid)
                    for (i = 0; i <= LAST; i = i + 1)
                        if (at == i) begin
                            v[i] <= 1'b1;
                            e[i] <= in_err;
                            d[i] <= in_rdata;
                        end
            end
            assign out_valid = v[LAST];
            assign out_err   = e[LAST];
            assign out_rdata = d[LAST];
        end
    endgenerate
endmodule

`default_nettype wire
