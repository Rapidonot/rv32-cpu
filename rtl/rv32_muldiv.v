// rv32_muldiv.v - the M extension: MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM,
// REMU. Sits beside the ALU in the execute stage.
//
// Handshake: `valid` says an M instruction is in EX and wants its result;
// the operands are taken in the first cycle. `done` goes high when `result`
// is there and stays until `leave`, which says the instruction has left EX
// or was discarded. An operation that was started always runs to its end.
//
// Divide: restoring division, one quotient bit per cycle, on magnitudes with
// the signs put back at the end: 32 cycles plus one to start. Division by
// zero gives quotient -1 and remainder = dividend; the one signed overflow,
// -2^31 / -1, gives quotient -2^31 and remainder 0, both without special
// hardware beyond "do not negate the quotient when the divisor is zero".
//
// Multiply: with MUL_FAST = 1 a 33 x 33-bit signed multiplier, result in the
// same cycle (meant for a DSP block). With MUL_FAST = 0 shift-and-add on
// magnitudes in the divider's registers: 32 cycles plus one to start, and
// no multiplier at all.
`default_nettype none

module rv32_muldiv #(
    parameter MUL_FAST = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        valid,
    input  wire        leave,
    input  wire [2:0]  funct3,      // 0 MUL 1 MULH 2 MULHSU 3 MULHU 4 DIV 5 DIVU 6 REM 7 REMU
    input  wire [31:0] a,           // rs1
    input  wire [31:0] b,           // rs2
    output wire        done,
    output wire [31:0] result
);
    wire is_div   = funct3[2];
    // Which operands are signed. (MUL's low half is the same either way.)
    wire a_signed = is_div ? !funct3[0] : (funct3[1:0] == 2'b01 || funct3[1:0] == 2'b10);
    wire b_signed = is_div ? !funct3[0] : (funct3[1:0] == 2'b01);
    wire a_neg    = a_signed && a[31];
    wire b_neg    = b_signed && b[31];
    wire [31:0] a_mag = a_neg ? -a : a;
    wire [31:0] b_mag = b_neg ? -b : b;

    // ---------------------------------------------------- iterative datapath
    // Divide:   hi = remainder so far, lo = dividend bits left | quotient bits
    //           found, opb = divisor.
    // Multiply: {hi, lo} = partial product | multiplier bits left,
    //           opb = multiplicand.
    localparam [1:0] IDLE = 2'd0, BUSY = 2'd1, DONE = 2'd2;
    reg  [1:0]  state;
    reg  [4:0]  count;
    reg  [31:0] hi, lo, opb;
    reg         dividing;
    reg         neg_lo;     // negate the quotient
    reg         neg_hi;     // negate the remainder
    reg         neg_prod;   // negate the 64-bit product

    wire        iterative = is_div || MUL_FAST == 0;
    wire        start     = valid && iterative && state == IDLE;

    // The remainder after k steps is below 2^k, so while steps remain its
    // top bit is clear and shifting in the next dividend bit cannot overflow.
    wire [31:0] div_t    = {hi[30:0], lo[31]};
    wire [32:0] div_diff = {1'b0, div_t} - {1'b0, opb};
    wire [32:0] mul_sum  = {1'b0, hi} + (lo[0] ? {1'b0, opb} : 33'd0);

    always @(posedge clk) begin
        if (rst || leave) begin
            state <= IDLE;
        end else if (start) begin
            state    <= BUSY;
            count    <= 5'd0;
            dividing <= is_div;
            hi       <= 32'd0;
            lo       <= is_div ? a_mag : b_mag;
            opb      <= is_div ? b_mag : a_mag;
            neg_lo   <= (a_neg != b_neg) && b != 32'd0;
            neg_hi   <= a_neg;
            neg_prod <= a_neg != b_neg;
        end else if (state == BUSY) begin
            if (dividing) begin
                if (div_diff[32]) begin         // does not fit: quotient bit 0
                    hi <= div_t;
                    lo <= {lo[30:0], 1'b0};
                end else begin
                    hi <= div_diff[31:0];
                    lo <= {lo[30:0], 1'b1};
                end
            end else begin
                hi <= mul_sum[32:1];
                lo <= {mul_sum[0], lo[31:1]};
            end
            count <= count + 5'd1;
            if (count == 5'd31)
                state <= DONE;
        end
    end

    wire [31:0] quotient  = neg_lo ? -lo : lo;
    wire [31:0] remainder = neg_hi ? -hi : hi;
    wire [63:0] product   = neg_prod ? -{hi, lo} : {hi, lo};
    wire [31:0] slow_result = !is_div           ? (funct3[1:0] == 2'b00 ? product[31:0] : product[63:32]) :
                              funct3[1]         ? remainder : quotient;

    generate
        if (MUL_FAST != 0) begin : fast
            wire signed [32:0] ma = {a_neg, a};
            wire signed [32:0] mb = {b_neg, b};
            wire signed [65:0] p  = ma * mb;
            wire        unused = &{1'b0, p[65:64]};     // sign bits beyond the 64-bit product
            assign done   = is_div ? state == DONE : valid;
            assign result = is_div ? slow_result :
                            (funct3[1:0] == 2'b00) ? p[31:0] : p[63:32];
        end else begin : slow
            assign done   = state == DONE;
            assign result = slow_result;
        end
    endgenerate
endmodule

`default_nettype wire
