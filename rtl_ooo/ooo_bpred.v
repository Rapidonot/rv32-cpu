// rtl_ooo/ooo_bpred.v - the out-of-order core's branch predictor tables
// (roadmap X4; docs/OOO.md, "Branch prediction").
//
// Two things are predicted here, both from the address of the instruction
// and the outcomes of the conditional branches before it (the history):
//
//   - the direction of a conditional branch, by a TAGE predictor: a table
//     of two-bit counters indexed by the address alone, and NT tables
//     indexed by the address hashed with the last HLEN[t] outcomes, each
//     entry carrying a tag (so that it is known whose it is), a three-bit
//     counter and a two-bit "useful" count. The entry found with the
//     longest history decides, unless it is new and has not yet proved
//     itself, in which case the next longest does.
//   - the target of an indirect jump (JALR that is not a return), by a
//     tagged table indexed by the address and the last IND_HIST outcomes.
//
// Lookup (p_*) is combinational, for the instruction being decoded.
// Training (u_*) happens when a branch or jump retires, in program order,
// with the history as it was before that instruction; the tables are read
// again then, so what is trained is what they say at that moment, which
// may no longer be what was predicted from.
//
// The history itself and the return stack are the core's: they must be
// put back when instructions are dropped, which only the core can do.
//
// Nothing in here can make the core compute a wrong result: a prediction
// is only ever a guess that the core checks. For that reason, and so that
// the tables can be memories, they have no reset: they start as zeros
// (`initial`) and keep their contents through a reset.
`default_nettype none

module ooo_bpred #(
    parameter GH       = 64,            // history bits kept by the core
    parameter BIM_BITS = 12,            // 2^BIM_BITS counters indexed by address
    parameter NT       = 4,             // tagged tables (1 to 8)
    parameter T_BITS   = 10,            // 2^T_BITS entries in each
    parameter TAG_BITS = 9,
    // History length of table t in bits [8*t+7:8*t]; rising, at most GH.
    parameter [63:0] HLEN = {8'd0, 8'd0, 8'd0, 8'd0, 8'd52, 8'd24, 8'd11, 8'd5},
    parameter IND_BITS = 9,             // 2^IND_BITS indirect targets
    parameter IND_TAG  = 8,
    parameter IND_HIST = 8              // at most IND_BITS
) (
    input  wire          clk,

    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]   p_pc,          // bit 0 of an address is not looked at
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [GH-1:0] p_ghr,
    output wire          p_known,       // the tables have something to say about this branch
    output wire          p_taken,
    output wire          p_ind_hit,
    output wire [31:0]   p_ind_target,

    input  wire          u_valid,       // a conditional branch retires
    input  wire          u_taken,
    input  wire          u_ind_valid,   // an indirect jump retires
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]   u_ind_target,
    input  wire [31:0]   u_pc,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [GH-1:0] u_ghr          // the history before it
);
    localparam EW = TAG_BITS + 5;       // an entry: {tag, counter[2:0], useful[1:0]}

    // (Which of the address bits are used depends on the sizes.)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [30:0] p_a = p_pc[31:1];
    wire [30:0] u_a = u_pc[31:1];
    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------- counters indexed by the address alone
    // {seen, counter[1:0]}: an entry never trained says nothing, and the
    // core then falls back on its static rule.
    reg  [2:0] bim [0:(1 << BIM_BITS) - 1];
    /* verilator lint_off UNUSEDSIGNAL */
    wire [2:0] p_bim = bim[p_a[BIM_BITS-1:0]];     // (the low bit of the counter only matters to training)
    /* verilator lint_on UNUSEDSIGNAL */
    wire [2:0] u_bim = bim[u_a[BIM_BITS-1:0]];
    integer n;
    initial begin
        for (n = 0; n < (1 << BIM_BITS); n = n + 1)
            bim[n] = 3'd0;
    end

    // ---------------- the tagged tables
    wire [NT-1:0]    p_hit, u_hit;
    wire [3*NT-1:0]  p_ctr, u_ctr;
    wire [2*NT-1:0]  p_use, u_use;
    // What training does to each table in this cycle.
    localparam [1:0] OP_NONE = 2'd0, OP_TRAIN = 2'd1, OP_ALLOC = 2'd2, OP_LESS = 2'd3;
    reg  [2*NT-1:0]  w_op;
    reg  [1:0]       train_use;

    // The counters run from 1 to 7 (0 marks an entry never written); 4 and
    // above say taken.
    function [2:0] ctr_step;
        input [2:0] c;
        input       up;
        ctr_step = up ? (c == 3'd7 ? 3'd7 : c + 3'd1) : (c == 3'd1 ? 3'd1 : c - 3'd1);
    endfunction

    genvar t;
    generate
        for (t = 0; t < NT; t = t + 1) begin : tab
            localparam L = HLEN[8*t +: 8];
            reg [EW-1:0] mem [0:(1 << T_BITS) - 1];
            // The history folded onto the width of an index and of a tag
            // (twice, with different widths, so that two histories that
            // fold alike one way seldom do the other).
            wire [T_BITS-1:0]   p_fi, u_fi;
            wire [TAG_BITS-1:0] p_ft, u_ft;
            wire [TAG_BITS-2:0] p_fs, u_fs;
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(T_BITS))       fold_pi (.h(p_ghr), .y(p_fi));
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(T_BITS))       fold_ui (.h(u_ghr), .y(u_fi));
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(TAG_BITS))     fold_pt (.h(p_ghr), .y(p_ft));
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(TAG_BITS))     fold_ut (.h(u_ghr), .y(u_ft));
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(TAG_BITS - 1)) fold_ps (.h(p_ghr), .y(p_fs));
            ooo_fold #(.GH(GH), .L({24'd0, L}), .W(TAG_BITS - 1)) fold_us (.h(u_ghr), .y(u_fs));
            wire [T_BITS-1:0]   p_i = p_a[T_BITS-1:0] ^ p_a[2*T_BITS-1:T_BITS] ^ p_fi;
            wire [T_BITS-1:0]   u_i = u_a[T_BITS-1:0] ^ u_a[2*T_BITS-1:T_BITS] ^ u_fi;
            wire [TAG_BITS-1:0] p_t = p_a[TAG_BITS-1:0] ^ p_ft ^ {p_fs, 1'b0};
            wire [TAG_BITS-1:0] u_t = u_a[TAG_BITS-1:0] ^ u_ft ^ {u_fs, 1'b0};
            wire [EW-1:0]       p_e = mem[p_i];
            wire [EW-1:0]       u_e = mem[u_i];
            // A tag of zero with a counter of zero is an entry never
            // written (allocation writes a counter of 3 or 4).
            assign p_hit[t] = p_e[EW-1:5] == p_t && p_e[4:2] != 3'd0;
            assign u_hit[t] = u_e[EW-1:5] == u_t && u_e[4:2] != 3'd0;
            assign p_ctr[3*t +: 3] = p_e[4:2];
            assign u_ctr[3*t +: 3] = u_e[4:2];
            assign p_use[2*t +: 2] = p_e[1:0];
            assign u_use[2*t +: 2] = u_e[1:0];
            integer m;
            initial begin
                for (m = 0; m < (1 << T_BITS); m = m + 1)
                    mem[m] = {EW{1'b0}};
            end
            wire [1:0]    op = w_op[2*t +: 2];
            wire [EW-1:0] w_word = (op == OP_TRAIN) ? {u_e[EW-1:5], ctr_step(u_e[4:2], u_taken), train_use} :
                                   (op == OP_ALLOC) ? {u_t, u_taken ? 3'd4 : 3'd3, 2'd0} :
                                                      {u_e[EW-1:2], u_e[1:0] - 2'd1};
            always @(posedge clk) begin
                if (op != OP_NONE)
                    mem[u_i] <= w_word;
            end
        end
    endgenerate

    // ---------------- lookup
    // prov: the hit with the longest history; alt: what would have been
    // said without it.
    reg p_pv, p_pp, p_alt, p_weak;
    integer i;
    // (Results through the *_t, as for the group in rv32_core.v.)
    reg p_pv_t;
    reg p_pp_t;
    reg p_alt_t;
    reg p_weak_t;
    always @* begin
        p_pv_t = 1'b0; p_pp_t = p_bim[1]; p_alt_t = p_bim[1]; p_weak_t = 1'b0;
        for (i = 0; i < NT; i = i + 1) begin
            if (p_hit[i]) begin
                p_alt_t  = p_pp_t;
                p_pp_t   = p_ctr[3*i + 2];
                p_weak_t = (p_ctr[3*i +: 3] == 3'd3 || p_ctr[3*i +: 3] == 3'd4) && p_use[2*i +: 2] == 2'd0;
                p_pv_t   = 1'b1;
            end
        end
        p_pv = p_pv_t;
        p_pp = p_pp_t;
        p_alt = p_alt_t;
        p_weak = p_weak_t;
    end
    assign p_known = p_pv || p_bim[2];
    assign p_taken = (p_pv && p_weak) ? p_alt : p_pp;

    // ---------------- training
    reg       u_pv, u_pp, u_alt, u_weak, u_found;
    reg [3:0] u_prov;                   // the table that decided (if u_pv)
    integer j, j2;
    wire      u_final = (u_pv && u_weak) ? u_alt : u_pp;
    reg u_pv_t;
    reg u_pp_t;
    reg u_alt_t;
    reg u_weak_t;
    reg [3:0] u_prov_t;
    always @* begin
        u_pv_t = 1'b0; u_pp_t = u_bim[1]; u_alt_t = u_bim[1]; u_weak_t = 1'b0; u_prov_t = 4'd0;
        for (j = 0; j < NT; j = j + 1) begin
            if (u_hit[j]) begin
                u_alt_t  = u_pp_t;
                u_pp_t   = u_ctr[3*j + 2];
                u_weak_t = (u_ctr[3*j +: 3] == 3'd3 || u_ctr[3*j +: 3] == 3'd4) && u_use[2*j +: 2] == 2'd0;
                u_pv_t   = 1'b1;
                u_prov_t = j[3:0];
            end
        end
        u_pv = u_pv_t;
        u_pp = u_pp_t;
        u_alt = u_alt_t;
        u_weak = u_weak_t;
        u_prov = u_prov_t;
    end
    reg [2*NT-1:0] w_op_t;
    reg [1:0] train_use_t;
    always @* begin
        w_op_t      = {(2*NT){1'b0}};
        u_found   = 1'b0;
        train_use_t = 2'd0;
        for (j2 = 0; j2 < NT; j2 = j2 + 1) begin
            if (u_valid && u_pv && u_prov == j2[3:0]) begin
                // The entry that decided: its counter follows the outcome;
                // it is the more useful for having been right where the
                // alternative was wrong, and the less for the opposite.
                train_use_t = u_use[2*j2 +: 2];
                if (u_pp != u_alt) begin
                    if (u_pp == u_taken) train_use_t = (train_use_t == 2'd3) ? 2'd3 : train_use_t + 2'd1;
                    else                 train_use_t = (train_use_t == 2'd0) ? 2'd0 : train_use_t - 2'd1;
                end
                w_op_t[2*j2 +: 2] = OP_TRAIN;
            end else if (u_valid && u_final != u_taken && (!u_pv || j2[3:0] > u_prov) && !u_found) begin
                // Mispredicted: the branch gets an entry in one table with
                // a longer history, the first whose entry is of no use to
                // anybody; those passed over on the way (all of them, if
                // none is free) lose a little usefulness, so that one will
                // be free another time.
                if (u_use[2*j2 +: 2] == 2'd0) begin
                    u_found = 1'b1;
                    w_op_t[2*j2 +: 2] = OP_ALLOC;
                end else begin
                    w_op_t[2*j2 +: 2] = OP_LESS;
                end
            end
        end
        w_op = w_op_t;
        train_use = train_use_t;
    end

    always @(posedge clk) begin
        // The plain counter is trained when it was what decided, or what
        // would have without a new entry that had not proved itself.
        if (u_valid && (!u_pv || u_weak))
            bim[u_a[BIM_BITS-1:0]] <= !u_bim[2] ? {1'b1, u_taken ? 2'd2 : 2'd1} :
                                      {1'b1, u_taken ? (u_bim[1:0] == 2'd3 ? 2'd3 : u_bim[1:0] + 2'd1)
                                                     : (u_bim[1:0] == 2'd0 ? 2'd0 : u_bim[1:0] - 2'd1)};
    end

    // ---------------- indirect jumps: {seen, tag, target[31:1]}
    localparam IW = IND_TAG + 32;
    reg  [IW-1:0] ind [0:(1 << IND_BITS) - 1];
    wire [IND_BITS-1:0] p_ii = p_a[IND_BITS-1:0] ^ {{(IND_BITS-IND_HIST){1'b0}}, p_ghr[IND_HIST-1:0]};
    wire [IND_BITS-1:0] u_ii = u_a[IND_BITS-1:0] ^ {{(IND_BITS-IND_HIST){1'b0}}, u_ghr[IND_HIST-1:0]};
    wire [IW-1:0] p_ie = ind[p_ii];
    assign p_ind_hit    = p_ie[IW-1] && p_ie[IW-2:31] == p_a[IND_BITS+IND_TAG-1:IND_BITS];
    assign p_ind_target = {p_ie[30:0], 1'b0};
    integer q;
    initial begin
        for (q = 0; q < (1 << IND_BITS); q = q + 1)
            ind[q] = {IW{1'b0}};
    end
    always @(posedge clk) begin
        if (u_ind_valid)
            ind[u_ii] <= {1'b1, u_a[IND_BITS+IND_TAG-1:IND_BITS], u_ind_target[31:1]};
    end
endmodule

`default_nettype wire
