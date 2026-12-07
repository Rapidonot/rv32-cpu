// rv32_pmp_match.v - does PMP deny an access to a word?
//
// `word` is a byte address divided by four, the unit pmpaddr registers use
// (they hold address bits 33:2; this core's addresses have 32 bits). `need`
// is the permission the access needs, as a bit of the cfg byte (X, W, R).
// The lowest-numbered entry that matches decides; in machine mode it denies
// only if it is locked and lacks the permission. Below machine mode
// (`mmode` = 0) every entry applies its permissions, locked or not, and a
// word that no entry matches is denied (unless there are no entries at all).
`default_nettype none

module rv32_pmp_match #(
    parameter ENTRIES = 4
) (
    input  wire [29:0]      word,
    input  wire [2:0]       need,
    input  wire             mmode,
    // Entries from ENTRIES up are constant zero and not looked at; so are
    // bits 6:5 of every cfg byte.
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [8*16-1:0]  cfg_all,
    input  wire [32*16-1:0] addr_all,
    /* verilator lint_on UNUSEDSIGNAL */
    output reg              deny
);
    wire [31:0] a = {2'b00, word};
    wire [15:0] match;

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : entry
            if (i < ENTRIES) begin : impl
                wire [1:0]  mode = cfg_all[8*i+3 +: 2];
                wire [31:0] pa   = addr_all[32*i +: 32];
                // TOR: from the previous entry's address (0 for entry 0) up
                // to, not including, this one's.
                wire        m_tor;
                if (i == 0) begin : first
                    assign m_tor = a < pa;
                end else begin : later
                    assign m_tor = a >= addr_all[32*(i-1) +: 32] && a < pa;
                end
                // NA4: exactly this word.
                wire        m_na4 = a == pa;
                // NAPOT: the trailing ones of pmpaddr, and the zero above
                // them, are "don't care" bits of the word address.
                wire [31:0] dontcare = pa ^ (pa + 32'd1);
                wire        m_napot  = ((a ^ pa) & ~dontcare) == 32'd0;
                assign match[i] = (mode == 2'd1) ? m_tor :
                                  (mode == 2'd2) ? m_na4 :
                                  (mode == 2'd3) ? m_napot : 1'b0;
            end else begin : absent
                assign match[i] = 1'b0;
            end
        end
    endgenerate

    // The lowest-numbered match wins: go down so that it is assigned last.
    integer k;
    always @* begin
        deny = (ENTRIES != 0) && !mmode;
        for (k = 15; k >= 0; k = k - 1) begin
            if (match[k])
                deny = cfg_all[8*k+7] && (cfg_all[8*k +: 3] & need) == 3'd0;
            if (match[k] && !mmode)
                deny = (cfg_all[8*k +: 3] & need) == 3'd0;
        end
    end
endmodule

`default_nettype wire
