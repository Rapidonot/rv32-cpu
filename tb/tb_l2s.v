// tb/tb_l2s.v - the second level that several cores share, by itself
// (rtl_ooo/ooo_l2s.v; `make ooo-l2s`).
//
// A small copy of the cache (eight lines, three instruction ports)
// between sides that ask at random and a memory of 512 words that
// answers in the next cycle, as the buses of the SoC do, with wait
// states on the data bus. The data side reads and writes memory and
// devices; the instruction ports read. Addresses come from a handful of
// words most of the time (32 words of four lines that share two lines of
// the cache), so that writes meet reads of the same word, lines are taken
// by other addresses again and again, and several answers arrive for one
// line in one cycle. In cycles in which the data bus carries nothing to
// memory a word of memory is sometimes changed behind the cache's back
// and the cache told which (x_en, x_word), as the SoC's neural engine
// does it.
//
// Checked for every answer:
//  - the cycle: the one after the request was accepted, from the cache
//    or from memory;
//  - the word: what this memory held when the request was accepted (a
//    read answered from the cache that differs was kept when it should
//    not have been, or missed a write). An instruction port's read that
//    went to memory in the very cycle its word was written is not held
//    to that: memory's answer to it is not the word (soc/soc_ram.v);
//  - the error bit;
//  - that an answer marked as the cache's was one the cache may give (a
//    read of plain memory) and was not also passed on to memory, and one
//    not marked was passed on;
// and that the run had thousands of answers of each kind on each side.
// A device's word is different every time it is read, and a word of
// memory that answers with an error has another value each time: one
// kept by the cache is seen at the next read. Half way through, the
// cache alone is reset and all of memory changed in the same cycle:
// nothing it held may be answered afterwards.
`timescale 1ns/1ps
`default_nettype none

module l2s_case #(
    parameter [31:0] SEED   = 32'd1,
    parameter        CYCLES = 30000
) (
    input  wire        clk,
    input  wire        rst,
    output reg         done,
    output reg         fail,
    output reg  [31:0] n_dfast,         // answers on the data side from the cache
    output reg  [31:0] n_dslow,         // ... reads of plain memory that memory answered
    output reg  [31:0] n_ifast,         // the same, the instruction ports together
    output reg  [31:0] n_islow,
    output reg  [31:0] n_x,             // words changed behind the cache's back
    output reg  [31:0] n_xhit           // ... in a cycle a read of that word was answered from the cache
);
    localparam NP = 3;
    localparam NW = 512;                // words of memory; the last 32 answer with an error
    localparam [8:0] NOK = 9'd480;
    reg  [31:0] mem [0:NW-1];
    integer     k;
    initial
        for (k = 0; k < NW; k = k + 1)
            mem[k] = 32'h3c000000 + k;

    function [31:0] xs32;
        input [31:0] x;
        reg   [31:0] y;
        begin
            y = x ^ (x << 13);
            y = y ^ (y >> 17);
            y = y ^ (y << 5);
            xs32 = y;
        end
    endfunction
    // (The cache's last two lines: the last to be cleared after a reset.)
    // A word of the four lines that share two lines of the cache: nearly
    // always of the two that are there most of the time, one time in 32
    // of the two that take their places.
    function [8:0] pool;
        input [9:0] r;
        begin
            if (r[5:0] == 6'd0)
                pool = 9'd112 + {6'd0, r[9:7]};
            else if (r[5:0] == 6'd1)
                pool = 9'd184 + {6'd0, r[9:7]};
            else if (r[6])
                pool = 9'd48  + {6'd0, r[9:7]};
            else
                pool = 9'd56  + {6'd0, r[9:7]};
        end
    endfunction
    // An address: one time in 32 any word of memory, one time in 32 one
    // of eight words that answer with an error, one time in eight a
    // device's, else one of the pool.
    function [31:0] pick;
        input [31:0] r;
        reg   [8:0]  w;
        begin
            w    = (r[4:0] == 5'd0) ? r[13:5] : (r[4:0] == 5'd5) ? NOK + {6'd0, r[7:5]} : pool(r[14:5]);
            pick = ((r[4:0] >= 5'd1 && r[4:0] <= 5'd4) ? 32'h1000_0000 : 32'h8000_0000) + {21'd0, w, 2'b00};
        end
    endfunction

    reg  [31:0] cyc;
    reg  [31:0] rd, rx, rm;
    reg  [31:0] ri [0:NP-1];

    // ---- the data bus as the cores' bus offers it
    reg         d_req;
    reg  [31:0] d_addr, d_wdata;
    reg  [3:0]  d_wstrb;
    wire        d_ready, d_rsp_valid, d_rsp_fast, d_rsp_err;
    wire [31:0] d_rsp_rdata;
    // ---- and as memory sees it
    wire        m_req_valid;
    reg         m_ready;
    wire [31:0] m_req_addr, m_req_wdata;
    wire [3:0]  m_req_wstrb;
    reg         m_rsp_valid, m_rsp_err;
    reg  [31:0] m_rsp_rdata;
    // ---- the instruction ports
    reg  [NP-1:0]    i_req;
    reg  [32*NP-1:0] i_addr;
    wire [NP-1:0]    i_rsp_valid, i_rsp_fast, i_rsp_err;
    wire [32*NP-1:0] i_rsp_rdata;
    wire [NP-1:0]    mi_req_valid;
    wire [32*NP-1:0] mi_req_addr;
    reg  [NP-1:0]    mi_rsp_valid, mi_rsp_err;
    reg  [32*NP-1:0] mi_rsp_rdata;
    // ---- the write behind the cache's back
    reg         x_want;
    reg  [8:0]  x_w;
    reg  [31:0] x_data;
    wire        x_en   = x_want && !m_req_valid;
    // Half way the cache is reset by itself, and every word of memory
    // changed in that cycle (as a reset with another program loaded):
    // what the cache held before must be gone at once. No request is on
    // its way then (`quiet`: none is offered in the three cycles before).
    localparam [31:0] HALF = CYCLES / 2;
    wire        dut_rst = rst || cyc == HALF;
    wire        quiet   = cyc >= HALF - 32'd3 && cyc < HALF;
    wire [29:0] x_word = 30'h2000_0000 + {21'd0, x_w};

    ooo_l2s #(.N(NP), .L2_BITS(3)) dut (
        .clk (clk), .rst (dut_rst),
        .c_req_valid (d_req), .c_req_ready (d_ready), .c_req_addr (d_addr),
        .c_req_wdata (d_wdata), .c_req_wstrb (d_wstrb),
        .c_rsp_valid (d_rsp_valid), .c_rsp_fast (d_rsp_fast), .c_rsp_err (d_rsp_err), .c_rsp_rdata (d_rsp_rdata),
        .m_req_valid (m_req_valid), .m_req_ready (m_ready), .m_req_addr (m_req_addr),
        .m_req_wdata (m_req_wdata), .m_req_wstrb (m_req_wstrb),
        .m_rsp_valid (m_rsp_valid), .m_rsp_err (m_rsp_err), .m_rsp_rdata (m_rsp_rdata),
        .ci_req_valid (i_req), .ci_req_addr (i_addr),
        .ci_rsp_valid (i_rsp_valid), .ci_rsp_fast (i_rsp_fast), .ci_rsp_err (i_rsp_err), .ci_rsp_rdata (i_rsp_rdata),
        .mi_req_valid (mi_req_valid), .mi_req_addr (mi_req_addr),
        .mi_rsp_valid (mi_rsp_valid), .mi_rsp_err (mi_rsp_err), .mi_rsp_rdata (mi_rsp_rdata),
        .x_en (x_en), .x_word (x_word)
    );

    // ---- memory, on the far side of the cache
    wire        d_fire  = d_req && d_ready;                 // accepted, by the cache or by memory
    wire        m_fire  = m_req_valid && m_ready;           // ... by memory
    wire        d_dev   = !d_addr[31];
    wire [8:0]  d_w     = d_addr[10:2];
    wire        d_bad   = !d_dev && d_w >= NOK;
    wire [31:0] d_bits  = {{8{d_wstrb[3]}}, {8{d_wstrb[2]}}, {8{d_wstrb[1]}}, {8{d_wstrb[0]}}};
    wire        m_wr    = m_fire && m_req_wstrb != 4'd0 && m_req_addr[31] && m_req_addr[10:2] < NOK;
    // What a device, or a word that answers with an error, reads as now.
    wire [31:0] other   = cyc * 32'h9e3779b1;

    // ---- what the answers of the next cycle must be
    reg         e_v, e_read, e_err, e_may, e_mem;
    reg  [31:0] e_data;
    reg  [NP-1:0]    ei_v, ei_err, ei_may, ei_mem, ei_race;
    reg  [32*NP-1:0] ei_data;

    integer p;
    reg [31:0] ia;
    reg [8:0]  iw;
    reg        irace, xhit;
    always @(posedge clk) begin
        cyc <= cyc + 32'd1;
        rd  <= xs32(rd);
        rx  <= xs32(rx);
        rm  <= xs32(rm);
        for (p = 0; p < NP; p = p + 1)
            ri[p] <= xs32(ri[p]);
        if (rst) begin
            cyc     <= 32'd1;
            rd      <= SEED * 32'd2654435761 + 32'd1;
            rx      <= SEED * 32'd40503 + 32'd77;
            rm      <= SEED + 32'h5eed0000;
            for (p = 0; p < NP; p = p + 1)
                ri[p] <= SEED * 32'd97 + 32'd1000 * p + 32'd3;
            d_req   <= 1'b0;
            d_addr  <= 32'd0;
            d_wdata <= 32'd0;
            d_wstrb <= 4'd0;
            m_ready <= 1'b1;
            m_rsp_valid  <= 1'b0;
            mi_rsp_valid <= {NP{1'b0}};
            i_req   <= {NP{1'b0}};
            i_addr  <= {(32*NP){1'b0}};
            x_want  <= 1'b0;
            x_w     <= 9'd0;
            x_data  <= 32'd0;
            e_v     <= 1'b0;
            ei_v    <= {NP{1'b0}};
            done    <= 1'b0;
            fail    <= 1'b0;
            n_dfast <= 32'd0;
            n_dslow <= 32'd0;
            n_ifast <= 32'd0;
            n_islow <= 32'd0;
            n_x     <= 32'd0;
            n_xhit  <= 32'd0;
        end else begin
            // ---- the check, data side
            if (d_rsp_valid !== e_v) begin
                if (!fail) $display("L2S FAIL seed %0d cycle %0d: data answer valid=%b where %b is due", SEED, cyc, d_rsp_valid, e_v);
                fail <= 1'b1;
            end else if (e_v) begin
                if (d_rsp_err !== e_err) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: data answer err=%b, must be %b", SEED, cyc, d_rsp_err, e_err);
                    fail <= 1'b1;
                end
                if (e_read && !e_err && d_rsp_rdata !== e_data) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: data read answered %h (from the cache: %b), memory held %h",
                                        SEED, cyc, d_rsp_rdata, d_rsp_fast, e_data);
                    fail <= 1'b1;
                end
                if (d_rsp_fast && !e_may) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: the cache answered a request it may not answer", SEED, cyc);
                    fail <= 1'b1;
                end
                if (d_rsp_fast === e_mem) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: data request from the cache: %b, passed on to memory: %b",
                                        SEED, cyc, d_rsp_fast, e_mem);
                    fail <= 1'b1;
                end
                if (d_rsp_fast)
                    n_dfast <= n_dfast + 32'd1;
                else if (e_may)
                    n_dslow <= n_dslow + 32'd1;
            end else if (d_rsp_fast !== 1'b0) begin
                if (!fail) $display("L2S FAIL seed %0d cycle %0d: an answer marked as the cache's that is no answer", SEED, cyc);
                fail <= 1'b1;
            end
            // ---- the check, instruction ports
            for (p = 0; p < NP; p = p + 1) begin
                if (i_rsp_valid[p] !== ei_v[p]) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d answer valid=%b where %b is due", SEED, cyc, p, i_rsp_valid[p], ei_v[p]);
                    fail <= 1'b1;
                end else if (ei_v[p]) begin
                    if (i_rsp_err[p] !== ei_err[p]) begin
                        if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d answer err=%b, must be %b", SEED, cyc, p, i_rsp_err[p], ei_err[p]);
                        fail <= 1'b1;
                    end
                    if (!ei_err[p] && !(ei_race[p] && !i_rsp_fast[p]) && i_rsp_rdata[32*p +: 32] !== ei_data[32*p +: 32]) begin
                        if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d read answered %h (from the cache: %b), memory held %h",
                                            SEED, cyc, p, i_rsp_rdata[32*p +: 32], i_rsp_fast[p], ei_data[32*p +: 32]);
                        fail <= 1'b1;
                    end
                    if (i_rsp_fast[p] && !ei_may[p]) begin
                        if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d: the cache answered a request it may not answer", SEED, cyc, p);
                        fail <= 1'b1;
                    end
                    if (i_rsp_fast[p] === ei_mem[p]) begin
                        if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d request from the cache: %b, passed on to memory: %b",
                                            SEED, cyc, p, i_rsp_fast[p], ei_mem[p]);
                        fail <= 1'b1;
                    end
                end else if (i_rsp_fast[p] !== 1'b0) begin
                    if (!fail) $display("L2S FAIL seed %0d cycle %0d: port %0d: an answer marked as the cache's that is no answer", SEED, cyc, p);
                    fail <= 1'b1;
                end
            end
            n_ifast <= n_ifast + {30'd0, i_rsp_fast[0] & ei_v[0]} + {30'd0, i_rsp_fast[1] & ei_v[1]} + {30'd0, i_rsp_fast[2] & ei_v[2]};
            n_islow <= n_islow + {30'd0, !i_rsp_fast[0] & ei_v[0] & ei_may[0]} + {30'd0, !i_rsp_fast[1] & ei_v[1] & ei_may[1]} +
                                 {30'd0, !i_rsp_fast[2] & ei_v[2] & ei_may[2]};

            // ---- memory: the data bus
            m_rsp_valid <= m_fire;
            m_rsp_err   <= d_bad;
            m_rsp_rdata <= (d_dev || d_bad) ? other : mem[d_w];
            if (m_wr)
                mem[d_w] <= (mem[d_w] & ~d_bits) | (d_wdata & d_bits);
            if (x_en)
                mem[x_w] <= x_data;
            // (Not a delayed assignment: Verilator has none to an array in
            // a loop. Nothing else reads or writes memory in this cycle.)
            if (cyc == HALF)
                for (k = 0; k < NW; k = k + 1)
                    mem[k] = mem[k] + 32'h01010101;
            // ---- what the data side's answer must be
            e_v    <= d_fire;
            e_read <= d_wstrb == 4'd0;
            e_err  <= d_bad;
            e_may  <= !d_dev && !d_bad && d_wstrb == 4'd0;
            e_mem  <= m_fire;
            e_data <= d_dev ? other : mem[d_w];
            // ---- memory: the instruction ports, and what they must be given
            xhit = 1'b0;
            for (p = 0; p < NP; p = p + 1) begin
                ia    = i_addr[32*p +: 32];
                iw    = ia[10:2];
                irace = ia[31] && ((m_wr && d_w == iw) || (x_en && x_w == iw));
                mi_rsp_valid[p]          <= mi_req_valid[p];
                mi_rsp_err[p]            <= ia[31] && iw >= NOK;
                mi_rsp_rdata[32*p +: 32] <= (!ia[31] || iw >= NOK) ? other + p : irace ? ~mem[iw] : mem[iw];
                ei_v[p]              <= i_req[p];
                ei_err[p]            <= ia[31] && iw >= NOK;
                ei_may[p]            <= ia[31] && iw < NOK;
                ei_mem[p]            <= mi_req_valid[p];
                ei_race[p]           <= irace;
                ei_data[32*p +: 32]  <= ia[31] ? mem[iw] : other + p;
                if (i_req[p] && !mi_req_valid[p] && x_en && ia[31] && x_w == iw)
                    xhit = 1'b1;
            end
            if (x_en && d_fire && !m_fire && !d_dev && d_w == x_w)
                xhit = 1'b1;
            if (x_en)
                n_x <= n_x + 32'd1;
            if (xhit)
                n_xhit <= n_xhit + 32'd1;

            // ---- the next requests
            m_ready <= rm[1:0] != 2'd0;
            if (!d_req || d_fire) begin
                d_req   <= rd[20] | rd[21];
                d_addr  <= pick(rd);
                d_wstrb <= rd[22] ? rd[26:23] : 4'd0;
                d_wdata <= xs32(rd ^ 32'h1234abcd);
            end
            for (p = 0; p < NP; p = p + 1) begin
                i_req[p]            <= ri[p][20] | ri[p][21];
                i_addr[32*p +: 32]  <= pick(ri[p]);
            end
            x_want <= rx[3:0] == 4'd0;
            x_w    <= pool(rx[13:4]);
            x_data <= xs32(rx ^ 32'h0badf00d);
            if (quiet) begin
                d_req  <= 1'b0;
                i_req  <= {NP{1'b0}};
                x_want <= 1'b0;
            end
            if (cyc >= CYCLES)
                done <= 1'b1;
        end
    end
endmodule

module tb_l2s;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk <= ~clk;
    wire [2:0]  done, fail;
    wire [31:0] df0, ds0, if0, is0, x0, xh0;
    wire [31:0] df1, ds1, if1, is1, x1, xh1;
    wire [31:0] df2, ds2, if2, is2, x2, xh2;
    l2s_case #(.SEED(32'd1)) c0 (.clk(clk), .rst(rst), .done(done[0]), .fail(fail[0]),
                                 .n_dfast(df0), .n_dslow(ds0), .n_ifast(if0), .n_islow(is0), .n_x(x0), .n_xhit(xh0));
    l2s_case #(.SEED(32'd2)) c1 (.clk(clk), .rst(rst), .done(done[1]), .fail(fail[1]),
                                 .n_dfast(df1), .n_dslow(ds1), .n_ifast(if1), .n_islow(is1), .n_x(x1), .n_xhit(xh1));
    l2s_case #(.SEED(32'd3)) c2 (.clk(clk), .rst(rst), .done(done[2]), .fail(fail[2]),
                                 .n_dfast(df2), .n_dslow(ds2), .n_ifast(if2), .n_islow(is2), .n_x(x2), .n_xhit(xh2));
    wire [31:0] df = df0 + df1 + df2, ds = ds0 + ds1 + ds2, nif = if0 + if1 + if2, nis = is0 + is1 + is2;
    wire [31:0] nx = x0 + x1 + x2, nxh = xh0 + xh1 + xh2;
    integer cycles = 0;
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles == 3)
            rst <= 1'b0;
        if (cycles > 3 && (&done || cycles > 200000)) begin
            if (&done && fail == 3'd0 && df > 3000 && ds > 3000 && nif > 3000 && nis > 3000 && nx > 1000 && nxh > 20)
                $display("L2S PASS: three runs of 30000 cycles; reads of plain memory answered by the cache and by memory: %0d and %0d on the data bus, %0d and %0d on three instruction ports; %0d words changed behind the cache, %0d of them as the cache answered a read of the word",
                         df, ds, nif, nis, nx, nxh);
            else
                $display("L2S FAIL: done=%b fail=%b; answers %0d %0d %0d %0d, behind the cache %0d (%0d) after %0d cycles",
                         done, fail, df, ds, nif, nis, nx, nxh, cycles);
            $finish;
        end
    end
endmodule

`default_nettype wire
