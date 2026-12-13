// mp_bus.v - several cores on one data bus (docs/MP.md).
//
// N cores (rtl/rv32_core.v) each bring their data bus and their mp_* ports;
// below is one bus of the same protocol, for the memory and the devices
// they share. One request is accepted per cycle, so the accesses of all the
// cores are in one order, the order in which the bus accepted them, and
// that order is what the cores' atomic instructions are atomic in:
//
//  - Lock. A core executing LR, SC or an AMO asks for the lock
//    (lock_req) and makes no request of that instruction before it has it
//    (lock_grant). While a core holds the lock only its requests are
//    accepted. The lock is registered: it is given in the cycle after it
//    is asked for at the earliest, and it is taken away, and may be given
//    to another, when the holder stops asking.
//  - Snoop. In the cycle a core's write is accepted every other core is
//    shown the word written (snoop_valid, snoop_word) and ends its
//    reservation if that is the word reserved. Because SC tests the
//    reservation only while it holds the lock, no write of another core
//    can be accepted between that test and SC's own write.
//
// Among the cores that may be served the choice goes round: the one after
// the core served last comes first, so no core waits for ever behind
// another that asks in every cycle. Only requests served without the lock
// take a turn. (Until the thirty-ninth run those under the lock did too,
// and with four cores one could wait for ever: two cores trying in a loop
// to take a software lock with AMOSWAP hand the bus lock to each other, the
// one cycle between two holders is the only one in which a plain request
// is served, and after either of them the round began again at a third
// core that reads in a loop, never at the fourth, the one holding the
// software lock and trying to store. sw/mpsoc found it; tests/mp/starve.S
// is that case.) `mask` (all ones in a design) lets a
// testbench keep cores off the bus in a cycle, to vary the interleaving.
//
// The bus below has at most one answer outstanding (a request is accepted
// only when it has none left to give, or is giving it in that cycle), as
// rtl/rv32_core.v expects of its own bus; the answer goes to the core whose
// request it was.
`default_nettype none

module mp_bus #(
    parameter N = 2
) (
    input  wire            clk,
    input  wire            rst,

    // The cores' data buses, core i in bit i (or bits 32*i +: 32, ...).
    input  wire [N-1:0]    c_req_valid,
    output wire [N-1:0]    c_req_ready,
    input  wire [32*N-1:0] c_req_addr,
    input  wire [32*N-1:0] c_req_wdata,
    input  wire [4*N-1:0]  c_req_wstrb,
    output wire [N-1:0]    c_rsp_valid,
    output wire [N-1:0]    c_rsp_err,
    output wire [32*N-1:0] c_rsp_rdata,
    input  wire [N-1:0]    c_lock_req,
    output wire [N-1:0]    c_lock_grant,
    output wire [N-1:0]    c_snoop_valid,
    output wire [30*N-1:0] c_snoop_word,

    input  wire [N-1:0]    mask,

    // The shared bus.
    output wire            m_req_valid,
    input  wire            m_req_ready,
    output wire [31:0]     m_req_addr,
    output wire [31:0]     m_req_wdata,
    output wire [3:0]      m_req_wstrb,
    output wire [N-1:0]    m_req_core,      // one-hot: whose request this is
    input  wire            m_rsp_valid,
    input  wire            m_rsp_err,
    input  wire [31:0]     m_rsp_rdata
);
    localparam [N-1:0]   ONE  = 1;
    localparam [2*N-1:0] ONE2 = 1;
    reg  [N-1:0] last;          // one-hot: the core served last
    reg  [N-1:0] lock;          // one-hot: the core that holds the lock, or 0
    reg  [N-1:0] owner;         // one-hot: the core the outstanding answer is for

    // First set bit of `req` after the position of `from` (one-hot), going
    // round: the doubled vector puts the positions after `from` first.
    function [N-1:0] next_after;
        input [N-1:0] req;
        input [N-1:0] from;
        reg   [2*N-1:0] dbl, above, pick;
        begin
            dbl   = {req, req};
            // every position strictly above `from` in the doubled vector,
            // up to and including `from` one round later
            above = dbl & ~({{N{1'b0}}, from} | ({{N{1'b0}}, from} - ONE2));
            pick  = above & (~above + ONE2);    // its lowest set bit
            next_after = pick[N-1:0] | pick[2*N-1:N];
        end
    endfunction

    // The lock is in force while its holder still asks for it.
    wire [N-1:0] locked   = lock & c_lock_req;
    wire         any_lock = |locked;
    wire [N-1:0] may      = (any_lock ? locked : {N{1'b1}}) & mask;
    wire [N-1:0] grant    = next_after(c_req_valid & may, last);
    wire         fire     = m_req_valid && m_req_ready;
    // A request served under the lock does not count as a turn in the
    // round (the header says why).
    wire         turn     = fire && !any_lock;
    // Kept while the holder asks; otherwise to the next that asks.
    wire [N-1:0] lock_next = next_after(c_lock_req, lock == {N{1'b0}} ? last : lock);

    assign m_req_valid  = |grant;
    assign m_req_core   = grant;
    assign c_req_ready  = grant & {N{m_req_ready}};
    assign c_lock_grant = locked;
    assign c_rsp_valid  = owner & {N{m_rsp_valid}};
    assign c_rsp_err    = {N{m_rsp_err}};

    reg [31:0] sel_addr, sel_wdata;
    reg [3:0]  sel_wstrb;
    integer    k;
    always @* begin
        sel_addr  = 32'd0;
        sel_wdata = 32'd0;
        sel_wstrb = 4'd0;
        for (k = 0; k < N; k = k + 1)
            if (grant[k]) begin
                sel_addr  = c_req_addr[32*k +: 32];
                sel_wdata = c_req_wdata[32*k +: 32];
                sel_wstrb = c_req_wstrb[4*k +: 4];
            end
    end
    assign m_req_addr  = sel_addr;
    assign m_req_wdata = sel_wdata;
    assign m_req_wstrb = sel_wstrb;

    wire wr_fire = fire && m_req_wstrb != 4'd0;
    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : per_core
            assign c_rsp_rdata[32*g +: 32]   = m_rsp_rdata;
            assign c_snoop_valid[g]          = wr_fire && !grant[g];
            assign c_snoop_word[30*g +: 30]  = m_req_addr[31:2];
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            last  <= ONE;
            lock  <= {N{1'b0}};
            owner <= {N{1'b0}};
        end else begin
            if (fire)
                owner <= grant;
            if (turn)
                last <= grant;
            if (!any_lock)
                lock <= lock_next;
        end
    end
endmodule
