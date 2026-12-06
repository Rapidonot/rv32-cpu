// rv32_muldiv.v - the M extension: MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM,
// REMU. Sits beside the ALU in the execute stage.
//
// Handshake: `valid` says an M instruction is in EX and wants its result;
// the operands are taken in the first cycle. `done` goes high when `result`
// is there and stays until `leave`, which says the instruction has left EX
// or was discarded. An operation that was started always runs to its end.
//
// Divide: restoring division, one quotient bit per cycle, on magnitudes with
// the signs put back at the end: 32 steps, plus one cycle to start and one
// to hand over the result. Division by zero gives quotient -1 and remainder
// = dividend; the one signed overflow, -2^31 / -1, gives quotient -2^31 and
// remainder 0, both without special hardware beyond "do not negate the
// quotient when the divisor is zero". A dividend whose magnitude is below
// 2^16 (2^8) needs only its last 16 (8) steps: the steps before those would
// shift in zeros and find quotient bits of 0. (Not when the divisor is 0:
// then every quotient bit is 1.)
//
// Multiply: with MUL_FAST = 1 a 33 x 33-bit signed multiplier, result in the
// same cycle (meant for a DSP block). With MUL_FAST = 0 shift-and-add on
// magnitudes in the divider's registers, and no multiplier at all:
//   MUL_BITS = 1: one multiplier bit per cycle, 32 steps.
//   MUL_BITS = 4: four bits per cycle (three more adders), 8 steps; and if
//                 either magnitude is below 2^16 that operand is taken as
//                 the multiplier and 4 steps are enough.
`default_nettype none

module rv32_muldiv #(
    parameter MUL_FAST = 1,
    parameter MUL_BITS = 4      // 1 or 4; only matters with MUL_FAST = 0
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
    reg  [4:0]  count;      // steps still to do after this one
    reg  [31:0] hi, lo, opb;
    reg         dividing;
    reg         short;      // multiply by a 16-bit multiplier: the product is {hi, lo} >> 16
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
    // Four multiplier bits at once. hi < 2^32 and opb < 2^32, so the sum is
    // below 2^32 + 15 * 2^32 = 2^36, and the new hi (the sum / 16) is again
    // below 2^32.
    wire [35:0] mul_sum4 = {4'd0, hi} + (lo[0] ? {4'd0, opb}       : 36'd0)
                                      + (lo[1] ? {3'd0, opb, 1'd0} : 36'd0)
                                      + (lo[2] ? {2'd0, opb, 2'd0} : 36'd0)
                                      + (lo[3] ? {1'd0, opb, 3'd0} : 36'd0);

    // Short cuts, decided from the operands at the start.
    wire a_lt16 = a_mag[31:16] == 16'd0;
    wire b_lt16 = b_mag[31:16] == 16'd0;
    wire mul4      = MUL_BITS == 4;
    wire mul_short = mul4 && (a_lt16 || b_lt16);
    wire mul_swap  = mul4 && a_lt16 && !b_lt16;     // rs1 is the short one: it is the multiplier
    wire div16     = a_lt16 && b != 32'd0;
    wire div8      = div16 && a_mag[15:8] == 8'd0;

    always @(posedge clk) begin
        if (rst || leave) begin
            state <= IDLE;
        end else if (start) begin
            state    <= BUSY;
            dividing <= is_div;
            short    <= !is_div && mul_short;
            hi       <= 32'd0;
            if (is_div) begin
                count <= div8 ? 5'd7 : div16 ? 5'd15 : 5'd31;
                lo    <= div8 ? {a_mag[7:0], 24'd0} : div16 ? {a_mag[15:0], 16'd0} : a_mag;
                opb   <= b_mag;
            end else begin
                count <= !mul4 ? 5'd31 : mul_short ? 5'd3 : 5'd7;
                lo    <= mul_swap ? a_mag : b_mag;
                opb   <= mul_swap ? b_mag : a_mag;
            end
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
            end else if (mul4) begin
                hi <= mul_sum4[35:4];
                lo <= {mul_sum4[3:0], lo[31:4]};
            end else begin
                hi <= mul_sum[32:1];
                lo <= {mul_sum[0], lo[31:1]};
            end
            count <= count - 5'd1;
            if (count == 5'd0)
                state <= DONE;
        end
    end

    wire [31:0] quotient  = neg_lo ? -lo : lo;
    wire [31:0] remainder = neg_hi ? -hi : hi;
    // After only 4 of 8 steps the product sits 16 bits further up.
    wire [63:0] prod_mag  = short ? {16'd0, hi, lo[31:16]} : {hi, lo};
    wire [63:0] product   = neg_prod ? -prod_mag : prod_mag;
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
