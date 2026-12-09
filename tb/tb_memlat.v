// tb/tb_memlat.v - the memory model's latency is what it says
// (rtl_ooo/ooo_memlat.v; `make ooo-memlat-unit`, in `make ooo`).
//
// Nothing else can check this: an answer that reaches the core a cycle
// sooner or later than the stated latency changes no result of any
// program, only the figures that are then quoted with that latency.
//
// For each of several latencies, 300 answers are given to a copy of the
// model, with errors and without, one behind the other and further
// apart, with other values on the same wires in between. The model's
// output is compared in every cycle with what it must be: what went in
// exactly LAT cycles before, answer or no answer.
`timescale 1ns/1ps
`default_nettype none

module memlat_case #(
    parameter LAT = 0,
    parameter N = 300
) (
    input  wire clk,
    input  wire rst,
    output reg  done,
    output reg  fail
);
    reg         in_valid, in_err;
    reg  [31:0] in_rdata;
    wire        out_valid, out_err;
    wire [31:0] out_rdata;
    ooo_memlat #(.LAT(LAT)) dut (
        .clk (clk), .rst (rst),
        .in_valid  (in_valid),  .in_err  (in_err),  .in_rdata  (in_rdata),
        .out_valid (out_valid), .out_err (out_err), .out_rdata (out_rdata)
    );

    reg  [31:0] lfsr;
    integer     sent, got, gap, i;
    // What went in, 1 to 64 cycles ago.
    reg         h_valid [1:64];
    reg         h_err   [1:64];
    reg  [31:0] h_data  [1:64];
    // What the model must show in this cycle.
    wire        want       = (LAT == 0) ? in_valid : h_valid[LAT == 0 ? 1 : LAT];
    wire        want_err   = (LAT == 0) ? in_err   : h_err[LAT == 0 ? 1 : LAT];
    wire [31:0] want_data  = (LAT == 0) ? in_rdata : h_data[LAT == 0 ? 1 : LAT];

    always @(posedge clk) begin
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        for (i = 64; i > 1; i = i - 1) begin
            h_valid[i] <= !rst && h_valid[i-1];
            h_err[i]   <= h_err[i-1];
            h_data[i]  <= h_data[i-1];
        end
        h_valid[1] <= !rst && in_valid;
        h_err[1]   <= in_err;
        h_data[1]  <= in_rdata;
        if (rst) begin
            lfsr     <= 32'hc0ffee11 + LAT;
            in_valid <= 1'b0;
            in_err   <= 1'b0;
            in_rdata <= 32'd0;
            sent     <= 0;
            got      <= 0;
            gap      <= 0;
            done     <= 1'b0;
            fail     <= 1'b0;
        end else begin
            // ---- the check
            if (out_valid !== want) begin
                if (!fail) $display("MEMLAT FAIL LAT=%0d: out_valid=%b where %b is due (%0d answers handed on so far)",
                                    LAT, out_valid, want, got);
                fail <= 1'b1;
            end else if (out_valid && (out_err !== want_err || out_rdata !== want_data)) begin
                if (!fail) $display("MEMLAT FAIL LAT=%0d: answer %0d came out as err=%b data=%h, went in as err=%b data=%h",
                                    LAT, got, out_err, out_rdata, want_err, want_data);
                fail <= 1'b1;
            end
            if (want)
                got <= got + 1;
            // ---- the bus: an answer, or anything else on the same wires
            in_valid <= 1'b0;
            in_err   <= lfsr[9];
            in_rdata <= ~lfsr;
            if (sent < N) begin
                if (gap == 0) begin
                    in_valid <= 1'b1;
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

module tb_memlat;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk <= ~clk;
    wire [4:0] done, fail;
    memlat_case #(.LAT(0))  c0 (.clk(clk), .rst(rst), .done(done[0]), .fail(fail[0]));
    memlat_case #(.LAT(1))  c1 (.clk(clk), .rst(rst), .done(done[1]), .fail(fail[1]));
    memlat_case #(.LAT(2))  c2 (.clk(clk), .rst(rst), .done(done[2]), .fail(fail[2]));
    memlat_case #(.LAT(3))  c3 (.clk(clk), .rst(rst), .done(done[3]), .fail(fail[3]));
    memlat_case #(.LAT(29)) c4 (.clk(clk), .rst(rst), .done(done[4]), .fail(fail[4]));
    integer cycles = 0;
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles == 3)
            rst <= 1'b0;
        if (cycles > 3 && (&done || cycles > 100000)) begin
            if (&done && fail == 5'd0)
                $display("MEMLAT PASS: 300 answers at each of the latencies 0, 1, 2, 3 and 29, each handed on exactly that many cycles later");
            else
                $display("MEMLAT FAIL: done=%b fail=%b after %0d cycles", done, fail, cycles);
            $finish;
        end
    end
endmodule

`default_nettype wire
