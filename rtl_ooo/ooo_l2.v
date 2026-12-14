// rtl_ooo/ooo_l2.v - the out-of-order core's second-level cache (roadmap
// X4; docs/OOO.md, "The second level").
//
// One cache behind both first-level caches: 2^L2_BITS lines of eight
// words, direct-mapped, each word with its own valid bit, addressed by
// physical word (the shape of ooo_dcache.v, larger). It stands between
// the core's two sides and the memory model (ooo_memlat.v): a read that
// the core may make ahead of retirement and whose word is here is
// answered from here, L2_LAT + 1 cycles after the request, and never
// reaches the bus; every other request goes to the bus as before and
// its answer comes back as late as memory's are.
//
// Like the data cache it is a copy and never the only place a value is:
// every write goes to the bus (the core sends it there; this module
// only watches). What must hold is that a word that is here equals
// memory's. Three things keep that:
//
//   - a word comes in only from memory's answer to a read;
//   - every write the bus accepts changes the word here, if it is here,
//     in the cycle it is accepted;
//   - a read's answer is on its way for as long as memory takes, and a
//     write to its word accepted meanwhile (or in the cycle the read was
//     accepted, or in the one its answer arrives) makes the answer older
//     than memory: it is handed to whoever asked and not kept (s_keep).
//
// With several cores on one bus (rtl_mp/mp_bus.v) another core's write
// to a word (x_en, x_word) is a write this module does not see the data
// of: the word here is emptied, and an answer on its way for it is not
// kept, as for the core's own writes. (A word answered from here in the
// very cycle of that write is the word as it was before the write; the
// core knows that, rv32_core.v.)
//
// Each side is answered in the order of its requests, whichever of them
// went to memory: the core knows whose an answer is by counting. So an
// answer from here waits behind an older one from memory. The queues
// hold sixteen requests a side; the core never has more under way.
//
// At most one thing changes a line in a cycle: a write first, then the
// data side's answer, then the instruction side's. An answer that would
// change a line something before it changes in that cycle is not kept
// (not keeping one is always right). The lookup is answered in the
// cycle of the request, as the first level's is; what a hit costs is in
// L2_LAT, not in how this file is written.
//
// After a reset the valid bits are cleared a line a cycle (2^L2_BITS
// cycles); until that is done nothing is answered from here and nothing
// is kept.
`default_nettype none

module ooo_l2 #(
    parameter L2_BITS = 13,             // 2^L2_BITS lines of 32 bytes
    parameter L2_LAT  = 3               // a hit is answered L2_LAT + 1 cycles after the request
) (
    input  wire        clk,
    input  wire        rst,
    // ---- the instruction side
    input  wire        i_look,          // a read is offered that may be answered from here
    input  wire [29:0] i_word,
    output wire        i_hit,           // ... and is: it need not go to the bus
    input  wire        i_fire,          // a request is accepted (here or by the bus)
    input  wire        i_fill,          // ... a read of plain memory: its answer may be kept
    input  wire        i_m_valid,       // memory's answers, in the order of the requests sent to it
    input  wire        i_m_err,
    input  wire [31:0] i_m_rdata,
    output wire        i_rsp_valid,     // the answers the core is given, in the order of its requests
    output wire        i_rsp_err,
    output wire [31:0] i_rsp_rdata,
    // ---- the data side
    input  wire        d_look,
    input  wire [29:0] d_word,
    output wire        d_hit,
    input  wire        d_fire,
    input  wire        d_fill,
    input  wire [3:0]  d_wstrb,         // of the request accepted: a write if not zero
    input  wire [31:0] d_wdata,
    input  wire        d_m_valid,
    input  wire        d_m_err,
    input  wire [31:0] d_m_rdata,
    output wire        d_rsp_valid,
    output wire        d_rsp_err,
    output wire [31:0] d_rsp_rdata,
    // ---- another core's write, accepted by the bus the cores share
    input  wire        x_en,
    input  wire [29:0] x_word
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

    // ---- lookups
    wire [LB-1:0] il_line = i_word[LB+2:3];
    wire          i_here  = up && c_wv[il_line][i_word[2:0]] && c_tag[il_line] == i_word[29:LB+3];
    wire [31:0]   i_data  = c_data[i_word[LB+2:0]];
    assign        i_hit   = i_look && i_here;
    wire [LB-1:0] dl_line = d_word[LB+2:3];
    wire          d_here  = up && c_wv[dl_line][d_word[2:0]] && c_tag[dl_line] == d_word[29:LB+3];
    wire [31:0]   d_data  = c_data[d_word[LB+2:0]];
    assign        d_hit   = d_look && d_here && d_wstrb == 4'b0000;        // (a write is never answered here)

    // A write accepted by the bus now.
    wire          w_en    = d_fire && d_wstrb != 4'b0000;

    // ---- each side's requests under way (ooo_l2_side.v)
    wire        ix_keep, dx_keep;       // memory's answer now is to be kept
    wire [29:0] ix_word, dx_word;       // ... and is this word's

    ooo_l2_side #(.L2_LAT(L2_LAT)) iside (
        .clk (clk), .rst (rst),
        .fire (i_fire), .hit (i_hit), .word (i_word), .data (i_data),
        .keep (i_fill && !i_hit && !(w_en && d_word == i_word) && !(x_en && x_word == i_word)),
        .w_en (w_en), .w_word (d_word),
        .k_en (x_en), .k_word (x_word),
        .m_valid (i_m_valid), .m_err (i_m_err), .m_rdata (i_m_rdata),
        .rsp_valid (i_rsp_valid), .rsp_err (i_rsp_err), .rsp_rdata (i_rsp_rdata),
        .x_keep (ix_keep), .x_word (ix_word)
    );
    ooo_l2_side #(.L2_LAT(L2_LAT)) dside (
        .clk (clk), .rst (rst),
        .fire (d_fire), .hit (d_hit), .word (d_word), .data (d_data),
        .keep (d_fill && !d_hit && d_wstrb == 4'b0000 && !(x_en && x_word == d_word)),
        .w_en (w_en), .w_word (d_word),
        .k_en (x_en), .k_word (x_word),
        .m_valid (d_m_valid), .m_err (d_m_err), .m_rdata (d_m_rdata),
        .rsp_valid (d_rsp_valid), .rsp_err (d_rsp_err), .rsp_rdata (d_rsp_rdata),
        .x_keep (dx_keep), .x_word (dx_word)
    );

    // ---- what changes the cache
    wire [LB-1:0] w_line  = d_word[LB+2:3];
    wire [31:0]   w_bits  = {{8{d_wstrb[3]}}, {8{d_wstrb[2]}}, {8{d_wstrb[1]}}, {8{d_wstrb[0]}}};
    wire          w_do    = w_en && d_here;
    wire [LB-1:0] df_line = dx_word[LB+2:3];
    wire [TW-1:0] df_tag  = dx_word[29:LB+3];
    wire          df_do   = up && dx_keep && !(w_en && d_word == dx_word) && !(w_do && w_line == df_line);
    wire [LB-1:0] if_line = ix_word[LB+2:3];
    wire [TW-1:0] if_tag  = ix_word[29:LB+3];
    wire          if_do   = up && ix_keep && !(w_en && d_word == ix_word) && !(w_do && w_line == if_line) &&
                            !(df_do && df_line == if_line);

    always @(posedge clk) begin
        if (rst) begin
            z <= {(LB+1){1'b0}};
        end else if (!up) begin
            c_wv[z[LB-1:0]] <= 8'd0;
            z <= z + {{LB{1'b0}}, 1'b1};
        end else begin
            if (w_do)
                c_data[d_word[LB+2:0]] <= (d_data & ~w_bits) | (d_wdata & w_bits);
            if (df_do) begin
                c_data[dx_word[LB+2:0]] <= d_m_rdata;
                c_tag[df_line] <= df_tag;
                c_wv[df_line]  <= (c_tag[df_line] == df_tag ? c_wv[df_line] : 8'd0) | (8'd1 << dx_word[2:0]);
            end
            if (if_do) begin
                c_data[ix_word[LB+2:0]] <= i_m_rdata;
                c_tag[if_line] <= if_tag;
                c_wv[if_line]  <= (c_tag[if_line] == if_tag ? c_wv[if_line] : 8'd0) | (8'd1 << ix_word[2:0]);
            end
            // (Last, so that an answer for that word which arrives in
            // this very cycle, and is older than the write, does not
            // stay. The address is compared, as in the data cache.)
            if (x_en && (c_tag[x_word[LB+2:3]] == x_word[29:LB+3] ||
                         (df_do && dx_word == x_word) || (if_do && ix_word == x_word)))
                c_wv[x_word[LB+2:3]][x_word[2:0]] <= 1'b0;
        end
    end
endmodule

`default_nettype wire
