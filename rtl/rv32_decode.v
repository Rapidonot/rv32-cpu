// rv32_decode.v - combinational instruction decoder.
//
// Turns one instruction word into the control signals the pipeline carries.
// Purely a function of `insn`: nothing here depends on operand values, so
// checks that need them (misaligned jump targets and data addresses) are made
// in the execute stage instead.
`default_nettype none

module rv32_decode (
    input  wire [31:0] insn,

    input  wire        csr_exists,  // the CSR in insn[31:20] is implemented

    output wire        illegal,     // not an instruction this core implements
    output wire [4:0]  rs1,
    output wire [4:0]  rs2,
    output wire [4:0]  rd,
    output wire        uses_rs1,    // operand is really read (for load-use stalls)
    output wire        uses_rs2,
    output wire        rd_wen,      // writes rd (rd may still be x0)
    output reg  [31:0] imm,

    output wire        is_lui,
    output wire        is_auipc,
    output wire        is_jal,
    output wire        is_jalr,
    output wire        is_branch,
    output wire        is_load,
    output wire        is_store,
    output wire        is_fencei,   // must refetch everything behind it
    output wire        is_muldiv,   // M extension: funct3 selects the operation
    output wire        is_csr,      // CSRRW/S/C[I]
    output wire        csr_writes,  // ... and it writes the CSR
    output wire        csr_imm,     // ... with the 5-bit immediate, not rs1
    output wire        is_ecall,
    output wire        is_ebreak,
    output wire        is_mret,
    output wire        alu_imm,     // ALU operand b is the immediate
    output wire        alu_alt,     // SUB instead of ADD, SRA instead of SRL
    output wire [2:0]  funct3
);
    localparam [6:0] OP_LUI    = 7'b0110111,
                     OP_AUIPC  = 7'b0010111,
                     OP_JAL    = 7'b1101111,
                     OP_JALR   = 7'b1100111,
                     OP_BRANCH = 7'b1100011,
                     OP_LOAD   = 7'b0000011,
                     OP_STORE  = 7'b0100011,
                     OP_OPIMM  = 7'b0010011,
                     OP_OP     = 7'b0110011,
                     OP_MISC   = 7'b0001111,
                     OP_SYSTEM = 7'b1110011;

    wire [6:0] opcode = insn[6:0];
    wire [6:0] funct7 = insn[31:25];

    assign funct3 = insn[14:12];
    assign rs1    = insn[19:15];
    assign rs2    = insn[24:20];
    assign rd     = insn[11:7];

    assign is_lui    = opcode == OP_LUI;
    assign is_auipc  = opcode == OP_AUIPC;
    assign is_jal    = opcode == OP_JAL;
    assign is_jalr   = opcode == OP_JALR;
    assign is_branch = opcode == OP_BRANCH;
    assign is_load   = opcode == OP_LOAD;
    assign is_store  = opcode == OP_STORE;
    wire   is_opimm  = opcode == OP_OPIMM;
    wire   is_op     = opcode == OP_OP;
    wire   is_misc   = opcode == OP_MISC;
    wire   is_system = opcode == OP_SYSTEM;

    // SYSTEM: funct3 = 0 selects the privileged instructions, which are
    // complete 32-bit patterns; funct3 = 4 is reserved; the rest is Zicsr.
    assign is_ecall  = insn == 32'h0000_0073;
    assign is_ebreak = insn == 32'h0010_0073;
    assign is_mret   = insn == 32'h3020_0073;
    wire   is_wfi    = insn == 32'h1050_0073;   // executes as a no-op
    assign is_csr    = is_system && funct3[1:0] != 2'b00;
    assign csr_imm   = funct3[2];
    // CSRRW[I] always writes. CSRRS/C[I] write unless the rs1 field is zero
    // (x0, or a zero immediate); only then is a read-only CSR accessible.
    assign csr_writes = funct3[1:0] == 2'b01 || rs1 != 5'd0;
    wire   csr_ok    = csr_exists && !(csr_writes && insn[31:30] == 2'b11);

    // FENCE (funct3=0) is a no-op: there is one hart and memory is strongly
    // ordered. FENCE.I (funct3=1) flushes the instructions already fetched.
    // Every other field of MISC-MEM is reserved and ignored.
    assign is_fencei = is_misc && funct3 == 3'b001;

    wire shift_imm_ok = (funct3 == 3'b001) ? (funct7 == 7'b0000000) :
                        (funct3 == 3'b101) ? (funct7 == 7'b0000000 || funct7 == 7'b0100000) :
                        1'b1;
    assign is_muldiv  = is_op && funct7 == 7'b0000001;
    wire op_ok        = (funct7 == 7'b0000000) || (funct7 == 7'b0000001) ||
                        (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101));
    wire branch_ok    = funct3[2:1] != 2'b01;
    wire load_ok      = funct3 != 3'b011 && funct3 != 3'b110 && funct3 != 3'b111;
    wire store_ok     = funct3 == 3'b000 || funct3 == 3'b001 || funct3 == 3'b010;

    assign illegal = !(is_lui | is_auipc | is_jal |
                       (is_jalr   & (funct3 == 3'b000)) |
                       (is_branch & branch_ok) |
                       (is_load   & load_ok) |
                       (is_store  & store_ok) |
                       (is_opimm  & shift_imm_ok) |
                       (is_op     & op_ok) |
                       (is_misc   & (funct3[2:1] == 2'b00)) |
                       (is_csr    & csr_ok) |
                       is_ecall | is_ebreak | is_mret | is_wfi);

    assign uses_rs1 = is_jalr | is_branch | is_load | is_store | is_opimm | is_op |
                      (is_csr & !csr_imm);
    assign uses_rs2 = is_branch | is_store | is_op;
    assign rd_wen   = is_lui | is_auipc | is_jal | is_jalr | is_load | is_opimm | is_op | is_csr;

    assign alu_imm  = is_opimm;
    // Bit 30 selects SUB only for OP (in ADDI it is part of the immediate),
    // and SRA for both OP and OP-IMM.
    assign alu_alt  = insn[30] && (is_op || (is_opimm && funct3 == 3'b101));

    always @* begin
        case (opcode)
            OP_LUI, OP_AUIPC: imm = {insn[31:12], 12'b0};
            OP_JAL:           imm = {{11{insn[31]}}, insn[31], insn[19:12], insn[20], insn[30:21], 1'b0};
            OP_BRANCH:        imm = {{19{insn[31]}}, insn[31], insn[7], insn[30:25], insn[11:8], 1'b0};
            OP_STORE:         imm = {{20{insn[31]}}, insn[31:25], insn[11:7]};
            default:          imm = {{20{insn[31]}}, insn[31:20]};
        endcase
    end
endmodule

`default_nettype wire
