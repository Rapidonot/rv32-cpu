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
// The core has one request outstanding on a bus at a time (bus rule 3),
// and makes the next one no earlier than in the cycle it is given the
// answer, so one answer at a time is all that is ever held here. LAT = 0:
// wires.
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
            localparam [15:0] LAST = LAT - 1;
            reg        busy;
            reg [15:0] left;            // cycles still to wait
            reg        err;
            reg [31:0] rdata;
            always @(posedge clk) begin
                if (rst) begin
                    busy <= 1'b0;
                end else if (in_valid) begin
                    busy  <= 1'b1;
                    left  <= LAST;
                    err   <= in_err;
                    rdata <= in_rdata;
                end else if (busy) begin
                    if (left == 16'd0)
                        busy <= 1'b0;
                    else
                        left <= left - 16'd1;
                end
            end
            assign out_valid = busy && left == 16'd0;
            assign out_err   = err;
            assign out_rdata = rdata;
        end
    endgenerate
endmodule

`default_nettype wire
