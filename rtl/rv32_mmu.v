// rv32_mmu.v - Sv32 address translation: a translation lookaside buffer and
// the page-table walker that fills it. Only instantiated when the core is
// built with SUPERVISOR = 1.
//
// The TLB holds ENTRIES translations, each for a 4 KiB page or a 4 MiB
// megapage, with the permission bits of its page-table entry. Both the fetch
// address and the data address are looked up in it combinationally, every
// cycle; the core decides from the entry's bits whether the access is
// allowed. There are no address-space identifiers: SFENCE.VMA and a write to
// satp (`flush`) empty the whole buffer.
//
// On a miss the core asks for a walk (d_walk for the data address, f_walk
// for the fetch address; data first, because that instruction is older).
// The walker reads the page table through the core's data bus, one or two
// words, and either writes the translation into the TLB - the requester
// then finds it there - or reports a fault for one cycle (`fault`):
//   fault_page  a page fault: the entry is not valid, is a pointer at the
//               last level or has a pointer's reserved bits set, or is a
//               megapage that is not aligned;
//   otherwise   an access fault: the entry itself could not be read (bus
//               error, PMP, or an address beyond 4 GiB).
// Whether the access the walk was for is allowed by the entry is not the
// walker's business; a translation without permission is cached like any
// other.
//
// The walker never writes. An entry whose A bit is clear, or whose D bit is
// clear when a store wants it, is a page fault raised by the core, and
// software sets the bit (the privileged manual allows either scheme).
//
// `kill`: something committed that may change what a walk would find, or
// who asked for it (a trap, a return, a CSR write, SFENCE.VMA). A walk in
// progress finishes the bus request it has made, if any, and is then
// dropped: nothing is written and nothing reported.
`default_nettype none

module rv32_mmu #(
    parameter ENTRIES = 16
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        flush,           // forget every translation
    input  wire        kill,            // drop the walk in progress
    input  wire [21:0] satp_ppn,        // page number of the root page table

    // Lookups. `hit`: the page is in the buffer; then ppn is its physical
    // page number (22 bits: physical addresses have 34) and pte the low
    // eight bits of its page-table entry, D A G U X W R V.
    input  wire [19:0] f_vpn,
    output wire        f_hit,
    output wire [21:0] f_ppn,
    output wire [7:0]  f_pte,
    input  wire [19:0] d_vpn,
    output wire        d_hit,
    output wire [21:0] d_ppn,
    output wire [7:0]  d_pte,

    // Walk requests, held until the lookup hits or a fault is reported.
    input  wire        f_walk,
    input  wire        d_walk,

    // A walk ended without a translation (one cycle).
    output wire        fault,
    output wire        fault_data,      // it was for the data address
    output wire        fault_page,      // page fault (else access fault)
    output wire [19:0] fault_vpn,

    // The walker's reads. The core puts them on the data bus when it is
    // free (`req_ready`: accepted in this cycle) and passes the response on.
    output wire        busy,            // a walk is in progress
    output wire        req_valid,
    output wire [31:0] req_addr,
    input  wire        req_ready,
    input  wire        rsp_valid,
    input  wire        rsp_err,
    // (Bits 9:8 of an entry are for software.)
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] rsp_rdata,
    /* verilator lint_on UNUSEDSIGNAL */
    // PMP: may supervisor mode read the word the walker is about to request?
    output wire [29:0] pmp_word,
    input  wire        pmp_deny
);
    // ------------------------------------------------------------- the TLB
    reg  [ENTRIES-1:0] valid;
    reg  [ENTRIES-1:0] mega;            // a 4 MiB page: vpn[9:0] is not compared
    reg  [19:0]        tag  [0:ENTRIES-1];
    reg  [21:0]        ppn  [0:ENTRIES-1];
    reg  [7:0]         bits [0:ENTRIES-1];
    reg  [$clog2(ENTRIES)-1:0] next;    // the entry the next walk replaces

    // One lookup. Software must not leave two entries for one address in
    // the buffer (it flushes after changing the page table); if it did,
    // the highest-numbered one is used.
    reg         f_hit_r, d_hit_r;
    reg  [21:0] f_ppn_r, d_ppn_r;
    reg  [7:0]  f_pte_r, d_pte_r;
    integer k;
    always @* begin
        f_hit_r = 1'b0; f_ppn_r = 22'd0; f_pte_r = 8'd0;
        d_hit_r = 1'b0; d_ppn_r = 22'd0; d_pte_r = 8'd0;
        for (k = 0; k < ENTRIES; k = k + 1) begin
            if (valid[k] && tag[k][19:10] == f_vpn[19:10] && (mega[k] || tag[k][9:0] == f_vpn[9:0])) begin
                f_hit_r = 1'b1;
                // In a megapage the low ten bits of the page number are the
                // address's own.
                f_ppn_r = mega[k] ? {ppn[k][21:10], f_vpn[9:0]} : ppn[k];
                f_pte_r = bits[k];
            end
            if (valid[k] && tag[k][19:10] == d_vpn[19:10] && (mega[k] || tag[k][9:0] == d_vpn[9:0])) begin
                d_hit_r = 1'b1;
                d_ppn_r = mega[k] ? {ppn[k][21:10], d_vpn[9:0]} : ppn[k];
                d_pte_r = bits[k];
            end
        end
    end
    assign f_hit = f_hit_r;
    assign f_ppn = f_ppn_r;
    assign f_pte = f_pte_r;
    assign d_hit = d_hit_r;
    assign d_ppn = d_ppn_r;
    assign d_pte = d_pte_r;

    // ---------------------------------------------------------- the walker
    localparam [1:0] IDLE = 2'd0,
                     REQ  = 2'd1,       // about to read an entry
                     WAIT = 2'd2,       // the read is on the bus
                     FAIL = 2'd3;       // reporting a fault
    reg [1:0]  state;
    reg        w_data;                  // the walk is for the data address
    reg [19:0] w_vpn;
    reg        w_level;                 // 1: reading the root table, 0: the second level
    reg [21:0] w_table;                 // page number of the table being read
    reg        w_page;                  // FAIL: it is a page fault
    reg        w_dead;                  // killed: finish the bus request, then drop
    reg        w_held;                  // the request was offered and not yet accepted

    // The entry's address: 34 bits, of which the bus has 32.
    wire [9:0]  w_index   = w_level ? w_vpn[19:10] : w_vpn[9:0];
    wire        w_beyond  = w_table[21:20] != 2'b00;
    wire        w_refused = w_beyond || pmp_deny;
    wire        dead      = w_dead || kill;

    assign pmp_word  = {w_table[19:0], w_index};
    assign req_addr  = {w_table[19:0], w_index, 2'b00};
    // A request that was offered stays until it is accepted, killed or not.
    assign req_valid = state == REQ && !w_refused && (!dead || w_held);
    assign busy      = state != IDLE;

    assign fault      = state == FAIL && !dead;
    assign fault_data = w_data;
    assign fault_page = w_page;
    assign fault_vpn  = w_vpn;

    // The entry just read.
    wire        e_v = rsp_rdata[0], e_r = rsp_rdata[1], e_w = rsp_rdata[2], e_x = rsp_rdata[3];
    wire        e_leaf    = e_r || e_x;
    wire        e_invalid = !e_v || (!e_r && e_w);
    // A pointer may not have D, A or U set, and there is no third level.
    wire        e_bad_ptr = !e_leaf && (!w_level || rsp_rdata[4] || rsp_rdata[6] || rsp_rdata[7]);
    // A megapage's low ten page-number bits must be zero.
    wire        e_bad_mega = e_leaf && w_level && rsp_rdata[19:10] != 10'd0;

    always @(posedge clk) begin
        if (rst) begin
            state  <= IDLE;
            valid  <= {ENTRIES{1'b0}};
            next   <= 0;
            w_dead <= 1'b0;
            w_held <= 1'b0;
        end else begin
            if (flush)
                valid <= {ENTRIES{1'b0}};
            w_held <= req_valid && !req_ready;

            case (state)
                IDLE: begin
                    w_dead <= 1'b0;
                    if (!kill && (d_walk || f_walk)) begin
                        state   <= REQ;
                        w_data  <= d_walk;
                        w_vpn   <= d_walk ? d_vpn : f_vpn;
                        w_level <= 1'b1;
                        w_table <= satp_ppn;
                    end
                end
                REQ: begin
                    if (kill)
                        w_dead <= 1'b1;
                    if (dead && !w_held) begin
                        state <= IDLE;
                    end else if (w_refused) begin
                        state  <= FAIL;
                        w_page <= 1'b0;
                    end else if (req_ready) begin
                        state <= WAIT;
                    end
                end
                WAIT: begin
                    if (kill)
                        w_dead <= 1'b1;
                    if (rsp_valid) begin
                        if (dead) begin
                            state <= IDLE;
                        end else if (rsp_err) begin
                            state  <= FAIL;
                            w_page <= 1'b0;
                        end else if (e_invalid || e_bad_ptr || e_bad_mega) begin
                            state  <= FAIL;
                            w_page <= 1'b1;
                        end else if (e_leaf) begin
                            state       <= IDLE;
                            valid[next] <= 1'b1;
                            mega[next]  <= w_level;
                            tag[next]   <= w_vpn;
                            ppn[next]   <= rsp_rdata[31:10];
                            bits[next]  <= rsp_rdata[7:0];
                            next        <= next + 1'b1;
                        end else begin
                            state   <= REQ;
                            w_level <= 1'b0;
                            w_table <= rsp_rdata[31:10];
                        end
                    end
                end
                default: begin          // FAIL: reported in this cycle (unless killed)
                    state <= IDLE;
                end
            endcase
        end
    end
endmodule

`default_nettype wire
