// ooo_mul.v - the out-of-order core's multiplier: MUL, MULH, MULHSU and
// MULHU through a pipeline of STAGES cycles that takes a new multiplication
// every cycle (docs/OOO.md, "The multiplier").
//
// rv32_muldiv does one operation at a time: a multiplication waits for the
// one before it, and for any division under way. Here a multiplication
// started in cycle t has its result in cycle t + STAGES whatever else is
// going on; divisions stay with rv32_muldiv.
//
// The operands are registered first; the product is formed in the second
// stage and then only carried along (with STAGES = 1 it is there in the
// cycle after the start, as with rv32_muldiv's MUL_FAST = 1). Written so
// for simulation and for a synthesis tool that moves registers into the
// multiplier (retiming), which is how a multiplier of several cycles is
// usually described; nothing here has been synthesized.
//
// What is dropped on the way: everything on `flush`; on `kill` every
// multiplication younger than the instruction `age` entries behind `head`
// in the reorder buffer (a mispredicted branch), except the one that is
// delivered in that very cycle: the core takes that as it takes a division
// that finishes in the cycle it is cancelled.
`default_nettype none

module ooo_mul #(
    parameter STAGES = 3,       // 1 or more
    parameter RB     = 5        // bits of a reorder buffer index
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          start,
    input  wire [RB-1:0] start_rob,
    input  wire [1:0]    funct3,        // 0 MUL 1 MULH 2 MULHSU 3 MULHU
    input  wire [31:0]   a,             // rs1
    input  wire [31:0]   b,             // rs2
    input  wire          flush,
    input  wire          kill,
    input  wire [RB-1:0] head,
    input  wire [RB-1:0] age,
    output wire          done,
    output wire [RB-1:0] done_rob,
    output wire [31:0]   result
);
    // ---- first stage: the operands
    reg          v0;
    reg [RB-1:0] rob0;
    reg [31:0]   a0, b0;
    reg          as0, bs0;      // the operand is signed and negative
    reg          hi0;           // the upper half is wanted

    // The lower 64 bits of the product of the two operands extended to
    // 64 bits by their signs are the 64-bit product, signed or not.
    wire [63:0]  prod = {{32{as0}}, a0} * {{32{bs0}}, b0};

    wire [RB-1:0] age0  = rob0 - head;
    wire          gone0 = kill && age0 > age;

    always @(posedge clk) begin
        if (rst || flush)
            v0 <= 1'b0;
        else
            v0 <= start;
        if (start) begin
            rob0 <= start_rob;
            a0   <= a;
            b0   <= b;
            as0  <= (funct3 == 2'd1 || funct3 == 2'd2) && a[31];
            bs0  <= funct3 == 2'd1 && b[31];
            hi0  <= funct3 != 2'd0;
        end
    end

    generate
        if (STAGES <= 1) begin : g_one
            assign done     = v0;
            assign done_rob = rob0;
            assign result   = hi0 ? prod[63:32] : prod[31:0];
            // (Nothing is on its way behind the one delivered.)
            wire unused = &{1'b0, gone0, 1'b0};
        end else begin : g_more
            // ---- the stages behind the first: valid, whose, the result
            reg [STAGES-1:1]    v;
            reg [RB-1:0]        rob [1:STAGES-1];
            reg [31:0]          res [1:STAGES-1];
            wire [STAGES-1:1]   gone;
            genvar g;
            for (g = 1; g < STAGES; g = g + 1) begin : g_stage
                wire [RB-1:0] age_g = rob[g] - head;
                assign gone[g] = kill && age_g > age;
                if (g == 1) begin : g_first
                    always @(posedge clk) begin
                        v[g]   <= !rst && !flush && v0 && !gone0;
                        rob[g] <= rob0;
                        res[g] <= hi0 ? prod[63:32] : prod[31:0];
                    end
                end else begin : g_next
                    always @(posedge clk) begin
                        v[g]   <= !rst && !flush && v[g-1] && !gone[g-1];
                        rob[g] <= rob[g-1];
                        res[g] <= res[g-1];
                    end
                end
            end
            assign done     = v[STAGES-1];
            assign done_rob = rob[STAGES-1];
            assign result   = res[STAGES-1];
            // (The last stage's own `gone` is not used: see above.)
            wire unused = &{1'b0, gone[STAGES-1], 1'b0};
        end
    endgenerate
endmodule

`default_nettype wire
