// rv32_fetch.v - instruction fetch: issues requests on the instruction bus
// and hands (pc, instruction) pairs to the decode stage in program order.
//
// Bus protocol (the same on the data bus, see docs/ARCHITECTURE.md):
//   request  : req_valid/req_ready handshake transfers the address.
//   response : rsp_valid for one cycle, at least one cycle after the request
//              was accepted, carries rdata and rsp_err.
// A new request may be accepted in the cycle the previous response arrives,
// which is what lets a synchronous-read block RAM deliver one instruction per
// cycle. At most one request is outstanding at any time. Requests are always
// for whole, aligned words, in ascending order from the last flush target.
//
// With the C extension an instruction is 16 or 32 bits long and starts at
// any even address, so a 32-bit instruction may lie across two words. The
// words fetched are therefore kept as 16-bit parcels: up to four of them
// in a buffer, and the word arriving on the bus counts as two more behind
// those. The instruction handed to decode is the oldest parcel if its two
// low bits say it is a compressed instruction, and the oldest two otherwise.
// After a flush to an address that is 2 mod 4, the lower half of the first
// word is thrown away.
//
// A request is only issued when its response is certain to have somewhere
// to go, so nothing is ever dropped and no request is repeated.
//
// `flush` (a taken branch, jump, trap, FENCE.I) discards everything fetched
// but not yet consumed, including a response still on its way, and restarts
// at `flush_pc` in the same cycle when the bus allows it.
//
// Errors: each parcel remembers whether its word could not be fetched
// (rsp_err). An instruction is reported as failed (out_err) if any parcel
// of it is; out_err2 says that the first parcel was fine and the failure is
// in the second (the instruction lies across a word boundary).
`default_nettype none

module rv32_fetch #(
    parameter [31:0] RESET_PC = 32'h8000_0000,
    parameter        RVC = 1    // 0: every instruction is 32 bits and word-aligned
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        flush,
    // Bit 0 of a jump target is always zero and is not looked at.
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] flush_pc,
    /* verilator lint_on UNUSEDSIGNAL */

    // The instruction handed to decode in this cycle is a jump predicted
    // taken: once it has been consumed, continue at redirect_pc. Unlike a
    // flush this keeps the instruction itself; only what was fetched behind
    // it is discarded. Ignored in a cycle in which nothing is consumed.
    input  wire        redirect,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0] redirect_pc,
    /* verilator lint_on UNUSEDSIGNAL */

    output wire        req_valid,
    input  wire        req_ready,
    output wire [31:0] req_addr,
    input  wire        rsp_valid,
    input  wire        rsp_err,
    input  wire [31:0] rsp_rdata,
    output wire [29:0] rsp_word,    // word address the response awaited is for

    output wire        out_valid,
    input  wire        out_ready,   // decode consumes the instruction this cycle
    output wire [31:0] out_pc,
    output wire [31:0] out_insn,    // bits 31:16 are rubbish if it is compressed
    output wire        out_err,     // the fetch itself failed (bus error)
    output wire        out_err2     // ... in the second parcel only
);
    reg [29:0] fetch_word;      // next word to request
    reg        fetch_skip;      // ... of which only the upper half is wanted
    reg        pending;         // a request is waiting for its response
    reg        pending_kill;    // ... which must be thrown away (flushed)
    reg        pending_skip;    // ... or its lower half
    reg [29:0] pending_word;

    reg [2:0]  count;           // parcels held in the buffer (0..4)
    reg [16:0] parcel [0:3];    // {error, 16 bits}, oldest first
    reg [30:0] head_pc;         // pc[31:1] of the oldest parcel

    assign rsp_word = pending_word;

    // A response for the current path arrives this cycle, with one or two
    // parcels in it.
    wire        arriving = pending && rsp_valid && !pending_kill;
    wire [16:0] in_hi    = {rsp_err, rsp_rdata[31:16]};
    wire [16:0] in_0     = pending_skip ? in_hi : {rsp_err, rsp_rdata[15:0]};
    wire [2:0]  in_n     = !arriving ? 3'd0 : pending_skip ? 3'd1 : 3'd2;

    // q0..q5: the buffered parcels followed by the arriving ones. (Those
    // beyond `total` hold nothing meaningful.)
    wire [2:0]  total = count + in_n;
    wire [16:0] q0 = (count == 3'd0) ? in_0  : parcel[0];
    wire [16:0] q1 = (count == 3'd0) ? in_hi : (count == 3'd1) ? in_0 : parcel[1];
    wire [16:0] q2 = (count <= 3'd1) ? in_hi : (count == 3'd2) ? in_0 : parcel[2];
    wire [16:0] q3 = (count <= 3'd2) ? in_hi : (count == 3'd3) ? in_0 : parcel[3];
    wire [16:0] q4 = (count <= 3'd3) ? in_hi : in_0;
    wire [16:0] q5 = in_hi;

    // The oldest instruction. One whose first parcel could not be fetched is
    // handed over at once, as a failure: what follows it does not matter.
    wire        is_c  = (RVC != 0) && q0[1:0] != 2'b11;
    wire [2:0]  need  = (is_c || q0[16]) ? 3'd1 : 3'd2;
    assign out_valid = !flush && total != 3'd0 && total >= need;
    assign out_pc    = {head_pc, 1'b0};
    assign out_insn  = {q1[15:0], q0[15:0]};
    assign out_err   = q0[16] || (!is_c && q1[16]);
    assign out_err2  = !q0[16];

    wire       consume    = out_valid && out_ready;
    wire [2:0] used       = consume ? need : 3'd0;
    // Buffer occupancy after this cycle if no flush happens.
    wire [2:0] count_next = total - used;

    // The response to a request issued now brings two parcels, and decode
    // may be stalled when it arrives: there must be room for both.
    // Restart: by a flush, or behind a jump predicted taken that decode
    // takes in this cycle. Either way everything still in the buffer or on
    // its way is dropped and fetching continues at restart_pc.
    wire        restart    = flush || (redirect && consume);
    wire [31:1] restart_pc = flush ? flush_pc[31:1] : redirect_pc[31:1];

    wire room = restart || (count_next <= 3'd2);
    wire idle = !pending || rsp_valid;      // one outstanding request at a time

    assign req_valid = !rst && room && idle;
    assign req_addr  = restart ? {restart_pc[31:2], 2'b00} : {fetch_word, 2'b00};

    wire req_fire  = req_valid && req_ready;
    wire flush_odd = (RVC != 0) && restart_pc[1];

    always @(posedge clk) begin
        if (rst) begin
            fetch_word   <= RESET_PC[31:2];
            fetch_skip   <= 1'b0;
            pending      <= 1'b0;
            pending_kill <= 1'b0;
            count        <= 3'd0;
            head_pc      <= RESET_PC[31:1];
        end else begin
            // ---- request side
            if (req_fire) begin
                pending      <= 1'b1;
                pending_kill <= 1'b0;
                pending_word <= req_addr[31:2];
                pending_skip <= restart ? flush_odd : fetch_skip;
                fetch_word   <= req_addr[31:2] + 30'd1;
                fetch_skip   <= 1'b0;
            end else begin
                if (rsp_valid) begin
                    pending      <= 1'b0;
                    pending_kill <= 1'b0;
                end else if (restart && pending) begin
                    pending_kill <= 1'b1;
                end
                if (restart) begin
                    fetch_word <= restart_pc[31:2];
                    fetch_skip <= flush_odd;
                end
            end

            // ---- parcels
            if (restart) begin
                count   <= 3'd0;
                head_pc <= restart_pc[31:1];
            end else begin
                count   <= count_next;
                head_pc <= head_pc + {28'd0, used};
                case (used[1:0])
                    2'd0: begin
                        parcel[0] <= q0; parcel[1] <= q1; parcel[2] <= q2; parcel[3] <= q3;
                    end
                    2'd1: begin
                        parcel[0] <= q1; parcel[1] <= q2; parcel[2] <= q3; parcel[3] <= q4;
                    end
                    default: begin
                        parcel[0] <= q2; parcel[1] <= q3; parcel[2] <= q4; parcel[3] <= q5;
                    end
                endcase
            end
        end
    end
endmodule

`default_nettype wire
