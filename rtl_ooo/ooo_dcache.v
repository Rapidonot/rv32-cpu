// rtl_ooo/ooo_dcache.v - the out-of-order core's data cache (roadmap X4;
// docs/OOO.md, "The data cache").
//
// 2^DC_BITS lines of eight words, direct-mapped, each word with its own
// valid bit, addressed by physical word: the instruction cache's shape
// (ooo_fetch.v). It holds copies of words of plain memory, the region in
// which the core may read ahead of retirement (SPEC_BASE/SPEC_MASK), and
// nothing else.
//
// It is a copy and never the only place a value is: every store still
// goes to the bus when it retires, as before (write-through). So memory
// is always right, and whatever reads it without asking here (the page
// table walker, the fetch unit, a device that shows it) needs no care.
// What must hold is the other direction: a word that is here equals
// memory's, for every load that may look at it. Three things keep that:
//
//   - a word comes in from an answer to a read on the bus (fill), or
//     from a write of all four lanes (w_alloc);
//   - every write that the bus accepts changes the word here too, if it
//     is here (the lanes written; the instruction is still in the reorder
//     buffer until the answer, so loads behind it are held to it by the
//     buffer's own search, and loads before it have retired);
//   - a read's answer that arrives in the cycle in which a write to the
//     same word is accepted is older than that write and is not kept.
//
// And if a write is answered with an error, nobody knows what memory did
// with it: the cache is emptied (clear).
//
// A lookup is answered in the same cycle, like the search for an older
// store in the buffer whose place in the cycle it shares.
`default_nettype none

module ooo_dcache #(
    parameter DC_BITS = 9               // 2^DC_BITS lines of 32 bytes
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        clear,
    // lookup
    input  wire [29:0] l_word,
    output wire        l_hit,
    output wire [31:0] l_data,
    output wire [7:0]  l_wv,            // the words of its line that are here
    // a second lookup (the core's second load a cycle)
    input  wire [29:0] m_word,
    output wire        m_hit,
    output wire [31:0] m_data,
    // does the cache have any word of this line (a word address without
    // its last three bits)?
    input  wire [26:0] p_lword,
    output wire        p_here,
    // ... and of this one?
    input  wire [26:0] q_lword,
    output wire        q_here,
    // ... and of this one (the prefetcher's)?
    input  wire [26:0] r_lword,
    output wire        r_here,
    // ... and of this one (the prefetcher's, for the second load)?
    input  wire [26:0] s_lword,
    output wire        s_here,
    // ... and of this one (a prefetch that is waiting to start)?
    input  wire [26:0] t_lword,
    output wire        t_here,
    // ... and of this one (a store retiring behind the head)?
    input  wire [26:0] u_lword,
    output wire        u_here,
    // a word read from memory
    input  wire        f_en,
    input  wire [29:0] f_word,
    input  wire [31:0] f_data,
    // a write accepted by the bus; w_alloc: the word may be kept here
    input  wire        w_en,
    input  wire        w_alloc,
    input  wire [29:0] w_word,
    input  wire [3:0]  w_strb,
    input  wire [31:0] w_data,
    // a second write in the same cycle, younger than the first (the
    // core's second store a cycle, as it goes into the store buffer).
    // It never gives a line to another address: its word is kept only
    // if the line is this address's already.
    input  wire        w2_en,
    input  wire [29:0] w2_word,
    input  wire [3:0]  w2_strb,
    input  wire [31:0] w2_data,
    // Another core's write to this word was accepted by the shared bus
    // (several cores: rtl_mp/mp_bus.v): whatever is here of it is not
    // memory's word any more, and neither is what this cycle brings.
    input  wire        x_en,
    input  wire [29:0] x_word
);
    localparam NL = 1 << DC_BITS;
    localparam TW = 27 - DC_BITS;       // a tag: the rest of the word address

    reg [31:0]     dc_data [0:8*NL-1];
    reg [TW-1:0]   dc_tag  [0:NL-1];
    reg [8*NL-1:0] dc_wv;               // which words of each line are there

    integer n;
    initial begin
        // (Tags and data are only ever read where dc_wv says a word is
        // there; this is for simulators that would otherwise compare
        // unknown values.)
        for (n = 0; n < NL; n = n + 1)
            dc_tag[n] = {TW{1'b0}};
        dc_wv = {(8*NL){1'b0}};
    end

    wire [DC_BITS-1:0] l_line = l_word[DC_BITS+2:3];
    assign l_hit  = dc_wv[l_word[DC_BITS+2:0]] && dc_tag[l_line] == l_word[29:DC_BITS+3];
    assign l_data = dc_data[l_word[DC_BITS+2:0]];
    assign l_wv   = dc_tag[l_line] == l_word[29:DC_BITS+3] ? dc_wv[{l_line, 3'd0} +: 8] : 8'd0;

    assign m_hit  = dc_wv[m_word[DC_BITS+2:0]] && dc_tag[m_word[DC_BITS+2:3]] == m_word[29:DC_BITS+3];
    assign m_data = dc_data[m_word[DC_BITS+2:0]];

    wire [DC_BITS-1:0] p_line = p_lword[DC_BITS-1:0];
    assign p_here = dc_wv[{p_line, 3'd0} +: 8] != 8'd0 && dc_tag[p_line] == p_lword[26:DC_BITS];

    wire [DC_BITS-1:0] q_line = q_lword[DC_BITS-1:0];
    assign q_here = dc_wv[{q_line, 3'd0} +: 8] != 8'd0 && dc_tag[q_line] == q_lword[26:DC_BITS];

    wire [DC_BITS-1:0] r_line = r_lword[DC_BITS-1:0];
    assign r_here = dc_wv[{r_line, 3'd0} +: 8] != 8'd0 && dc_tag[r_line] == r_lword[26:DC_BITS];

    wire [DC_BITS-1:0] s_line = s_lword[DC_BITS-1:0];
    assign s_here = dc_wv[{s_line, 3'd0} +: 8] != 8'd0 && dc_tag[s_line] == s_lword[26:DC_BITS];

    wire [DC_BITS-1:0] t_line = t_lword[DC_BITS-1:0];
    assign t_here = dc_wv[{t_line, 3'd0} +: 8] != 8'd0 && dc_tag[t_line] == t_lword[26:DC_BITS];

    wire [DC_BITS-1:0] u_line = u_lword[DC_BITS-1:0];
    assign u_here = dc_wv[{u_line, 3'd0} +: 8] != 8'd0 && dc_tag[u_line] == u_lword[26:DC_BITS];

    wire [DC_BITS-1:0] f_line = f_word[DC_BITS+2:3];
    wire [TW-1:0]      f_tag  = f_word[29:DC_BITS+3];
    wire [DC_BITS-1:0] w_line = w_word[DC_BITS+2:3];
    wire [TW-1:0]      w_tag  = w_word[29:DC_BITS+3];
    wire [31:0]        w_bits = {{8{w_strb[3]}}, {8{w_strb[2]}}, {8{w_strb[1]}}, {8{w_strb[0]}}};
    wire               w_here = dc_wv[w_word[DC_BITS+2:0]] && dc_tag[w_line] == w_tag;
    // The answer is older than a write accepted in the same cycle.
    wire               f_keep = f_en && !(w_en && w_word == f_word) && !(w2_en && w2_word == f_word);
    // A word comes in by a write only if all of it is written.
    wire               w_new  = w_en && !w_here && w_alloc && w_strb == 4'b1111;
    // (The two never put words into one line in one cycle with different
    // tags: then the later statement below has the line, and the earlier
    // one's word is not marked.)
    wire               both   = f_keep && w_new && f_line == w_line;

    // The second write. It is the younger: where the first writes the
    // same word, it writes over what the first leaves.
    wire [DC_BITS-1:0] w2_line  = w2_word[DC_BITS+2:3];
    wire [TW-1:0]      w2_tag   = w2_word[29:DC_BITS+3];
    wire [31:0]        w2_bits  = {{8{w2_strb[3]}}, {8{w2_strb[2]}}, {8{w2_strb[1]}}, {8{w2_strb[0]}}};
    wire               w2_tagok = dc_tag[w2_line] == w2_tag;
    wire               w2_same  = w_en && w2_en && w_word == w2_word;
    // The first write takes the line for another address: the second's
    // word has no place here any more.
    wire               w2_taken = w_new && w_line == w2_line && w_tag != w2_tag;
    // A word comes in by it if all of it is written and the line is its
    // address's. (Decided without looking at the answer from memory: an
    // answer for another address that wants the same line gives way, as
    // it does to the first write.)
    wire               w2_new_c = w2_en && !w2_taken && w2_tagok && w2_strb == 4'b1111;
    // The answer from memory is kept.
    wire               f_do   = f_keep && !(both && f_tag != w_tag) &&
                                !(w2_new_c && f_line == w2_line && f_tag != w2_tag);
    // A word read from memory that takes the line from another address
    // in the very cycle a write changes a word of that other address:
    // the line is the new address's from now on, and the write's data
    // must not land in it (it would be the new address's word at that
    // place, with the old address's data). Memory has the write.
    wire               w_gone = f_do && f_line == w_line && f_tag != w_tag;
    wire               w2_gone = f_do && f_line == w2_line && f_tag != w2_tag;
    // The first write's word is here when the first write is done.
    wire               w_keeps = (w_en && w_here && !w_gone) || w_new;
    wire [31:0]        w_res   = w_new ? w_data : (dc_data[w_word[DC_BITS+2:0]] & ~w_bits) | (w_data & w_bits);
    // What the second write finds at its word.
    wire               w2_here = w2_same ? w_keeps : (dc_wv[w2_word[DC_BITS+2:0]] && w2_tagok);
    wire [31:0]        w2_old  = w2_same ? w_res : dc_data[w2_word[DC_BITS+2:0]];
    wire               w2_upd  = w2_en && w2_here && !w2_gone && !w2_taken;
    wire               w2_new  = w2_new_c && !w2_here;

    // Another core's write: the word's place is emptied if the line is
    // that address's, or if this cycle puts that very word there (an
    // answer from memory that is older than the write; this core's own
    // store of the whole word, for which emptying is more than is
    // needed and never wrong). The address is compared, not only the
    // place: until this was so, four processes each walking a table of
    // its own, with the tables at the same places of the cache, emptied
    // each other's lines with every store (docs/OOO.md, "Several of
    // this core": the workload was slower on four cores than on two).
    wire               x_gone = x_en && (dc_tag[x_word[DC_BITS+2:3]] == x_word[29:DC_BITS+3] ||
                                         (f_do && f_word == x_word) || (w_new && w_word == x_word) ||
                                         (w2_new && w2_word == x_word));

    always @(posedge clk) begin
        if (rst || clear) begin
            dc_wv <= {(8*NL){1'b0}};
        end else begin
            if (f_do) begin
                dc_data[f_word[DC_BITS+2:0]] <= f_data;
                dc_tag[f_line] <= f_tag;
                dc_wv[{f_line, 3'd0} +: 8] <= (dc_tag[f_line] == f_tag ? dc_wv[{f_line, 3'd0} +: 8] : 8'd0) |
                                              (8'd1 << f_word[2:0]);
            end
            if (w_en && w_here && !w_gone)
                dc_data[w_word[DC_BITS+2:0]] <= (dc_data[w_word[DC_BITS+2:0]] & ~w_bits) | (w_data & w_bits);
            if (w_new) begin
                dc_data[w_word[DC_BITS+2:0]] <= w_data;
                dc_tag[w_line] <= w_tag;
                dc_wv[{w_line, 3'd0} +: 8] <= (dc_tag[w_line] == w_tag ? dc_wv[{w_line, 3'd0} +: 8] : 8'd0) |
                                              (8'd1 << w_word[2:0]) |
                                              ((both && f_tag == w_tag) ? (8'd1 << f_word[2:0]) : 8'd0);
            end
            // (After the first write's statements: the later assignment
            // to a word or to a bit is the one that stays.)
            if (w2_upd)
                dc_data[w2_word[DC_BITS+2:0]] <= (w2_old & ~w2_bits) | (w2_data & w2_bits);
            if (w2_new) begin
                dc_data[w2_word[DC_BITS+2:0]] <= w2_data;
                dc_wv[w2_word[DC_BITS+2:0]]   <= 1'b1;
            end
            // (Last: whatever the statements above put there.)
            if (x_gone)
                dc_wv[x_word[DC_BITS+2:0]] <= 1'b0;
        end
    end
endmodule

`default_nettype wire
