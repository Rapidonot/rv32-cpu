// rv32_pmp.v - physical memory protection: the pmpcfg/pmpaddr registers and
// the checks on instruction fetches and data accesses.
//
// ENTRIES entries are implemented (0 to 16); the rest read as zero. The
// granularity is four bytes (G = 0), so TOR, NA4 and NAPOT are all available
// and every region is a whole number of words.
//
// In machine mode an entry restricts an access only if it is locked (L).
// The lowest-numbered entry that matches the word decides: if it is locked
// and lacks the permission, the access is denied; an unlocked entry, or no
// match at all, allows it. In supervisor and user mode (f_mmode, d_mmode = 0)
// every entry applies and an access that matches none is denied.
//
// Both buses access one word per request, and a region never covers part of
// a word, so a check per request is exact. A load or store that spans two
// words is checked as the two requests it is made as; the privileged spec
// allows a misaligned access to be decomposed like that.
`default_nettype none

module rv32_pmp #(
    parameter ENTRIES = 4
) (
    input  wire        clk,
    input  wire        rst,

    // The CSR instruction that is committing (pmpcfg0-3: 0x3a0-0x3a3,
    // pmpaddr0-15: 0x3b0-0x3bf; rdata is 0 for any other address).
    input  wire [11:0] csr_addr,
    output reg  [31:0] csr_rdata,
    input  wire        csr_wen,
    input  wire [31:0] csr_wdata,

    // Would a fetch of this word be denied?
    input  wire [29:0] f_word,
    input  wire        f_mmode,
    output wire        f_deny,
    // Would a load (d_write = 0) or store (1) of this word be denied?
    input  wire [29:0] d_word,
    input  wire        d_write,
    input  wire        d_mmode,
    output wire        d_deny,
    // Would a read of this word by the page-table walker be denied? (It
    // reads as supervisor mode does.)
    input  wire [29:0] w_word,
    output wire        w_deny
);
    localparam [1:0] A_TOR = 2'd1;

    // All sixteen entries side by side; entry 16 is a zero that stands for
    // "the entry after the last one".
    wire [8*17-1:0]  cfg_all;
    wire [32*16-1:0] addr_all;
    assign cfg_all[8*16 +: 8] = 8'd0;

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : entry
            if (i < ENTRIES) begin : impl
                reg  [7:0]  cfg;
                reg  [31:0] addr;
                // This entry's byte of the pmpcfg register: L, A, X, W, R.
                wire        w_l      = csr_wdata[8*(i%4)+7];
                wire [1:0]  w_a      = csr_wdata[8*(i%4)+3 +: 2];
                wire        w_x      = csr_wdata[8*(i%4)+2];
                wire        w_w      = csr_wdata[8*(i%4)+1];
                wire        w_r      = csr_wdata[8*(i%4)];
                wire        cfg_sel  = csr_wen && csr_addr == 12'h3a0 + i/4;
                wire        addr_sel = csr_wen && csr_addr == 12'h3b0 + i;
                // A locked entry cannot be changed until reset. Locking a
                // TOR entry also locks the address below it, its lower bound.
                wire        next_tor_locked = cfg_all[8*(i+1)+7] && cfg_all[8*(i+1)+3 +: 2] == A_TOR;
                always @(posedge clk) begin
                    if (rst) begin
                        cfg  <= 8'd0;
                        addr <= 32'd0;
                    end else begin
                        // Bits 6:5 are zero. W without R is reserved: W is
                        // then dropped.
                        if (cfg_sel && !cfg[7])
                            cfg <= {w_l, 2'b00, w_a, w_x, w_w & w_r, w_r};
                        if (addr_sel && !cfg[7] && !next_tor_locked)
                            addr <= csr_wdata;
                    end
                end
                assign cfg_all[8*i +: 8]   = cfg;
                assign addr_all[32*i +: 32] = addr;
            end else begin : absent
                assign cfg_all[8*i +: 8]   = 8'd0;
                assign addr_all[32*i +: 32] = 32'd0;
            end
        end
    endgenerate

    always @* begin
        if (csr_addr[11:2] == 10'b0011_1010_00)
            csr_rdata = cfg_all[32*csr_addr[1:0] +: 32];
        else if (csr_addr[11:4] == 8'h3b)
            csr_rdata = addr_all[32*csr_addr[3:0] +: 32];
        else
            csr_rdata = 32'd0;
    end

    // Permission needed, as in the cfg byte: bit 2 = X, 1 = W, 0 = R.
    rv32_pmp_match #(.ENTRIES(ENTRIES)) match_f (
        .word(f_word), .need(3'b100), .mmode(f_mmode),
        .cfg_all(cfg_all[8*16-1:0]), .addr_all(addr_all), .deny(f_deny)
    );
    rv32_pmp_match #(.ENTRIES(ENTRIES)) match_d (
        .word(d_word), .need(d_write ? 3'b010 : 3'b001), .mmode(d_mmode),
        .cfg_all(cfg_all[8*16-1:0]), .addr_all(addr_all), .deny(d_deny)
    );
    rv32_pmp_match #(.ENTRIES(ENTRIES)) match_w (
        .word(w_word), .need(3'b001), .mmode(1'b0),
        .cfg_all(cfg_all[8*16-1:0]), .addr_all(addr_all), .deny(w_deny)
    );
endmodule

`default_nettype wire
