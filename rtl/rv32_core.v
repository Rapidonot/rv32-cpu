// rv32_core.v - single-cycle RV32I core (milestone M0 baseline).
//
// One instruction per clock. Instruction and data memories are read
// combinationally and written synchronously. There is no CSR or trap handling
// yet: ECALL, EBREAK, CSR instructions, illegal encodings, misaligned jump
// targets and misaligned loads/stores raise `trap`, which freezes the core
// before the offending instruction changes any state. Later milestones
// replace this with a pipeline and real trap handling.
//
// The rvfi_* outputs describe each retired instruction (in the style of the
// RISC-V Formal Interface) and are what the testbench traces and compares
// against the reference model in ref/.
`default_nettype none

module rv32_core #(
    parameter [31:0] RESET_PC = 32'h8000_0000
) (
    input  wire        clk,
    input  wire        rst,

    // Instruction memory, combinational read.
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // Data memory, combinational read, synchronous write.
    output wire [31:0] dmem_addr,
    output wire        dmem_ren,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    input  wire [31:0] dmem_rdata,

    // Set and held when an unsupported or illegal instruction is reached.
    output reg         trap,
    output wire [31:0] dbg_pc,

    // Retire trace, valid in the cycle an instruction completes.
    output wire        rvfi_valid,
    output wire [31:0] rvfi_insn,
    output wire [31:0] rvfi_pc_rdata,   // pc of this instruction
    output wire [31:0] rvfi_pc_wdata,   // pc of the next one
    output wire [4:0]  rvfi_rd_addr,    // 0 when no register is written
    output wire [31:0] rvfi_rd_wdata,   // 0 when rd_addr is 0
    output wire [31:0] rvfi_mem_addr,   // word-aligned; 0 when no access
    output wire [3:0]  rvfi_mem_rmask,  // byte lanes read
    output wire [3:0]  rvfi_mem_wmask,  // byte lanes written
    output wire [31:0] rvfi_mem_rdata,  // only lanes in rmask, others 0
    output wire [31:0] rvfi_mem_wdata   // only lanes in wmask, others 0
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
                     OP_MISC   = 7'b0001111;

    reg [31:0] pc;
    reg [31:0] regs [0:31];

    assign imem_addr = pc;
    assign dbg_pc    = pc;

    // ---------------------------------------------------------------- decode
    wire [31:0] instr  = imem_rdata;
    wire [6:0]  opcode = instr[6:0];
    wire [4:0]  rd     = instr[11:7];
    wire [2:0]  funct3 = instr[14:12];
    wire [4:0]  rs1    = instr[19:15];
    wire [4:0]  rs2    = instr[24:20];
    wire [6:0]  funct7 = instr[31:25];

    wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_u = {instr[31:12], 12'b0};
    wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

    wire is_lui    = opcode == OP_LUI;
    wire is_auipc  = opcode == OP_AUIPC;
    wire is_jal    = opcode == OP_JAL;
    wire is_jalr   = opcode == OP_JALR;
    wire is_branch = opcode == OP_BRANCH;
    wire is_load   = opcode == OP_LOAD;
    wire is_store  = opcode == OP_STORE;
    wire is_opimm  = opcode == OP_OPIMM;
    wire is_op     = opcode == OP_OP;
    wire is_misc   = opcode == OP_MISC;   // FENCE / FENCE.I: no-ops here
    // Only funct3 selects between FENCE and FENCE.I; every other field is
    // reserved and must be ignored (rv32ui/fence_i test 5 checks that).
    wire misc_legal = funct3[2:1] == 2'b00;

    wire [31:0] rs1_val = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
    wire [31:0] rs2_val = (rs2 == 5'd0) ? 32'd0 : regs[rs2];

    // ------------------------------------------------------------------- ALU
    wire [31:0] alu_a = rs1_val;
    wire [31:0] alu_b = is_op ? rs2_val : imm_i;
    wire [4:0]  shamt = alu_b[4:0];

    wire        alu_sub = is_op && instr[30];
    wire [31:0] alu_add = alu_sub ? (alu_a - alu_b) : (alu_a + alu_b);
    wire        alu_lt  = $signed(alu_a) < $signed(alu_b);
    wire        alu_ltu = alu_a < alu_b;
    wire [31:0] alu_sra = $signed(alu_a) >>> shamt;
    wire [31:0] alu_srl = alu_a >> shamt;

    reg [31:0] alu_out;
    always @* begin
        case (funct3)
            3'b000:  alu_out = alu_add;
            3'b001:  alu_out = alu_a << shamt;
            3'b010:  alu_out = {31'd0, alu_lt};
            3'b011:  alu_out = {31'd0, alu_ltu};
            3'b100:  alu_out = alu_a ^ alu_b;
            3'b101:  alu_out = instr[30] ? alu_sra : alu_srl;
            3'b110:  alu_out = alu_a | alu_b;
            default: alu_out = alu_a & alu_b;
        endcase
    end

    // -------------------------------------------------------------- branches
    reg branch_taken;
    reg branch_legal;
    always @* begin
        branch_legal = 1'b1;
        case (funct3)
            3'b000:  branch_taken = rs1_val == rs2_val;
            3'b001:  branch_taken = rs1_val != rs2_val;
            3'b100:  branch_taken = $signed(rs1_val) <  $signed(rs2_val);
            3'b101:  branch_taken = $signed(rs1_val) >= $signed(rs2_val);
            3'b110:  branch_taken = rs1_val <  rs2_val;
            3'b111:  branch_taken = rs1_val >= rs2_val;
            default: begin branch_taken = 1'b0; branch_legal = 1'b0; end
        endcase
    end

    // ------------------------------------------------------------ load/store
    wire [31:0] mem_addr  = rs1_val + (is_store ? imm_s : imm_i);
    wire [4:0]  byte_sh   = {mem_addr[1:0], 3'b000};
    wire [15:0] load_h    = mem_addr[1] ? dmem_rdata[31:16] : dmem_rdata[15:0];
    wire [7:0]  load_b    = mem_addr[0] ? load_h[15:8] : load_h[7:0];

    reg [31:0] load_val;
    reg        load_legal;
    always @* begin
        load_legal = 1'b1;
        case (funct3)
            3'b000:  load_val = {{24{load_b[7]}},  load_b};
            3'b001:  load_val = {{16{load_h[15]}}, load_h};
            3'b010:  load_val = dmem_rdata;
            3'b100:  load_val = {24'd0, load_b};
            3'b101:  load_val = {16'd0, load_h};
            default: begin load_val = 32'd0; load_legal = 1'b0; end
        endcase
    end

    // Byte lanes touched by a load or store of this size at this address.
    reg [3:0] mem_lanes;
    always @* begin
        case (funct3[1:0])
            2'b00:   mem_lanes = 4'b0001 << mem_addr[1:0];
            2'b01:   mem_lanes = 4'b0011 << mem_addr[1:0];
            default: mem_lanes = 4'b1111;
        endcase
    end
    wire [3:0] store_strb  = mem_lanes;
    wire       store_legal = (funct3 == 3'b000) || (funct3 == 3'b001) || (funct3 == 3'b010);

    // An access that is not naturally aligned traps (there is no hardware
    // support for accesses that straddle a word).
    wire mem_misaligned = (funct3[1:0] == 2'b01 && mem_addr[0]) ||
                          (funct3[1:0] == 2'b10 && mem_addr[1:0] != 2'b00);

    // ---------------------------------------------------------- legality
    wire shift_imm_legal = (funct3 == 3'b001) ? (funct7 == 7'b0000000) :
                           (funct3 == 3'b101) ? (funct7 == 7'b0000000 || funct7 == 7'b0100000) :
                           1'b1;
    wire op_legal        = (funct7 == 7'b0000000) ||
                           (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101));

    wire legal_enc = is_lui | is_auipc | is_jal |
                     (is_jalr   & (funct3 == 3'b000)) |
                     (is_branch & branch_legal) |
                     (is_load   & load_legal  & !mem_misaligned) |
                     (is_store  & store_legal & !mem_misaligned) |
                     (is_opimm  & shift_imm_legal) |
                     (is_op     & op_legal) |
                     (is_misc   & misc_legal);

    // Without the C extension a jump or taken branch to an address that is
    // not a multiple of 4 is an instruction-address-misaligned exception,
    // raised on the jump itself. (Bit 0 can never be set: JAL and branch
    // offsets are even and JALR clears it.)
    wire legal = legal_enc && !next_pc[1];

    wire run = !rst && !trap;

    assign dmem_addr  = mem_addr;
    assign dmem_ren   = run && legal && is_load;
    assign dmem_wdata = rs2_val << byte_sh;
    assign dmem_wstrb = (run && legal && is_store) ? store_strb : 4'b0000;

    // ------------------------------------------------------- next state
    wire [31:0] pc_plus4 = pc + 32'd4;
    wire [31:0] jalr_tgt = (rs1_val + imm_i) & ~32'd1;

    wire [31:0] next_pc = is_jal                     ? pc + imm_j :
                          is_jalr                    ? jalr_tgt   :
                          (is_branch & branch_taken) ? pc + imm_b :
                                                       pc_plus4;

    wire        rd_wen = is_lui | is_auipc | is_jal | is_jalr | is_load | is_opimm | is_op;
    wire [31:0] rd_val = is_lui             ? imm_u        :
                         is_auipc           ? pc + imm_u   :
                         (is_jal | is_jalr) ? pc_plus4     :
                         is_load            ? load_val     :
                                              alu_out;

    // ------------------------------------------------------------ retire
    wire        ret_rd    = rd_wen && rd != 5'd0;
    wire        ret_load  = rvfi_valid && is_load;
    wire        ret_store = rvfi_valid && is_store;
    wire [31:0] lane_mask = {{8{mem_lanes[3]}}, {8{mem_lanes[2]}}, {8{mem_lanes[1]}}, {8{mem_lanes[0]}}};

    assign rvfi_valid     = run && legal;
    assign rvfi_insn      = instr;
    assign rvfi_pc_rdata  = pc;
    assign rvfi_pc_wdata  = next_pc;
    assign rvfi_rd_addr   = ret_rd ? rd : 5'd0;
    assign rvfi_rd_wdata  = ret_rd ? rd_val : 32'd0;
    assign rvfi_mem_addr  = (ret_load || ret_store) ? {mem_addr[31:2], 2'b00} : 32'd0;
    assign rvfi_mem_rmask = ret_load  ? mem_lanes : 4'd0;
    assign rvfi_mem_wmask = ret_store ? mem_lanes : 4'd0;
    assign rvfi_mem_rdata = ret_load  ? (dmem_rdata & lane_mask) : 32'd0;
    assign rvfi_mem_wdata = ret_store ? (dmem_wdata & lane_mask) : 32'd0;

    always @(posedge clk) begin
        if (rst) begin
            pc   <= RESET_PC;
            trap <= 1'b0;
        end else if (!trap) begin
            if (!legal) begin
                trap <= 1'b1;
            end else begin
                pc <= next_pc;
                if (rd_wen && rd != 5'd0)
                    regs[rd] <= rd_val;
            end
        end
    end
endmodule

`default_nettype wire
