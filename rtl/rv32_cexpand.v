// rv32_cexpand.v - C extension: turns a 16-bit instruction into the 32-bit
// instruction it stands for.
//
// Every RV32C instruction is a short form of one base instruction, so the
// rest of the core never sees a compressed instruction: decode works on the
// expansion. Only two things remain different, and the core handles both:
// the instruction is two bytes long (next pc, link value), and the word
// reported for an illegal instruction is the 16-bit one.
//
// RV32C without F or D: the floating-point loads and stores are illegal.
// The shifts with shamt[5] set are illegal on RV32. Encodings the manual
// calls HINTs (c.nop with an immediate, c.li/c.lui/c.mv/c.add/c.slli with
// rd = x0, shifts by 0) expand to what their fields say, which does nothing.
`default_nettype none

module rv32_cexpand (
    input  wire [15:0] c,
    output reg  [31:0] insn,
    output reg         illegal
);
    wire [4:0] rd   = c[11:7];                  // also rs1 in most formats
    wire [4:0] rs2  = c[6:2];
    wire [4:0] rdp  = {2'b01, c[4:2]};          // x8..x15
    wire [4:0] rs1p = {2'b01, c[9:7]};

    wire [11:0] imm6   = {{7{c[12]}}, c[6:2]};                              // sign-extended
    wire [11:0] imm_lw = {5'd0, c[5], c[12:10], c[6], 2'b00};               // c.lw, c.sw
    wire [11:0] imm_4spn = {2'd0, c[10:7], c[12:11], c[5], c[6], 2'b00};
    wire [11:0] imm_16sp = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'd0};
    wire [11:0] imm_lwsp = {4'd0, c[3:2], c[12], c[6:4], 2'b00};
    wire [11:0] imm_swsp = {4'd0, c[8:7], c[12:9], 2'b00};
    wire [20:1] imm_j  = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3]};   // bit 0 is 0
    wire [12:1] imm_b  = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3]};

    localparam [6:0] OP_LOAD = 7'b0000011, OP_STORE = 7'b0100011, OP_OPIMM = 7'b0010011,
                     OP_OP = 7'b0110011, OP_LUI = 7'b0110111, OP_JAL = 7'b1101111,
                     OP_JALR = 7'b1100111, OP_BRANCH = 7'b1100011;

    always @* begin
        illegal = 1'b0;
        insn    = 32'd0;
        case ({c[1:0], c[15:13]})
            // ------------------------------------------------ quadrant 0
            5'b00_000: begin                    // c.addi4spn: addi rd', x2, nzuimm
                insn    = {imm_4spn, 5'd2, 3'b000, rdp, OP_OPIMM};
                illegal = imm_4spn == 12'd0;    // includes the all-zero word
            end
            5'b00_010:                          // c.lw: lw rd', imm(rs1')
                insn = {imm_lw, rs1p, 3'b010, rdp, OP_LOAD};
            5'b00_110:                          // c.sw: sw rs2', imm(rs1')
                insn = {imm_lw[11:5], rdp, rs1p, 3'b010, imm_lw[4:0], OP_STORE};
            // ------------------------------------------------ quadrant 1
            5'b01_000:                          // c.addi, c.nop: addi rd, rd, imm
                insn = {imm6, rd, 3'b000, rd, OP_OPIMM};
            5'b01_001:                          // c.jal: jal x1, offset
                insn = {imm_j[20], imm_j[10:1], imm_j[11], imm_j[19:12], 5'd1, OP_JAL};
            5'b01_010:                          // c.li: addi rd, x0, imm
                insn = {imm6, 5'd0, 3'b000, rd, OP_OPIMM};
            5'b01_011: begin
                if (rd == 5'd2) begin           // c.addi16sp: addi x2, x2, nzimm
                    insn    = {imm_16sp, 5'd2, 3'b000, 5'd2, OP_OPIMM};
                    illegal = imm_16sp == 12'd0;
                end else begin                  // c.lui: lui rd, nzimm
                    insn    = {{8{imm6[11]}}, imm6, rd, OP_LUI};
                    illegal = imm6 == 12'd0;
                end
            end
            5'b01_100: begin
                case (c[11:10])
                    2'b00, 2'b01: begin         // c.srli, c.srai
                        insn    = {1'b0, c[10], 5'd0, rs2, rs1p, 3'b101, rs1p, OP_OPIMM};
                        illegal = c[12];        // shamt[5]: not on RV32
                    end
                    2'b10:                      // c.andi
                        insn = {imm6, rs1p, 3'b111, rs1p, OP_OPIMM};
                    default: begin              // c.sub, c.xor, c.or, c.and
                        case (c[6:5])
                            2'b00:   insn = {7'b0100000, rdp, rs1p, 3'b000, rs1p, OP_OP};
                            2'b01:   insn = {7'b0000000, rdp, rs1p, 3'b100, rs1p, OP_OP};
                            2'b10:   insn = {7'b0000000, rdp, rs1p, 3'b110, rs1p, OP_OP};
                            default: insn = {7'b0000000, rdp, rs1p, 3'b111, rs1p, OP_OP};
                        endcase
                        illegal = c[12];        // c.subw, c.addw (RV64) and reserved
                    end
                endcase
            end
            5'b01_101:                          // c.j: jal x0, offset
                insn = {imm_j[20], imm_j[10:1], imm_j[11], imm_j[19:12], 5'd0, OP_JAL};
            5'b01_110, 5'b01_111:               // c.beqz, c.bnez: beq/bne rs1', x0, offset
                insn = {imm_b[12], imm_b[10:5], 5'd0, rs1p, 2'b00, c[13], imm_b[4:1], imm_b[11], OP_BRANCH};
            // ------------------------------------------------ quadrant 2
            5'b10_000: begin                    // c.slli: slli rd, rd, shamt
                insn    = {7'b0000000, rs2, rd, 3'b001, rd, OP_OPIMM};
                illegal = c[12];            // shamt[5] again
            end
            5'b10_010: begin                    // c.lwsp: lw rd, imm(x2)
                insn    = {imm_lwsp, 5'd2, 3'b010, rd, OP_LOAD};
                illegal = rd == 5'd0;       // reserved
            end
            5'b10_100: begin
                if (!c[12]) begin
                    if (rs2 == 5'd0) begin      // c.jr: jalr x0, 0(rs1)
                        insn    = {12'd0, rd, 3'b000, 5'd0, OP_JALR};
                        illegal = rd == 5'd0;   // c.jr x0: reserved
                    end else                    // c.mv: add rd, x0, rs2
                        insn = {7'b0000000, rs2, 5'd0, 3'b000, rd, OP_OP};
                end else begin
                    if (rs2 == 5'd0) begin
                        if (rd == 5'd0)         // c.ebreak
                            insn = 32'h0010_0073;
                        else                    // c.jalr: jalr x1, 0(rs1)
                            insn = {12'd0, rd, 3'b000, 5'd1, OP_JALR};
                    end else                    // c.add: add rd, rd, rs2
                        insn = {7'b0000000, rs2, rd, 3'b000, rd, OP_OP};
                end
            end
            5'b10_110:                          // c.swsp: sw rs2, imm(x2)
                insn = {imm_swsp[11:5], rs2, 5'd2, 3'b010, imm_swsp[4:0], OP_STORE};
            // Everything else: the floating-point loads and stores, and
            // the reserved row of quadrant 0. (Quadrant 3 is not compressed
            // and never comes here.)
            default:
                illegal = 1'b1;
        endcase
    end
endmodule

`default_nettype wire
