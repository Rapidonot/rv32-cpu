// soc_timer.v - machine timer and software interrupt, laid out like the
// usual CLINT:
//   0x0000  msip      bit 0: software interrupt request
//   0x4000  mtimecmp  64 bits, low word first; resets to all ones
//   0xbff8  mtime     64 bits, counts clock cycles, writable
// The timer interrupt request is mtime >= mtimecmp.
`default_nettype none

module soc_timer (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,
    input  wire [13:0] addr,        // word offset inside the block (byte offset / 4)
    input  wire [3:0]  wstrb,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,       // combinational
    output wire        exists,      // there is a register at addr
    output wire        irq_software,
    output wire        irq_timer
);
    reg        msip;
    reg [63:0] mtimecmp, mtime;

    wire is_msip  = addr == 14'h0000;
    wire is_cmpl  = addr == 14'h1000;
    wire is_cmph  = addr == 14'h1001;
    wire is_timel = addr == 14'h2ffe;
    wire is_timeh = addr == 14'h2fff;
    assign exists = is_msip || is_cmpl || is_cmph || is_timel || is_timeh;

    assign irq_software = msip;
    assign irq_timer    = mtime >= mtimecmp;

    always @* begin
        rdata = 32'd0;
        if (is_msip)  rdata = {31'd0, msip};
        if (is_cmpl)  rdata = mtimecmp[31:0];
        if (is_cmph)  rdata = mtimecmp[63:32];
        if (is_timel) rdata = mtime[31:0];
        if (is_timeh) rdata = mtime[63:32];
    end

    wire [31:0] mask = {{8{wstrb[3]}}, {8{wstrb[2]}}, {8{wstrb[1]}}, {8{wstrb[0]}}};
    wire [31:0] wnew = (rdata & ~mask) | (wdata & mask);
    wire        wr   = sel && wstrb != 4'd0;

    always @(posedge clk) begin
        if (rst) begin
            msip     <= 1'b0;
            mtimecmp <= 64'hffff_ffff_ffff_ffff;
            mtime    <= 64'd0;
        end else begin
            mtime <= mtime + 64'd1;
            if (wr && is_msip)  msip            <= wnew[0];
            if (wr && is_cmpl)  mtimecmp[31:0]  <= wnew;
            if (wr && is_cmph)  mtimecmp[63:32] <= wnew;
            if (wr && is_timel) mtime[31:0]     <= wnew;
            if (wr && is_timeh) mtime[63:32]    <= wnew;
        end
    end
endmodule

`default_nettype wire
