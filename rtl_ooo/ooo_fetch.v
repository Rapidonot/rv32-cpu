// rtl_ooo/ooo_fetch.v - the out-of-order core's instruction fetch, with an
// instruction cache (roadmap X4; docs/OOO.md, "The front end").
//
// It does what rtl/rv32_fetch.v does for the pipeline, and hands over up
// to FW instructions a cycle instead of one. The instruction bus gives
// one word per request, so more than one instruction a cycle can only
// come from memory inside the core: a cache of words that were fetched
// before.
//
// The cache. 2^IC_BITS lines of eight words, direct-mapped, each word
// with a valid bit of its own. A line is tagged with the address the
// fetch unit asked for (virtual, if paging is on) and the privilege mode
// it was fetched in. Only words that were fetched without an error are
// kept. So a hit means: this address, in this mode, was fetched
// successfully since the cache was last emptied, and nothing that decides
// whether or how it can be fetched has changed since, because the core
// empties the cache (ic_clear) at everything that could change it: a
// write to satp or to a PMP register, SFENCE.VMA, FENCE.I. The
// translation and protection of fetches are therefore still done by the
// path every word takes the first time (the core's, around the request
// port below) and are not repeated here.
//
// Reading the cache takes a cycle (the arrays are read with the address
// registered, as a block RAM would be): a lookup for up to four words,
// to the end of a line at most, is sent in one cycle, and in the next
// the words that were there go into the buffer. Lookups follow each
// other every cycle while they hit. At the first word that is missing,
// the unit turns to the bus: it requests that word and the rest of its
// line, puts each in the cache and in the buffer, and returns to lookups
// at the end of the line. The requests follow each other as the bus
// takes them, without waiting for the answers (PIPE; up to seven under
// way, never one whose answer would have nowhere to go): the answers
// come in the order of the requests (docs/OOO.md, "The refill of a
// line"). PIPE = 0: one request at a time, as rv32_fetch does.
//
// The buffer holds 16-bit parcels, as rv32_fetch's does, up to 32 of
// them. The instructions handed over are cut from its head, and from
// what arrives in the same cycle behind it: the first needs one parcel
// if it is compressed (or could not be fetched) and two otherwise, the
// second starts behind the first, and so on. The core says how many it
// took (`take`), always the first ones.
//
// flush: drop everything and continue at flush_pc. If `hold` is set with
// it, the privilege mode is changing in this cycle and the first lookup
// waits a cycle for it. redirect: the last instruction taken in this
// cycle is a jump predicted taken; drop what is behind it and continue at
// redirect_pc. Errors are reported as rv32_fetch reports them.
`default_nettype none

module ooo_fetch #(
    parameter [31:0] RESET_PC = 32'h8000_0000,
    parameter        RVC = 1,
    parameter        FW = 4,            // instructions handed over in a cycle, at most (1 to 4)
    parameter        IC_BITS = 9,       // 2^IC_BITS lines of 32 bytes
    parameter        PIPE = 1,          // 1: a line's requests follow each other without waiting for answers
    parameter        BTB = 1,           // 1: a branch target buffer: lookups follow jumps before they are decoded
    parameter        BTB_BITS = 10      // 2^BTB_BITS entries, one for each word of code (3 at least)
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        flush,
    input  wire        hold,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] flush_pc,        // bit 0 of a target is not looked at
    input  wire        redirect,
    input  wire [31:0] redirect_pc,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [2:0]  take,            // instructions consumed in this cycle

    // The branch target buffer is told by the core: behind the
    // instruction whose last parcel is at bt_key the fetch should go to
    // bt_tgt (bt_set), or should go straight on (!bt_set).
    input  wire        bt_u,
    input  wire        bt_set,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] bt_key,
    input  wire [31:0] bt_tgt,
    /* verilator lint_on UNUSEDSIGNAL */

    input  wire        ic_clear,
    input  wire [1:0]  priv,

    output wire        req_valid,
    input  wire        req_ready,
    output wire [31:0] req_addr,
    output wire        req_none,        // no request is waiting for its answer
    input  wire        rsp_valid,
    input  wire        rsp_err,
    input  wire [31:0] rsp_rdata,
    output wire [29:0] rsp_word,

    output reg  [FW-1:0]    out_valid,
    output reg  [32*FW-1:0] out_pc,
    output reg  [32*FW-1:0] out_insn,   // bits 31:16 are rubbish if it is compressed
    output reg  [FW-1:0]    out_err,
    output reg  [FW-1:0]    out_err2,
    // Behind this instruction the unit went elsewhere on the branch
    // target buffer's word, to out_tgt: the next instruction offered, if
    // there is one, is the one at out_tgt. The core says whether that is
    // where the instruction goes (and redirects if not).
    output reg  [FW-1:0]    out_jmp,
    output reg  [32*FW-1:0] out_tgt
);
    localparam NL  = 1 << IC_BITS;
    localparam TW  = 2 + 27 - IC_BITS;  // a tag: the mode and the rest of the word address
    localparam CAP = 32;                // parcels in the buffer

    // ---------------- the cache
    reg [TW-1:0] ic_tag [0:NL-1];
    reg [8*NL-1:0] ic_wv;               // which words of each line are there
    wire         wr;                    // a fetched word is put in
    wire [IC_BITS-1:0] wr_line;
    wire [2:0]   wr_off;
    wire [31:0]  wr_data;
    wire [IC_BITS-1:0] rd_line;         // the line looked up in this cycle
    wire         rd;
    reg  [255:0] f2_data;               // what the last lookup read
    reg  [TW-1:0] f2_tag;
    reg  [7:0]   f2_wv;
    integer n;
    initial begin
        for (n = 0; n < NL; n = n + 1)
            ic_tag[n] = {TW{1'b0}};
        ic_wv = {(8*NL){1'b0}};
    end
    genvar w;
    generate
        for (w = 0; w < 8; w = w + 1) begin : col
            reg [31:0] mem [0:NL-1];
            integer m;
            initial begin
                for (m = 0; m < NL; m = m + 1)
                    mem[m] = 32'd0;
            end
            always @(posedge clk) begin
                if (wr && wr_off == w)
                    mem[wr_line] <= wr_data;
                if (rd)
                    f2_data[32*w +: 32] <= mem[rd_line];
            end
        end
    endgenerate

    // ---------------- state
    reg [29:0] fword;                   // the next word to look up or request
    reg        fskip;                   // ... of which only the upper half is wanted
    reg        filling;                 // words are coming from the bus; no lookups
    reg        fill_more;               // ... and more are to be requested
    // Requests that wait for their answers, oldest first (the answers
    // come in this order).
    reg [29:0] pq_word [0:7];
    reg [1:0]  pq_priv [0:7];
    reg [7:0]  pq_skip;
    reg [7:0]  pq_kill;                 // the answer is not for the buffer (the unit went elsewhere meanwhile)
    reg [7:0]  pq_drop;                 // ... nor for the cache (a flush, or the cache was emptied)
    reg [2:0]  pq_h, pq_t;
    reg [3:0]  pn;                      // how many
    reg [3:0]  pl;                      // ... of them for the buffer
    wire       pending      = pn != 4'd0;
    wire       pending_kill = pq_kill[pq_h];
    wire       pending_skip = pq_skip[pq_h];
    wire [29:0] pending_word = pq_word[pq_h];
    wire [1:0]  pending_priv = pq_priv[pq_h];
    reg        f2_v;                    // a lookup was sent in the last cycle
    reg [29:0] f2_word;
    reg [2:0]  f2_n;                    // for this many words (1 to 4)
    reg        f2_skip;
    reg [1:0]  f2_priv;

    reg [17:0] buffer [0:CAP-1];        // {the unit went elsewhere behind it, error, 16 bits}
    reg [4:0]  bhead;
    reg [5:0]  bcount;
    reg [30:0] head_pc;                 // pc[31:1] of the oldest parcel

    // ---------------- the branch target buffer (docs/OOO.md, "The branch
    // target buffer"). One entry for each word of code, found by the
    // word's address: the half of the word in which an instruction ends
    // behind which the fetch should go elsewhere, and where. It is a
    // hint and nothing more: the core checks every instruction behind
    // which the unit went elsewhere against its own prediction, made at
    // decode as before, and redirects if they differ. The entries are in
    // four memories by the word's two low address bits, so that the four
    // words of a lookup are one read of each.
    localparam NBT = 1 << (BTB_BITS - 2);
    localparam BTW = 2 + 30 - BTB_BITS; // a tag: the mode and the rest of the word address
    localparam BEW = BTW + 1 + 31;      // {tag, half, target[31:1]}
    // A counter for each entry: up when the core says the fetch should
    // have gone to the target, down when it says straight on; the entry
    // is followed from two up. A new entry starts at two.
    reg  [8*NBT-1:0]  bt_c;
    wire [1:0]        bt_old = bt_c[{bt_kw[BTB_BITS-1:0], 1'b0} +: 2];
    reg  [4*BEW-1:0]  f2_bt;            // the four entries the last lookup read, by bank
    reg  [3:0]        f2_btv;
    reg               f2_nobtb;         // the last lookup is not to follow them
    // Targets of the parcels in the buffer behind which the unit went
    // elsewhere, oldest first.
    reg  [30:0] tq [0:3];
    reg  [1:0]  tq_h;
    reg  [2:0]  tq_n;
    wire [29:0] bt_kw = bt_key[31:2];
    wire        bt_wr = (BTB != 0) && bt_u && bt_set;
    wire [BEW-1:0] bt_wdata = {priv, bt_kw[29:BTB_BITS], bt_key[1], bt_tgt[31:2], (RVC != 0) && bt_tgt[1]};
    wire [29:0] look_word;
    wire        look;
    genvar bk;
    generate
        for (bk = 0; bk < 4; bk = bk + 1) begin : btb
            reg [BEW-1:0] mem [0:NBT-1];
            integer m;
            initial begin
                for (m = 0; m < NBT; m = m + 1)
                    mem[m] = {BEW{1'b0}};
            end
            // The word of the lookup that is in this bank (if the lookup
            // reaches it; it never goes past the end of a line).
            wire [1:0] lo  = bk;
            wire [1:0] ahead = lo - look_word[1:0];
            wire [2:0] off = look_word[2:0] + {1'b0, ahead};
            wire [BTB_BITS-1:0] ridx = {look_word[BTB_BITS-1:3], off};
            always @(posedge clk) begin
                if (bt_wr && bt_kw[1:0] == lo)
                    mem[bt_kw[BTB_BITS-1:2]] <= bt_wdata;
                if (look) begin
                    f2_bt[BEW*bk +: BEW] <= mem[ridx[BTB_BITS-1:2]];
                    f2_btv[bk]           <= bt_c[{ridx, 1'b1}];
                end
            end
        end
    endgenerate

    assign rsp_word = pending_word;

    // ---------------- what arrives in this cycle: from a lookup ...
    wire [TW-1:0] f2_want = {f2_priv, f2_word[29:IC_BITS+3]};
    wire          f2_tag_ok = f2_tag == f2_want;
    // The words found, counted from the first wanted one.
    reg  [2:0] hitw;
    reg        hit_open;
    integer    h;
    always @* begin
        hitw = 3'd0;
        hit_open = f2_v && f2_tag_ok;
        for (h = 0; h < 4; h = h + 1) begin
            if (hit_open && h[2:0] < f2_n && f2_wv[f2_word[2:0] + h[2:0]])
                hitw = hitw + 3'd1;
            else
                hit_open = 1'b0;
        end
    end
    // Of those words, the first in which the branch target buffer has an
    // instruction ending behind which the fetch goes elsewhere: the
    // parcels up to that one are kept, and the next lookup is at its
    // target.
    reg         bhit;
    reg  [3:0]  bkeep;                  // parcels kept
    reg  [30:0] btgt;
    reg  [1:0]  bb;
    reg  [BEW-1:0] be;
    integer     g;
    always @* begin
        bhit  = 1'b0;
        bkeep = 4'd0;
        btgt  = 31'd0;
        bb    = 2'd0;
        be    = {BEW{1'b0}};
        for (g = 3; g >= 0; g = g - 1) begin
            bb = f2_word[1:0] + g[1:0];
            be = f2_bt[BEW*bb +: BEW];
            if ((BTB != 0) && !f2_nobtb && tq_n != 3'd4 && g[2:0] < hitw && f2_btv[bb] &&
                be[BEW-1:32] == {f2_priv, f2_word[29:BTB_BITS]} &&
                !(g == 0 && f2_skip && !be[31])) begin
                bhit  = 1'b1;
                bkeep = {g[2:0], 1'b0} + {3'd0, be[31]} + 4'd1 - {3'd0, f2_skip};
                btgt  = be[30:0];
            end
        end
    end
    wire miss = f2_v && hitw != f2_n && !bhit;

    // ... or from the bus.
    wire arriving = pending && rsp_valid && !pending_kill;

    // As parcels, oldest first.
    reg  [17:0] in_p [0:7];
    reg  [3:0]  in_n;
    reg  [31:0] hw;
    reg  [2:0]  fo;
    integer     a;
    // (Results through the *_t, as for the group in rv32_core.v.)
    reg [3:0] in_n_t;
    always @* begin
        for (a = 0; a < 8; a = a + 1)
            in_p[a] = 18'd0;
        in_n_t = 4'd0;
        hw   = 32'd0;
        fo   = 3'd0;
        if (arriving) begin
            if (pending_skip) begin
                in_p[0] = {1'b0, rsp_err, rsp_rdata[31:16]};
                in_n_t    = 4'd1;
            end else begin
                in_p[0] = {1'b0, rsp_err, rsp_rdata[15:0]};
                in_p[1] = {1'b0, rsp_err, rsp_rdata[31:16]};
                in_n_t    = 4'd2;
            end
        end else begin
            for (a = 0; a < 4; a = a + 1) begin
                if (a[2:0] < hitw) begin
                    fo = f2_word[2:0] + a[2:0];
                    hw = f2_data[{fo, 5'd0} +: 32];
                    if (!(a == 0 && f2_skip)) begin
                        in_p[in_n_t[2:0]] = {2'b00, hw[15:0]};
                        in_n_t = in_n_t + 4'd1;
                    end
                    in_p[in_n_t[2:0]] = {2'b00, hw[31:16]};
                    in_n_t = in_n_t + 4'd1;
                end
            end
            if (bhit) begin
                for (a = 0; a < 8; a = a + 1) begin
                    if (a[3:0] >= bkeep)
                        in_p[a] = 18'd0;
                    else if (a[3:0] == bkeep - 4'd1)
                        in_p[a] = in_p[a] | 18'h20000;
                end
                in_n_t = bkeep;
            end
        end
        in_n = in_n_t;
    end

    // ---------------- the instructions at the head
    // win[i]: parcel i from the head, out of the buffer or of what arrives.
    wire [6:0] total = {1'b0, bcount} + {3'd0, in_n};
    reg  [17:0] win [0:8];
    integer     v;
    reg  [2:0]  vi;
    always @* begin
        for (v = 0; v < 9; v = v + 1) begin
            vi = v[2:0] - bcount[2:0];
            win[v] = (v[5:0] < bcount) ? buffer[bhead + v[4:0]] : in_p[vi];
        end
    end
    reg  [3:0]  pos;                    // parcels before the instruction looked at
    reg  [4*FW-1:0] ends;               // parcels up to and with instruction k
    reg         o_open, o_c;
    reg  [17:0] p0, p1;
    reg  [30:0] cpc, ctg;               // where the instruction looked at is; where the unit went behind it
    reg  [2:0]  cj;                     // instructions before it behind which the unit went elsewhere
    reg         o_two, o_jmp;
    reg  [31*FW-1:0] nexts, nexts_t;    // where the instruction behind instruction k is
    reg  [3*FW-1:0]  jumps, jumps_t;    // cj up to and with instruction k
    reg         miscut;
    integer     k;
    reg [FW-1:0] out_valid_t;
    reg [32*FW-1:0] out_pc_t;
    reg [32*FW-1:0] out_insn_t;
    reg [FW-1:0] out_err_t;
    reg [FW-1:0] out_err2_t;
    reg [4*FW-1:0] ends_t;
    reg [FW-1:0] cut_valid;             // out_valid, but for flush
    reg [FW-1:0] out_jmp_t;
    reg [32*FW-1:0] out_tgt_t;
    // (flush is not asked in this block, only behind it: it arrives late
    // and more than once, and all it decides is whether what was cut is
    // offered.)
    always @* begin
        pos    = 4'd0;
        o_open = 1'b1;
        cpc    = head_pc;
        cj     = 3'd0;
        miscut = 1'b0;
        for (k = 0; k < FW; k = k + 1) begin
            p0  = win[pos];
            p1  = win[pos + 4'd1];
            o_c = (RVC != 0) && p0[1:0] != 2'b11;
            // (One whose first parcel could not be fetched is handed over
            // at once, as a failure.)
            o_two = !(o_c || p0[16]);
            // The unit went elsewhere behind its last parcel: the oldest
            // target not yet used, which is the one arriving in this
            // cycle if none is waiting.
            o_jmp = o_two ? p1[17] : p0[17];
            ctg   = (cj < tq_n) ? tq[tq_h + cj[1:0]] : btgt;
            out_pc_t[32*k +: 32]   = {cpc, 1'b0};
            out_insn_t[32*k +: 32] = {p1[15:0], p0[15:0]};
            out_jmp_t[k]           = o_jmp;
            out_tgt_t[32*k +: 32]  = {ctg, 1'b0};
            // An instruction of two parcels behind whose first the unit
            // went elsewhere: the buffer was wrong about where an
            // instruction ends (code that changed, or is run from two
            // alignments), and its second parcel is not here. It is not
            // offered; when it is the oldest, the unit starts again at
            // it, and that lookup does not ask the buffer (below).
            if (o_open && o_two && p0[17] && {3'd0, pos} < total) begin
                if (k == 0)
                    miscut = 1'b1;
                o_open = 1'b0;
            end
            if (o_open && {3'd0, pos} + (o_two ? 7'd2 : 7'd1) <= total) begin
                out_valid_t[k] = 1'b1;
                pos = pos + (o_two ? 4'd2 : 4'd1);
                if (o_jmp) begin
                    cpc = ctg;
                    cj  = cj + 3'd1;
                end else
                    cpc = cpc + (o_two ? 31'd2 : 31'd1);
            end else begin
                out_valid_t[k] = 1'b0;
                o_open = 1'b0;
            end
            out_err_t[k]           = p0[16] || (!o_c && p1[16]);
            out_err2_t[k]          = !p0[16];
            ends_t[4*k +: 4] = pos;
            nexts_t[31*k +: 31] = cpc;
            jumps_t[3*k +: 3]   = cj;
        end
        nexts = nexts_t;
        jumps = jumps_t;
        out_jmp = out_jmp_t;
        out_tgt = out_tgt_t;
        cut_valid = out_valid_t;
        out_pc = out_pc_t;
        out_insn = out_insn_t;
        out_err = out_err_t;
        out_err2 = out_err2_t;
        ends = ends_t;
    end
    always @*
        out_valid = flush ? {FW{1'b0}} : cut_valid;
    // Parcels of the `take` first instructions. (Apart from the above,
    // which the core's `take` itself depends on.)
    reg  [3:0]  used;
    integer     u;
    reg [3:0] used_t;
    reg [30:0] head_next, head_next_t;  // where the oldest parcel left is
    reg [2:0]  jused, jused_t;          // targets used up
    always @* begin
        used_t = 4'd0;
        head_next_t = head_pc;
        jused_t = 3'd0;
        for (u = 0; u < FW; u = u + 1)
            if (u[2:0] < take && !flush) begin
                used_t = ends[4*u +: 4];
                head_next_t = nexts[31*u +: 31];
                jused_t = jumps[3*u +: 3];
            end
        used = used_t;
        head_next = head_next_t;
        jused = jused_t;
    end

    // ---------------- what next
    // (miscut: nothing is offered then, so the core takes nothing and
    // does not redirect.)
    wire        recut      = miscut && !flush;
    wire        restart    = flush || (redirect && take != 3'd0) || recut;
    wire [31:1] restart_pc = flush ? flush_pc[31:1] : recut ? head_pc : redirect_pc[31:1];
    wire        restart_odd = (RVC != 0) && restart_pc[1];
    wire [6:0]  left       = total - {3'd0, used};     // parcels kept after this cycle

    // A lookup: when lookups are what is going on, nothing is outstanding
    // on the bus that would arrive beside its answer, and there is room
    // for what it may bring (eight parcels) on top of what is there.
    wire        lookups = !filling && !miss && pl == 4'd0;
    assign      look    = !rst && (restart ? !hold : (lookups && left <= 7'd16));
    assign      look_word = restart ? restart_pc[31:2] : bhit ? btgt[30:1] : fword;
    wire [3:0]  to_end  = 4'd8 - {1'b0, look_word[2:0]};
    wire [2:0]  look_n  = (to_end > 4'd4) ? 3'd4 : to_end[2:0];
    assign rd      = look;
    assign rd_line = look_word[IC_BITS+2:3];

    // A request on the bus: only with room for its answer and for the
    // answers of those before it (two parcels each).
    wire idle = (PIPE != 0) ? pn < 4'd7 : (!pending || rsp_valid);
    assign req_valid = !rst && filling && fill_more && !restart && idle && left + {2'd0, pl, 1'b0} <= 7'd28;
    assign req_none  = !pending;
    assign req_addr  = {fword, 2'b00};
    wire   req_fire  = req_valid && req_ready;

    // A word from the bus goes into the cache if it was fetched without
    // an error. Also when the core takes a jump out of it in the very
    // cycle it arrives and sends the unit elsewhere (redirect): it is a
    // word of this address in this mode all the same. (It used not to be
    // kept then, and a jump that is the first word fetched at a jump's
    // target was asked of the bus every time it ran; docs/OOO.md, "The
    // front end".) So is a word whose answer comes after the unit was
    // sent elsewhere by such a jump (pq_kill without pq_drop): the rest
    // of a line that was asked for behind the jump's word. Not on a
    // flush, and not what was asked for before one: that may be a change
    // of what can be fetched.
    wire [IC_BITS-1:0] p_line = pending_word[IC_BITS+2:3];
    wire [TW-1:0]      p_tag  = {pending_priv, pending_word[29:IC_BITS+3]};
    assign wr      = pending && rsp_valid && !pq_drop[pq_h] && !rsp_err && !flush && !ic_clear;
    assign wr_line = p_line;
    assign wr_off  = pending_word[2:0];
    assign wr_data = rsp_rdata;

    integer b;
    always @(posedge clk) begin
        // The branch target buffer is emptied with the cache: what was
        // learnt about code that can no longer be fetched, or not as it
        // was, is of no use. (Nothing depends on it.)
        if (rst || ic_clear)
            bt_c <= {(8*NBT){1'b0}};
        else if ((BTB != 0) && bt_u)
            bt_c[{bt_kw[BTB_BITS-1:0], 1'b0} +: 2] <= bt_set ? (bt_old == 2'd0 ? 2'd2 : bt_old == 2'd3 ? 2'd3 : bt_old + 2'd1)
                                                             : (bt_old == 2'd0 ? 2'd0 : bt_old - 2'd1);
        if (rst || ic_clear) begin
            ic_wv <= {(8*NL){1'b0}};
        end else if (wr) begin
            ic_tag[p_line] <= p_tag;
            ic_wv[{p_line, 3'd0} +: 8] <= (ic_tag[p_line] == p_tag ? ic_wv[{p_line, 3'd0} +: 8] : 8'd0) |
                                          (8'd1 << pending_word[2:0]);
        end
        if (rd) begin
            f2_tag <= ic_tag[rd_line];
            f2_wv  <= ic_wv[{rd_line, 3'd0} +: 8];
        end

        if (rst) begin
            fword        <= RESET_PC[31:2];
            fskip        <= 1'b0;
            filling      <= 1'b0;
            fill_more    <= 1'b0;
            pq_h         <= 3'd0;
            pq_t         <= 3'd0;
            pn           <= 4'd0;
            pl           <= 4'd0;
            pq_kill      <= 8'd0;
            pq_drop      <= 8'd0;
            f2_v         <= 1'b0;
            bhead        <= 5'd0;
            bcount       <= 6'd0;
            head_pc      <= RESET_PC[31:1];
            tq_h         <= 2'd0;
            tq_n         <= 3'd0;
            f2_nobtb     <= 1'b0;
        end else begin
            // ---- the buffer
            for (b = 0; b < 8; b = b + 1)
                if (b[3:0] < in_n)
                    buffer[bhead + bcount[4:0] + b[4:0]] <= in_p[b];
            bhead   <= bhead + {1'b0, used};
            bcount  <= left[5:0];
            head_pc <= head_next;
            if (bhit)
                tq[tq_h + tq_n[1:0]] <= btgt;
            tq_h <= tq_h + jused[1:0];
            tq_n <= tq_n + {2'd0, bhit} - jused;

            // ---- the bus
            if (pending && rsp_valid) begin
                pq_h <= pq_h + 3'd1;
                // (The last word of the line: back to lookups.)
                if (!pending_kill && !fill_more && pl == 4'd1)
                    filling <= 1'b0;
            end
            pn <= pn + {3'd0, req_fire} - {3'd0, pending && rsp_valid};
            pl <= pl + {3'd0, req_fire} - {3'd0, arriving};
            if (req_fire) begin
                pq_word[pq_t] <= fword;
                pq_priv[pq_t] <= priv;
                pq_skip[pq_t] <= fskip;
                pq_kill[pq_t] <= 1'b0;
                pq_drop[pq_t] <= 1'b0;
                pq_t         <= pq_t + 3'd1;
                fword        <= fword + 30'd1;
                fskip        <= 1'b0;
                if (fword[2:0] == 3'd7)
                    fill_more <= 1'b0;
            end

            // ---- lookups
            f2_v <= look;
            if (look) begin
                f2_word <= look_word;
                f2_n    <= look_n;
                f2_skip <= restart ? restart_odd : bhit ? btgt[0] : fskip;
                f2_priv <= priv;
                f2_nobtb <= recut;
                fword   <= look_word + {27'd0, look_n};
                fskip   <= 1'b0;
            end
            // (The lookup behind a word of the branch target buffer
            // could not be sent in this cycle.)
            if (bhit && !look) begin
                fword <= btgt[30:1];
                fskip <= btgt[0];
            end
            if (miss && !restart) begin
                filling   <= 1'b1;
                fill_more <= 1'b1;
                fword     <= f2_word + {27'd0, hitw};
                fskip     <= f2_skip && hitw == 3'd0;
            end

            // ---- starting again somewhere else
            if (restart) begin
                bhead     <= 5'd0;
                bcount    <= 6'd0;
                head_pc   <= restart_pc;
                tq_h      <= 2'd0;
                tq_n      <= 3'd0;
                filling   <= 1'b0;
                fill_more <= 1'b0;
                // (No request is accepted in such a cycle: all that are
                // under way are older.)
                pq_kill   <= 8'hff;
                pl        <= 4'd0;
                if (!look) begin
                    fword <= restart_pc[31:2];
                    fskip <= restart_odd;
                end
            end
            if (flush || ic_clear)
                pq_drop <= 8'hff;
        end
    end
endmodule

`default_nettype wire
