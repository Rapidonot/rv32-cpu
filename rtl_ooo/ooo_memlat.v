// rtl_ooo/ooo_memlat.v - a memory that takes its time (roadmap X4;
// docs/OOO.md, "A memory with a latency").
//
// This is a model, not a part of the core: it stands between one of the
// core's buses and whatever answers it, and hands each answer to the core
// LAT cycles after it arrived. The memories of the testbench and of the
// SoC answer in the cycle after a request; seen through this, they answer
// LAT + 1 cycles after it. It is here, inside the core's module, and not
// in the testbench or the SoC, because the SoC's files are what the board
// designs are built from and must not change for this core.
//
// Answers follow each other as closely as the bus gives them, each
// exactly LAT cycles late, in order: a line of LAT registers. So the
// memory this stands for takes a new request while earlier ones are
// still on their way (as a cache level or a memory controller with a
// pipeline does): its latency is LAT + 1 cycles, and it carries one word
// a cycle. Whoever uses that must know which answer is whose; the
// instruction side of the core does not use it (one request at a time),
// the data side does for the writes of its store buffer. LAT = 0: wires.
`default_nettype none

module ooo_memlat #(
    parameter LAT = 0                   // cycles added to every answer (0 to 65535)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,        // the answer as the bus gives it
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
            wire unused = &{1'b0, clk, rst, 1'b0};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : slow
            localparam LAST = LAT - 1;
            reg [LAST:0] v;             // v[i]: an answer that arrived i + 1 cycles ago
            reg [LAST:0] e;
            reg [31:0]   d [0:LAST];
            integer      i;
            always @(posedge clk) begin
                for (i = LAST; i > 0; i = i - 1) begin
                    v[i] <= !rst && v[i-1];
                    e[i] <= e[i-1];
                    d[i] <= d[i-1];
                end
                v[0] <= !rst && in_valid;
                e[0] <= in_err;
                d[0] <= in_rdata;
            end
            assign out_valid = v[LAST];
            assign out_err   = e[LAST];
            assign out_rdata = d[LAST];
        end
    endgenerate
endmodule

`default_nettype wire
