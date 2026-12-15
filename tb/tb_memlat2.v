// tb/tb_memlat2.v - the model of two latencies is what it says
// (rtl_ooo/ooo_memlat2.v; `make ooo-l2s`).
//
// As tb/tb_memlat.v, and for the same reason: an answer that reaches the
// core a cycle sooner or later than stated changes no result of any
// program, only the figures quoted for a second level the cores share.
//
// For each of several pairs of latencies, 600 answers are given to a copy
// of the model, some marked as the shared cache's and some not, with
// errors and without, one behind the other and further apart, with other
// values on the same wires in between. The model's output is compared in
// every cycle with what a queue kept here says it must be: the oldest
// answer not yet handed on, in the cycle that is the later of
//   - the cycle it arrived in + its latency (FAST_LAT if marked, else LAT;
//     LAT if FAST_LAT is not below it; 1 for a FAST_LAT of 0), and
//   - the cycle after the answer before it was handed on,
// and nothing in any other cycle.
`timescale 1ns/1ps
`default_nettype none

module memlat2_case #(
    parameter LAT = 1,
    parameter FAST_LAT = 1,
    parameter N = 600
) (
    input  wire clk,
    input  wire rst,
    output reg  done,
    output reg  fail,
    output reg  [31:0] waited          // marked answers handed on later than their own latency
);
    reg         in_valid, in_fast, in_err;
    reg  [31:0] in_rdata;
    wire        out_valid, out_err;
    wire [31:0] out_rdata;
    ooo_memlat2 #(.LAT(LAT), .FAST_LAT(FAST_LAT)) dut (
        .clk (clk), .rst (rst),
        .in_valid  (in_valid),  .in_fast (in_fast), .in_err  (in_err),  .in_rdata  (in_rdata),
        .out_valid (out_valid), .out_err (out_err), .out_rdata (out_rdata)
    );

    localparam [31:0] FE = (FAST_LAT >= LAT) ? LAT : (FAST_LAT == 0) ? 1 : FAST_LAT;

    reg  [31:0] lfsr;
    reg  [31:0] cyc;
    integer     sent, got, gap;
    // The answers on their way, oldest at q_h.
    reg  [31:0] q_due  [0:63];
    reg         q_err  [0:63];
    reg  [31:0] q_data [0:63];
    reg  [5:0]  q_h, q_t;
    reg  [31:0] last_due;

    wire        want      = q_h != q_t && q_due[q_h] == cyc;
    wire [31:0] own       = cyc + (in_fast ? FE : LAT);
    wire [31:0] due       = (own > last_due) ? own : last_due + 32'd1;

    always @(posedge clk) begin
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        cyc  <= cyc + 32'd1;
        if (rst) begin
            lfsr     <= 32'hc0ffee11 + LAT + 64 * FAST_LAT;
            cyc      <= 32'd1;
            in_valid <= 1'b0;
            in_fast  <= 1'b0;
            in_err   <= 1'b0;
            in_rdata <= 32'd0;
            sent     <= 0;
            got      <= 0;
            gap      <= 0;
            q_h      <= 6'd0;
            q_t      <= 6'd0;
            last_due <= 32'd0;
            done     <= 1'b0;
            fail     <= 1'b0;
            waited   <= 32'd0;
        end else begin
            // ---- the check
            if (out_valid !== want) begin
                if (!fail) $display("MEMLAT2 FAIL LAT=%0d FAST_LAT=%0d: out_valid=%b where %b is due (%0d answers handed on so far)",
                                    LAT, FAST_LAT, out_valid, want, got);
                fail <= 1'b1;
            end else if (out_valid && (out_err !== q_err[q_h] || out_rdata !== q_data[q_h])) begin
                if (!fail) $display("MEMLAT2 FAIL LAT=%0d FAST_LAT=%0d: answer %0d came out as err=%b data=%h, went in as err=%b data=%h",
                                    LAT, FAST_LAT, got, out_err, out_rdata, q_err[q_h], q_data[q_h]);
                fail <= 1'b1;
            end
            if (want) begin
                got <= got + 1;
                q_h <= q_h + 6'd1;
            end
            if (in_valid) begin
                q_due[q_t]  <= due;
                q_err[q_t]  <= in_err;
                q_data[q_t] <= in_rdata;
                q_t         <= q_t + 6'd1;
                last_due    <= due;
                if (in_fast && due != own)
                    waited <= waited + 32'd1;
            end
            // ---- the bus: an answer, or anything else on the same wires
            in_valid <= 1'b0;
            in_fast  <= lfsr[13];
            in_err   <= lfsr[9];
            in_rdata <= ~lfsr;
            if (sent < N) begin
                if (gap == 0) begin
                    in_valid <= 1'b1;
                    in_fast  <= lfsr[11] | lfsr[17];
                    in_err   <= lfsr[7];
                    in_rdata <= lfsr;
                    sent     <= sent + 1;
                    gap      <= lfsr[3] ? 0 : {29'd0, lfsr[6:4]};
                end else begin
                    gap <= gap - 1;
                end
            end
            if (sent == N && got == N)
                done <= 1'b1;
        end
    end
endmodule

module tb_memlat2;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk <= ~clk;
    wire [5:0]  done, fail;
    wire [31:0] w0, w1, w2, w3, w4, w5;
    memlat2_case #(.LAT(1),  .FAST_LAT(1)) c0 (.clk(clk), .rst(rst), .done(done[0]), .fail(fail[0]), .waited(w0));
    memlat2_case #(.LAT(3),  .FAST_LAT(1)) c1 (.clk(clk), .rst(rst), .done(done[1]), .fail(fail[1]), .waited(w1));
    memlat2_case #(.LAT(4),  .FAST_LAT(0)) c2 (.clk(clk), .rst(rst), .done(done[2]), .fail(fail[2]), .waited(w2));
    memlat2_case #(.LAT(9),  .FAST_LAT(3)) c3 (.clk(clk), .rst(rst), .done(done[3]), .fail(fail[3]), .waited(w3));
    memlat2_case #(.LAT(29), .FAST_LAT(3)) c4 (.clk(clk), .rst(rst), .done(done[4]), .fail(fail[4]), .waited(w4));
    memlat2_case #(.LAT(3),  .FAST_LAT(5)) c5 (.clk(clk), .rst(rst), .done(done[5]), .fail(fail[5]), .waited(w5));
    integer cycles = 0;
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles == 3)
            rst <= 1'b0;
        if (cycles > 3 && (&done || cycles > 100000)) begin
            // (The cases with two latencies must have had answers of the
            // cache's that waited behind one of memory's: the order.)
            if (&done && fail == 6'd0 && w1 != 0 && w3 != 0 && w4 != 0 && w0 == 0 && w5 == 0)
                $display("MEMLAT2 PASS: 600 answers at each of six pairs of latencies, each handed on in its cycle and in order (the cache's that waited behind memory's: %0d, %0d, %0d, %0d of them)",
                         w1, w2, w3, w4);
            else
                $display("MEMLAT2 FAIL: done=%b fail=%b waited=%0d,%0d,%0d,%0d,%0d,%0d after %0d cycles",
                         done, fail, w0, w1, w2, w3, w4, w5, cycles);
            $finish;
        end
    end
endmodule

`default_nettype wire
