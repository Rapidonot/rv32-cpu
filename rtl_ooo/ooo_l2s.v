// rtl_ooo/ooo_l2s.v - a second-level cache that several out-of-order
// cores share (roadmap X9; docs/OOO.md, "A second level the cores
// share").
//
// The other arrangement to rtl_ooo/ooo_l2.v, which every core has to
// itself: one cache for all of them, between the bus they share
// (rtl_mp/mp_bus.v) and memory, and between each core's instruction port
// and memory. It is built to be measured against the other (the roadmap
// asks which pays), with OOO_L2S; no other build has it.
//
// 2^L2_BITS lines of eight words, direct-mapped, each word with its own
// valid bit, addressed by physical word: the store of ooo_l2.v. A read
// of plain memory (BASE, MASK: the core's SPEC_BASE and SPEC_MASK) whose
// word is here is answered from here and is not passed on to memory;
// every other request is passed on and memory's answer handed back. Both
// kinds are answered in the cycle after the request, as the buses'
// protocol has it, and `fast` says which kind an answer is: the model of
// the two latencies is in the core (ooo_memlat2.v), as the model of the
// one is (ooo_memlat.v), and for the same reason.
//
// What differs from the cache in the core:
//
//   - A read on the data side takes its turn on the shared bus whether
//     the word is here or not: the bus is in front of this cache. (The
//     cache in the core answers its core without the bus.)
//   - There is one copy, and it sees every core's writes with their
//     data, in the order the bus accepted them: a write changes the word
//     here, if it is here, and nothing is emptied because another core
//     wrote. What one core's read brought in the others' reads find.
//   - Every read of plain memory may be answered here, not only those a
//     core makes ahead of retirement: an answer from here is the word as
//     the bus's order has it.
//
// What must hold is that a word that is here equals memory's:
//
//   - a word comes in only from memory's answer to a read, and only if
//     that answer comes in the cycle after the request;
//   - a write the bus accepts changes the word here in that cycle;
//   - memory's answer to a read is not kept if a write to its word was
//     accepted in the cycle of the request (an instruction port's read
//     in that cycle is not the word, soc/soc_ram.v) or in the cycle of
//     the answer (the answer is older than the write);
//   - a write to memory that does not come over the bus (x_en, x_word:
//     the SoC's neural engine) empties the word, and stops an answer
//     for it being kept, in the same two cycles.
//
// A read that is answered from here in the very cycle of a write to its
// word gets the word as it was before the write (on the data side that
// can only be the engine's write; on an instruction port it is a fetch
// racing a store, which no program may depend on).
//
// Several things can change one line in a cycle: a write, the data
// side's answer, each instruction port's. A write first; then at most
// one answer for a line, the first in that order (not keeping one is
// always right; two with different tags would leave one's word under
// the other's tag).
//
// After a reset the valid bits are cleared a line a cycle (2^L2_BITS
// cycles); until that is done nothing is answered from here and nothing
// is kept.
`default_nettype none

module ooo_l2s #(
    parameter        N       = 2,               // cores
    parameter        L2_BITS = 13,              // 2^L2_BITS lines of 32 bytes
    parameter [31:0] BASE    = 32'h8000_0000,   // plain memory: (address & MASK) == BASE
    parameter [31:0] MASK    = 32'hf000_0000
) (
    input  wire            clk,
    input  wire            rst,
    // ---- the data bus the cores share (rtl_mp/mp_bus.v's m_* side)
    input  wire            c_req_valid,
    output wire            c_req_ready,
    input  wire [31:0]     c_req_addr,
    input  wire [31:0]     c_req_wdata,
    input  wire [3:0]      c_req_wstrb,
    output wire            c_rsp_valid,
    output wire            c_rsp_fast,      // ... and the answer is from here
    output wire            c_rsp_err,
    output wire [31:0]     c_rsp_rdata,
    // ---- the same bus towards memory and the devices
    output wire            m_req_valid,
    input  wire            m_req_ready,
    output wire [31:0]     m_req_addr,
    output wire [31:0]     m_req_wdata,
    output wire [3:0]      m_req_wstrb,
    input  wire            m_rsp_valid,
    input  wire            m_rsp_err,
    input  wire [31:0]     m_rsp_rdata,
    // ---- the cores' instruction ports, core i in bit i (always ready)
    input  wire [N-1:0]    ci_req_valid,
    input  wire [32*N-1:0] ci_req_addr,
    output wire [N-1:0]    ci_rsp_valid,
    output wire [N-1:0]    ci_rsp_fast,
    output wire [N-1:0]    ci_rsp_err,
    output wire [32*N-1:0] ci_rsp_rdata,
    // ---- the same ports towards memory
    output wire [N-1:0]    mi_req_valid,
    output wire [32*N-1:0] mi_req_addr,
    input  wire [N-1:0]    mi_rsp_valid,
    input  wire [N-1:0]    mi_rsp_err,
    input  wire [32*N-1:0] mi_rsp_rdata,
    // ---- a write to memory that is not a core's
    input  wire            x_en,
    input  wire [29:0]     x_word
);
    localparam NL = 1 << L2_BITS;
    localparam TW = 27 - L2_BITS;       // a tag: the rest of the word address
    localparam LB = L2_BITS;

    reg [31:0]   c_data [0:8*NL-1];
    reg [TW-1:0] c_tag  [0:NL-1];
    reg [7:0]    c_wv   [0:NL-1];       // which words of each line are there

    integer n;
    initial begin
        // (Tags and valid bits are only read once the lines have been
        // cleared after a reset; this is for simulators that would
        // otherwise compare unknown values meanwhile.)
        for (n = 0; n < NL; n = n + 1) begin
            c_tag[n] = {TW{1'b0}};
            c_wv[n]  = 8'd0;
        end
    end
    reg  [LB:0]   z;                    // the line to clear next; all cleared when its top bit is set
    wire          up = z[LB];

    // ---- the data side
    wire [29:0]   d_word  = c_req_addr[31:2];
    wire          d_plain = (c_req_addr & MASK) == BASE;
    wire          d_read  = c_req_wstrb == 4'b0000;
    wire [LB-1:0] d_line  = d_word[LB+2:3];
    wire          d_here  = up && c_wv[d_line][d_word[2:0]] && c_tag[d_line] == d_word[29:LB+3];
    wire [31:0]   d_data  = c_data[d_word[LB+2:0]];
    wire          d_hit   = c_req_valid && d_plain && d_read && d_here;
    wire          fire    = c_req_valid && c_req_ready;
    wire          wr_fire = fire && !d_read;

    assign m_req_valid = c_req_valid && !d_hit;
    assign c_req_ready = m_req_ready;
    assign m_req_addr  = c_req_addr;
    assign m_req_wdata = c_req_wdata;
    assign m_req_wstrb = c_req_wstrb;

    reg           dh_q;                 // the request accepted in the last cycle is answered from here
    reg  [31:0]   dh_data;
    reg           df_en;                // ... or went to memory, and its answer now may be kept
    reg  [29:0]   df_word;
    assign c_rsp_valid = dh_q || m_rsp_valid;
    assign c_rsp_fast  = dh_q;
    assign c_rsp_err   = dh_q ? 1'b0    : m_rsp_err;
    assign c_rsp_rdata = dh_q ? dh_data : m_rsp_rdata;

    // ---- the instruction ports
    reg  [N-1:0]    ih_q;
    reg  [32*N-1:0] ih_data;
    reg  [N-1:0]    if_en;
    reg  [30*N-1:0] if_word;
    wire [N-1:0]    i_hit, i_keep;
    wire [32*N-1:0] i_data;
    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : iport
            wire [31:0]   addr  = ci_req_addr[32*g +: 32];
            wire [29:0]   word  = addr[31:2];
            wire          plain = (addr & MASK) == BASE;
            wire [LB-1:0] line  = word[LB+2:3];
            wire          here  = up && c_wv[line][word[2:0]] && c_tag[line] == word[29:LB+3];
            assign i_data[32*g +: 32] = c_data[word[LB+2:0]];
            assign i_hit[g]  = ci_req_valid[g] && plain && here;
            assign i_keep[g] = ci_req_valid[g] && plain && !here &&
                               !(wr_fire && d_word == word) && !(x_en && x_word == word);
            assign mi_req_valid[g]           = ci_req_valid[g] && !i_hit[g];
            assign mi_req_addr[32*g +: 32]   = addr;
            assign ci_rsp_valid[g]           = ih_q[g] || mi_rsp_valid[g];
            assign ci_rsp_fast[g]            = ih_q[g];
            assign ci_rsp_err[g]             = ih_q[g] ? 1'b0 : mi_rsp_err[g];
            assign ci_rsp_rdata[32*g +: 32]  = ih_q[g] ? ih_data[32*g +: 32] : mi_rsp_rdata[32*g +: 32];
        end
    endgenerate

    // ---- what changes the cache
    wire [31:0]   w_bits  = {{8{c_req_wstrb[3]}}, {8{c_req_wstrb[2]}}, {8{c_req_wstrb[1]}}, {8{c_req_wstrb[0]}}};
    wire          w_do    = wr_fire && d_plain && d_here;
    wire [LB-1:0] df_line = df_word[LB+2:3];
    wire [TW-1:0] df_tag  = df_word[29:LB+3];
    wire          df_do   = up && df_en && m_rsp_valid && !m_rsp_err &&
                            !(wr_fire && d_word == df_word) && !(x_en && x_word == df_word);
    wire [LB-1:0] x_line  = x_word[LB+2:3];

    // An instruction port's answer is kept unless a write to its word
    // is accepted now, or an answer before it in the order above goes
    // to the same line in this cycle (two answers with different tags
    // would otherwise leave one's word under the other's tag).
    reg  [N-1:0]  if_ok, if_do;
    integer k, j;
    always @* begin
        for (k = 0; k < N; k = k + 1)
            if_ok[k] = up && if_en[k] && mi_rsp_valid[k] && !mi_rsp_err[k] &&
                       !(wr_fire && d_word == if_word[30*k +: 30]) &&
                       !(x_en && x_word == if_word[30*k +: 30]) &&
                       !(df_do && df_line == if_word[30*k + 3 +: LB]);
        for (k = 0; k < N; k = k + 1) begin
            if_do[k] = if_ok[k];
            for (j = 0; j < k; j = j + 1)
                if (if_ok[j] && if_word[30*j + 3 +: LB] == if_word[30*k + 3 +: LB])
                    if_do[k] = 1'b0;
        end
    end

    integer m;
    always @(posedge clk) begin
        dh_data <= d_data;
        df_word <= d_word;
        ih_data <= i_data;
        for (m = 0; m < N; m = m + 1)
            if_word[30*m +: 30] <= ci_req_addr[32*m + 2 +: 30];
        if (rst) begin
            z     <= {(LB+1){1'b0}};
            dh_q  <= 1'b0;
            df_en <= 1'b0;
            ih_q  <= {N{1'b0}};
            if_en <= {N{1'b0}};
        end else begin
            dh_q  <= fire && d_hit;
            df_en <= fire && !d_hit && d_plain && d_read && !(x_en && x_word == d_word);
            ih_q  <= i_hit;
            if_en <= i_keep;
            if (!up) begin
                c_wv[z[LB-1:0]] <= 8'd0;
                z <= z + {{LB{1'b0}}, 1'b1};
            end else begin
                if (w_do)
                    c_data[d_word[LB+2:0]] <= (d_data & ~w_bits) | (c_req_wdata & w_bits);
                if (df_do) begin
                    c_data[df_word[LB+2:0]] <= m_rsp_rdata;
                    c_tag[df_line] <= df_tag;
                    c_wv[df_line]  <= (c_tag[df_line] == df_tag ? c_wv[df_line] : 8'd0) | (8'd1 << df_word[2:0]);
                end
                for (m = 0; m < N; m = m + 1)
                    if (if_do[m]) begin
                        c_data[if_word[30*m +: LB+3]] <= mi_rsp_rdata[32*m +: 32];
                        c_tag[if_word[30*m + 3 +: LB]] <= if_word[30*m + LB + 3 +: TW];
                        c_wv[if_word[30*m + 3 +: LB]]  <=
                            (c_tag[if_word[30*m + 3 +: LB]] == if_word[30*m + LB + 3 +: TW]
                                 ? c_wv[if_word[30*m + 3 +: LB]] : 8'd0) | (8'd1 << if_word[30*m +: 3]);
                    end
                // (Last: whatever else changes the line in this cycle,
                // this word of it is memory's no more. No answer for the
                // word is kept in this cycle, above.)
                if (x_en && c_tag[x_line] == x_word[29:LB+3])
                    c_wv[x_line][x_word[2:0]] <= 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
