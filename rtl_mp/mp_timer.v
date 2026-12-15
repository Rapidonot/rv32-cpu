// mp_timer.v - soc/soc_timer.v for N harts, laid out like the usual CLINT:
//   0x0000 + 4*h  msip of hart h      bit 0: software interrupt request
//   0x4000 + 8*h  mtimecmp of hart h  64 bits, low word first; resets to
//                                     all ones
//   0x8000        which harts are the fast cores, a bit each, read only;
//                 only in a system that has two kinds (BIG != 0: roadmap
//                 X11; docs/MP.md, "Fast cores and small cores"), else
//                 nothing is at this address, as before
//   0xbff8        mtime               64 bits, counts clock cycles, writable
// Every hart reads and writes every register: setting another hart's msip
// is the inter-processor interrupt. Hart h's timer request is
// mtime >= mtimecmp of h.
`default_nettype none

module mp_timer #(
    parameter N   = 2,
    // Harts 0 to BIG-1 are the fast cores; 0: one kind. Its default is the
    // build's MP_BIG (rtl_mp/mp_cores.v), so that soc/rv32_soc.v, which
    // the board designs and the January kit are built from, need not
    // change for a machine that exists only in simulation.
`ifdef MP_BIG
    parameter BIG = `MP_BIG
`else
    parameter BIG = 0
`endif
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         sel,
    input  wire [13:0]  addr,       // word offset inside the block
    input  wire [3:0]   wstrb,
    input  wire [31:0]  wdata,
    output reg  [31:0]  rdata,      // combinational
    output wire         exists,     // there is a register at addr
    output wire [N-1:0] irq_software,
    output wire [N-1:0] irq_timer
);
    reg [N-1:0]    msip;
    reg [64*N-1:0] mtimecmp;
    reg [63:0]     mtime;

    localparam [13:0] NV = N;
    wire is_timel = addr == 14'h2ffe;
    wire is_timeh = addr == 14'h2fff;
    // Which hart's register: msip at word h, mtimecmp at words 0x1000 + 2*h
    // and + 1.
    wire [13:0] cmp_off = addr - 14'h1000;
    wire        in_msip = addr < NV;
    wire        in_cmp  = addr >= 14'h1000 && cmp_off < (NV << 1);
    wire        is_kinds = BIG != 0 && addr == 14'h2000;
    assign exists = in_msip || in_cmp || is_timel || is_timeh || is_kinds;
    // (BIG bits of ones; BIG <= N <= 8.)
    wire [31:0] kinds = (32'd1 << BIG) - 32'd1;

    assign irq_software = msip;

    wire [31:0] mask = {{8{wstrb[3]}}, {8{wstrb[2]}}, {8{wstrb[1]}}, {8{wstrb[0]}}};
    wire [31:0] wnew = (rdata & ~mask) | (wdata & mask);
    wire        wr   = sel && wstrb != 4'd0;

    // What each hart's registers give to a read (zero if it is not theirs).
    wire [32*N-1:0] hart_rdata;
    integer k;
    always @* begin
        rdata = 32'd0;
        for (k = 0; k < N; k = k + 1)
            rdata = rdata | hart_rdata[32*k +: 32];
        if (is_timel) rdata = mtime[31:0];
        if (is_timeh) rdata = mtime[63:32];
        if (is_kinds) rdata = kinds;
    end

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : hart
            localparam [13:0] A_MSIP = g;
            localparam [13:0] A_CMPL = 14'h1000 + 2 * g;
            localparam [13:0] A_CMPH = 14'h1001 + 2 * g;
            wire is_msip = addr == A_MSIP;
            wire is_cmpl = addr == A_CMPL;
            wire is_cmph = addr == A_CMPH;
            assign hart_rdata[32*g +: 32] = is_msip ? {31'd0, msip[g]} :
                                            is_cmpl ? mtimecmp[64*g +: 32] :
                                            is_cmph ? mtimecmp[64*g + 32 +: 32] : 32'd0;
            assign irq_timer[g] = mtime >= mtimecmp[64*g +: 64];
            always @(posedge clk) begin
                if (rst) begin
                    msip[g]              <= 1'b0;
                    mtimecmp[64*g +: 64] <= 64'hffff_ffff_ffff_ffff;
                end else if (wr) begin
                    if (is_msip) msip[g]                   <= wnew[0];
                    if (is_cmpl) mtimecmp[64*g +: 32]      <= wnew;
                    if (is_cmph) mtimecmp[64*g + 32 +: 32] <= wnew;
                end
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst)
            mtime <= 64'd0;
        else begin
            mtime <= mtime + 64'd1;
            if (wr && is_timel) mtime[31:0]  <= wnew;
            if (wr && is_timeh) mtime[63:32] <= wnew;
        end
    end
endmodule

`default_nettype wire
