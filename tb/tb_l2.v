// tb/tb_l2.v - the second-level cache by itself (rtl_ooo/ooo_l2.v;
// `make ooo-l2-unit`, in `make ooo`).
//
// A small copy of the cache (eight lines) between two sides that ask at
// random and a memory of 512 words that answers after a stated latency,
// with wait states of its own on top. The data side reads and writes;
// the instruction side reads. Addresses come from a handful of words
// most of the time (32 words of four lines that share two lines of
// the cache), so that writes meet reads of the same word that are
// still on their way, lines are taken by other addresses all the time,
// and both sides' answers arrive for one line in one cycle.
//
// Checked for every answer either side is given:
//  - order: answers come in the order of the requests;
//  - the word: what this memory held when the request was accepted (a
//    read answered from the cache that differs was kept when it should
//    not have been, or missed a write);
//  - the error bit, and for requests that went to memory the very word
//    memory answered with;
//  - the cycle: a request answered from the cache is answered
//    L2_LAT + 1 cycles after it was accepted, one that went to memory in
//    the cycle memory's answer arrives, and either one cycle after the
//    answer before it if that is later. Not sooner and not later: the
//    figures quoted with a second level rest on this.
// Another core (rtl_mp/mp_bus.v) writes too: in cycles in which the data
// side has no request on the bus a word of memory is changed behind the
// cache's back and the cache is told which (x_en, x_word), as the shared
// bus tells a core. The answers are held to the same rule.
// And that nothing is answered from the cache that was not allowed to
// be (a request the core marks as not to be looked up), and that the
// run had thousands of answers of each kind.
`timescale 1ns/1ps
`default_nettype none

module l2_case #(
    parameter L2_LAT  = 3,
    parameter MEM_LAT = 9,
    parameter SEED    = 1,
    parameter N       = 20000
) (
    input  wire clk,
    input  wire rst,
    output reg  done,
    output reg  fail
);
    localparam NW = 512;                // words of memory; the last 32 answer with an error
    reg  [31:0] mem [0:NW-1];
    integer     k;
    initial
        for (k = 0; k < NW; k = k + 1)
            mem[k] = 32'h3c000000 + k;

    // ---- the requests
    reg         i_req, i_look, d_req, d_look, i_plain, d_plain;
    reg  [29:0] i_word, d_word;
    reg  [3:0]  d_wstrb;
    reg  [31:0] d_wdata;
    wire        i_hit, d_hit;
    // The bus takes a request whenever it is offered one (the sides only
    // offer one when their bus has answered the one before).
    wire        i_fire = i_req;
    wire        d_fire = d_req;
    wire        i_bus  = i_req && !i_hit;
    wire        d_bus  = d_req && !d_hit;
    // Another core's write: accepted by the shared bus when this core's
    // data side is not on it.
    reg         x_req;
    reg  [29:0] x_word;
    reg  [31:0] x_data;
    wire        x_en   = x_req && !d_bus && x_word < NW - 32;
    integer     foreign;

    // ---- memory: an answer one to four cycles after the request, then
    // MEM_LAT cycles later still (the model the core uses)
    reg         ib_busy, db_busy;
    reg  [1:0]  ib_cnt, db_cnt;
    reg         ib_err, db_err;
    reg  [31:0] ib_data, db_data;
    wire        ib_rsp = ib_busy && ib_cnt == 2'd0;
    wire        db_rsp = db_busy && db_cnt == 2'd0;
    wire        im_valid, im_err, dm_valid, dm_err;
    wire [31:0] im_rdata, dm_rdata;
    ooo_memlat #(.LAT(MEM_LAT)) ilat (
        .clk (clk), .rst (rst),
        .in_valid (ib_rsp), .in_err (ib_err), .in_rdata (ib_data),
        .out_valid (im_valid), .out_err (im_err), .out_rdata (im_rdata)
    );
    ooo_memlat #(.LAT(MEM_LAT)) dlat (
        .clk (clk), .rst (rst),
        .in_valid (db_rsp), .in_err (db_err), .in_rdata (db_data),
        .out_valid (dm_valid), .out_err (dm_err), .out_rdata (dm_rdata)
    );

    wire        i_rsp_valid, i_rsp_err, d_rsp_valid, d_rsp_err;
    wire [31:0] i_rsp_rdata, d_rsp_rdata;
    ooo_l2 #(.L2_BITS(3), .L2_LAT(L2_LAT)) dut (
        .clk (clk), .rst (rst),
        .i_look (i_req && i_look), .i_word (i_word), .i_hit (i_hit), .i_fire (i_fire), .i_fill (i_plain),
        .i_m_valid (im_valid), .i_m_err (im_err), .i_m_rdata (im_rdata),
        .i_rsp_valid (i_rsp_valid), .i_rsp_err (i_rsp_err), .i_rsp_rdata (i_rsp_rdata),
        .d_look (d_req && d_look), .d_word (d_word), .d_hit (d_hit), .d_fire (d_fire), .d_fill (d_plain),
        .d_wstrb (d_wstrb), .d_wdata (d_wdata),
        .d_m_valid (dm_valid), .d_m_err (dm_err), .d_m_rdata (dm_rdata),
        .d_rsp_valid (d_rsp_valid), .d_rsp_err (d_rsp_err), .d_rsp_rdata (d_rsp_rdata),
        .x_en (x_en), .x_word (x_word)
    );

    // ---- what each answer must be, in the order of the requests
    reg         xi_hit  [0:63];
    reg         xi_err  [0:63];
    reg  [31:0] xi_data [0:63];
    integer     xi_at   [0:63];         // the cycle it was accepted
    integer     xi_due  [0:63];         // the cycle its word is there (memory's: when it comes)
    reg  [5:0]  xi_h, xi_t, xi_m;       // answered next; accepted next; memory answers next
    reg         xd_hit  [0:63];
    reg         xd_wr   [0:63];
    reg         xd_err  [0:63];
    reg  [31:0] xd_data [0:63];
    integer     xd_at   [0:63];
    integer     xd_due  [0:63];
    reg  [5:0]  xd_h, xd_t, xd_m;
    integer     i_out, d_out;           // requests under way
    integer     i_last, d_last;         // the cycle of the last answer
    integer     now, sent_i, sent_d, got_i, got_d, hits_i, hits_d, miss_i, miss_d, raced;
    integer     due;
    reg  [31:0] lfsr;
    reg  [5:0]  p;
    reg  [29:0] w;

    // A word to ask for: mostly one of 32 in four lines that share two
    // lines of the cache, sometimes any, sometimes where no memory is.
    function [29:0] pick;
        input [31:0] x;
        begin
            if (x[3:0] == 4'd0)
                pick = {21'd0, 4'b1111, x[8:4]};                // no memory there
            else if (x[3:0] < 4'd4)
                pick = {21'd0, x[12:4]} % (NW - 32);
            else
                pick = {23'd0, x[4], 1'b0, x[6], 1'b0, x[8:7], x[9]};
        end
    endfunction

    task bad;
        input [8*48-1:0] what;
        begin
            if (!fail)
                $display("L2 FAIL L2_LAT=%0d MEM_LAT=%0d: %0s (cycle %0d; %0d + %0d answers so far)",
                         L2_LAT, MEM_LAT, what, now, got_i, got_d);
            fail <= 1'b1;
        end
    endtask

    always @(posedge clk) begin
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        now  <= now + 1;
        if (rst) begin
            lfsr <= 32'h1badf00d + SEED;
            i_req <= 1'b0; d_req <= 1'b0; i_look <= 1'b0; d_look <= 1'b0;
            i_plain <= 1'b0; d_plain <= 1'b0;
            i_word <= 30'd0; d_word <= 30'd0; d_wstrb <= 4'd0; d_wdata <= 32'd0;
            ib_busy <= 1'b0; db_busy <= 1'b0; ib_cnt <= 2'd0; db_cnt <= 2'd0;
            xi_h <= 6'd0; xi_t <= 6'd0; xi_m <= 6'd0;
            xd_h <= 6'd0; xd_t <= 6'd0; xd_m <= 6'd0;
            i_out <= 0; d_out <= 0; i_last <= 0; d_last <= 0;
            now <= 0; sent_i <= 0; sent_d <= 0; got_i <= 0; got_d <= 0;
            hits_i <= 0; hits_d <= 0; miss_i <= 0; miss_d <= 0; raced <= 0;
            done <= 1'b0; fail <= 1'b0;
            x_req <= 1'b0; x_word <= 30'd0; x_data <= 32'd0; foreign <= 0;
        end else begin
            // ---- memory
            if (x_en) begin
                mem[x_word[8:0]] <= x_data;
                foreign <= foreign + 1;
            end
            x_req  <= lfsr[9] && lfsr[10] && lfsr[11] && !done;
            x_word <= pick({lfsr[23:0], lfsr[31:24]});
            x_data <= ~{lfsr[11:0], lfsr[31:12]};
            if (ib_rsp) ib_busy <= 1'b0;
            else if (ib_busy) ib_cnt <= ib_cnt - 2'd1;
            if (db_rsp) db_busy <= 1'b0;
            else if (db_busy) db_cnt <= db_cnt - 2'd1;
            if (i_bus) begin
                ib_busy <= 1'b1;
                ib_cnt  <= lfsr[20] ? 2'd0 : lfsr[22:21];
                ib_err  <= i_word >= NW - 32;
                ib_data <= i_word >= NW - 32 ? 32'hdead0000 : mem[i_word[8:0]];
            end
            if (d_bus) begin
                db_busy <= 1'b1;
                db_cnt  <= lfsr[23] ? 2'd0 : lfsr[25:24];
                db_err  <= d_word >= NW - 32;
                db_data <= d_word >= NW - 32 ? 32'hdead0001 : d_wstrb != 4'd0 ? 32'h0000beef : mem[d_word[8:0]];
                if (d_wstrb != 4'd0 && d_word < NW - 32) begin
                    if (d_wstrb[0]) mem[d_word[8:0]][7:0]   <= d_wdata[7:0];
                    if (d_wstrb[1]) mem[d_word[8:0]][15:8]  <= d_wdata[15:8];
                    if (d_wstrb[2]) mem[d_word[8:0]][23:16] <= d_wdata[23:16];
                    if (d_wstrb[3]) mem[d_word[8:0]][31:24] <= d_wdata[31:24];
                end
            end

            // ---- what was accepted in this cycle
            if (i_hit && !(i_req && i_look))
                bad("answered from the cache unasked (i)");
            if (d_hit && !(d_req && d_look && d_wstrb == 4'd0))
                bad("answered from the cache unasked (d)");
            if (i_fire) begin
                xi_hit[xi_t]  <= i_hit;
                xi_err[xi_t]  <= i_word >= NW - 32;
                xi_data[xi_t] <= i_word >= NW - 32 ? 32'hdead0000 : mem[i_word[8:0]];
                xi_at[xi_t]   <= now;
                xi_due[xi_t]  <= i_hit ? now + L2_LAT + 1 : -1;
                xi_t          <= xi_t + 6'd1;
                if (i_hit) hits_i <= hits_i + 1; else miss_i <= miss_i + 1;
                if (d_fire && d_wstrb != 4'd0 && d_word == i_word)
                    raced <= raced + 1;
            end
            if (d_fire) begin
                xd_hit[xd_t]  <= d_hit;
                xd_wr[xd_t]   <= d_wstrb != 4'd0;
                xd_err[xd_t]  <= d_word >= NW - 32;
                xd_data[xd_t] <= d_word >= NW - 32 ? 32'hdead0001 : d_wstrb != 4'd0 ? 32'h0000beef : mem[d_word[8:0]];
                xd_at[xd_t]   <= now;
                xd_due[xd_t]  <= d_hit ? now + L2_LAT + 1 : -1;
                xd_t          <= xd_t + 6'd1;
                if (d_wstrb == 4'd0) begin
                    if (d_hit) hits_d <= hits_d + 1; else miss_d <= miss_d + 1;
                end
            end
            // Memory's answers, as the cache is given them: whose they are.
            if (im_valid) begin
                p = xi_m;
                while (xi_hit[p]) p = p + 6'd1;
                xi_due[p] <= now;
                xi_m      <= p + 6'd1;
            end
            if (dm_valid) begin
                p = xd_m;
                while (xd_hit[p]) p = p + 6'd1;
                xd_due[p] <= now;
                xd_m      <= p + 6'd1;
            end

            // ---- the answers
            if (i_rsp_valid) begin
                if (i_out == 0) begin
                    bad("an answer nobody asked for (i)");
                end else begin
                    // (Memory's answer of this very cycle is not in xi_due yet.)
                    due = (xi_due[xi_h] == -1) ? now : xi_due[xi_h];
                    if (due < i_last + 1) due = i_last + 1;
                    if (xi_due[xi_h] == -1 && !im_valid)
                        bad("answered before memory did (i)");
                    else if (now != due)
                        bad("answer in the wrong cycle (i)");
                    if (i_rsp_err !== xi_err[xi_h] || i_rsp_rdata !== xi_data[xi_h])
                        bad("wrong word or error bit (i)");
                end
                xi_h   <= xi_h + 6'd1;
                i_last <= now;
                got_i  <= got_i + 1;
            end else if (i_out != 0) begin
                due = (xi_due[xi_h] == -1) ? (im_valid ? now : now + 1) : xi_due[xi_h];
                if (due < i_last + 1) due = i_last + 1;
                if (now >= due)
                    bad("an answer that is due does not come (i)");
            end
            if (d_rsp_valid) begin
                if (d_out == 0) begin
                    bad("an answer nobody asked for (d)");
                end else begin
                    due = (xd_due[xd_h] == -1) ? now : xd_due[xd_h];
                    if (due < d_last + 1) due = d_last + 1;
                    if (xd_due[xd_h] == -1 && !dm_valid)
                        bad("answered before memory did (d)");
                    else if (now != due)
                        bad("answer in the wrong cycle (d)");
                    if (d_rsp_err !== xd_err[xd_h] || d_rsp_rdata !== xd_data[xd_h])
                        bad("wrong word or error bit (d)");
                end
                xd_h   <= xd_h + 6'd1;
                d_last <= now;
                got_d  <= got_d + 1;
            end else if (d_out != 0) begin
                due = (xd_due[xd_h] == -1) ? (dm_valid ? now : now + 1) : xd_due[xd_h];
                if (due < d_last + 1) due = d_last + 1;
                if (now >= due)
                    bad("an answer that is due does not come (d)");
            end
            i_out <= i_out + (i_fire ? 1 : 0) - (i_rsp_valid ? 1 : 0);
            d_out <= d_out + (d_fire ? 1 : 0) - (d_rsp_valid ? 1 : 0);

            // ---- the next requests: only when that side's bus is free
            // and fewer than fifteen of its requests are under way
            i_req <= 1'b0;
            if (sent_i < N && lfsr[0] && (!ib_busy || ib_rsp) && !i_bus && i_out + (i_fire ? 1 : 0) < 15) begin
                w        = pick({lfsr[15:0], lfsr[31:16]});
                i_req    <= 1'b1;
                i_word   <= w;
                i_look   <= lfsr[1] || lfsr[2];
                i_plain  <= !(lfsr[3] && lfsr[4] && lfsr[5]);
                sent_i   <= sent_i + 1;
            end
            d_req <= 1'b0;
            if (sent_d < N && (lfsr[6] || lfsr[7]) && (!db_busy || db_rsp) && !d_bus && d_out + (d_fire ? 1 : 0) < 15) begin
                w        = pick(lfsr);
                d_req    <= 1'b1;
                d_word   <= w;
                d_look   <= lfsr[13] || lfsr[14];
                d_plain  <= !(lfsr[15] && lfsr[16] && lfsr[17]);
                d_wstrb  <= (lfsr[18] && lfsr[19]) ? (lfsr[26] ? 4'b1111 : lfsr[30:27] | 4'b0001) : 4'd0;
                d_wdata  <= {lfsr[7:0], lfsr[31:8]};
                sent_d   <= sent_d + 1;
            end

            if (sent_i == N && sent_d == N && got_i == N && got_d == N && !done) begin
                done <= 1'b1;
                if (hits_i < N / 40 || hits_d < N / 40 || miss_i < N / 40 || miss_d < N / 40 || raced < 5 || foreign < N / 40)
                    bad("the run did not have enough of each kind");
                $display("L2 case L2_LAT=%0d MEM_LAT=%0d: %0d + %0d answers; from the cache %0d + %0d reads, from memory %0d + %0d; %0d fetches accepted in the cycle of a write to their word",
                         L2_LAT, MEM_LAT, got_i, got_d, hits_i, hits_d, miss_i, miss_d, raced);
            end
        end
    end
endmodule

module tb_l2;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk <= ~clk;
    wire [5:0] done, fail;
    l2_case #(.L2_LAT(3), .MEM_LAT(9),  .SEED(1)) c0 (.clk(clk), .rst(rst), .done(done[0]), .fail(fail[0]));
    l2_case #(.L2_LAT(3), .MEM_LAT(29), .SEED(2)) c1 (.clk(clk), .rst(rst), .done(done[1]), .fail(fail[1]));
    l2_case #(.L2_LAT(0), .MEM_LAT(0),  .SEED(3)) c2 (.clk(clk), .rst(rst), .done(done[2]), .fail(fail[2]));
    l2_case #(.L2_LAT(1), .MEM_LAT(3),  .SEED(4)) c3 (.clk(clk), .rst(rst), .done(done[3]), .fail(fail[3]));
    l2_case #(.L2_LAT(5), .MEM_LAT(2),  .SEED(5)) c4 (.clk(clk), .rst(rst), .done(done[4]), .fail(fail[4]));
    l2_case #(.L2_LAT(2), .MEM_LAT(1),  .SEED(6)) c5 (.clk(clk), .rst(rst), .done(done[5]), .fail(fail[5]));
    integer cycles = 0;
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles == 3)
            rst <= 1'b0;
        if (cycles > 3 && (&done || cycles > 2000000)) begin
            if (&done && fail == 6'd0)
                $display("L2 PASS: 20000 requests a side at each of six pairs of latencies, every answer the right word in the right cycle");
            else
                $display("L2 FAIL: done=%b fail=%b after %0d cycles", done, fail, cycles);
            $finish;
        end
    end
endmodule

`default_nettype wire
