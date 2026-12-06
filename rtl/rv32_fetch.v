// rv32_fetch.v - instruction fetch: issues requests on the instruction bus
// and hands (pc, instruction) pairs to the decode stage in program order.
//
// Bus protocol (the same on the data bus, see docs/ARCHITECTURE.md):
//   request  : req_valid/req_ready handshake transfers the address.
//   response : rsp_valid for one cycle, at least one cycle after the request
//              was accepted, carries rdata and rsp_err.
// A new request may be accepted in the cycle the previous response arrives,
// which is what lets a synchronous-read block RAM deliver one instruction per
// cycle. At most one request is outstanding at any time.
//
// Responses that decode cannot take yet (it is stalled) go into a two-entry
// buffer. A request is only issued when its response is certain to have
// somewhere to go, so nothing is ever dropped and no request is repeated.
//
// `flush` (a taken branch, jump, FENCE.I) discards everything fetched but not
// yet consumed, including a response still on its way, and restarts at
// `flush_pc` in the same cycle when the bus allows it.
`default_nettype none

module rv32_fetch #(
    parameter [31:0] RESET_PC = 32'h8000_0000
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        flush,
    input  wire [31:0] flush_pc,
    input  wire        halt,        // stop issuing requests

    output wire        req_valid,
    input  wire        req_ready,
    output wire [31:0] req_addr,
    input  wire        rsp_valid,
    input  wire        rsp_err,
    input  wire [31:0] rsp_rdata,

    output wire        out_valid,
    input  wire        out_ready,   // decode consumes the instruction this cycle
    output wire [31:0] out_pc,
    output wire [31:0] out_insn,
    output wire        out_err      // the fetch itself failed (bus error)
);
    reg [31:0] fetch_pc;        // next address to request
    reg        pending;         // a request is waiting for its response
    reg        pending_kill;    // ... which must be thrown away (flushed)
    reg [31:0] pending_pc;

    reg [1:0]  count;           // instructions held in the buffer (0..2)
    reg [31:0] buf_pc   [0:1];
    reg [31:0] buf_insn [0:1];
    reg [1:0]  buf_err;

    // A response for the current path arrives this cycle.
    wire arriving = pending && rsp_valid && !pending_kill;

    // Decode sees the oldest buffered instruction, or the arriving response
    // directly when the buffer is empty (the common, unstalled case).
    assign out_valid = !flush && (count != 2'd0 || arriving);
    assign out_pc    = (count != 2'd0) ? buf_pc[0]   : pending_pc;
    assign out_insn  = (count != 2'd0) ? buf_insn[0] : rsp_rdata;
    assign out_err   = (count != 2'd0) ? buf_err[0]  : rsp_err;

    wire consume = out_valid && out_ready;

    // Buffer occupancy after this cycle if no flush happens.
    wire [1:0] count_next = count + {1'b0, arriving} - {1'b0, consume};

    // The response to a request issued now needs a free buffer slot in case
    // decode is stalled when it arrives: allow at most one entry to remain.
    wire room = flush || (count_next <= 2'd1);
    wire idle = !pending || rsp_valid;      // one outstanding request at a time

    assign req_valid = !rst && !halt && room && idle;
    assign req_addr  = flush ? flush_pc : fetch_pc;

    wire req_fire = req_valid && req_ready;

    always @(posedge clk) begin
        if (rst) begin
            fetch_pc     <= RESET_PC;
            pending      <= 1'b0;
            pending_kill <= 1'b0;
            count        <= 2'd0;
        end else begin
            // ---- request side
            if (req_fire) begin
                pending      <= 1'b1;
                pending_kill <= 1'b0;
                pending_pc   <= req_addr;
                fetch_pc     <= req_addr + 32'd4;
            end else begin
                if (rsp_valid) begin
                    pending      <= 1'b0;
                    pending_kill <= 1'b0;
                end else if (flush && pending) begin
                    pending_kill <= 1'b1;
                end
                if (flush)
                    fetch_pc <= flush_pc;
            end

            // ---- buffer
            if (flush) begin
                count <= 2'd0;
            end else begin
                count <= count_next;
                if (consume && count != 2'd0) begin
                    // Shift out the oldest entry.
                    buf_pc[0]   <= buf_pc[1];
                    buf_insn[0] <= buf_insn[1];
                    buf_err[0]  <= buf_err[1];
                end
                if (arriving && !(consume && count == 2'd0)) begin
                    // Store the response behind whatever stays buffered.
                    if (count_next == 2'd1) begin
                        buf_pc[0]   <= pending_pc;
                        buf_insn[0] <= rsp_rdata;
                        buf_err[0]  <= rsp_err;
                    end else begin
                        buf_pc[1]   <= pending_pc;
                        buf_insn[1] <= rsp_rdata;
                        buf_err[1]  <= rsp_err;
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
