// rv32_core.v - five-stage pipelined RV32I core.
//
//   IF   rv32_fetch issues the address on the instruction bus
//   ID   the instruction arrives; decode, read registers
//   EX   forward operands, ALU, resolve branches, issue the data-bus request
//   MEM  wait for the data-bus response, align load data
//   WB   write the register file; the instruction retires (rvfi_*)
//
// Both buses use a request/response protocol that suits synchronous-read
// block RAM and tolerates any number of wait states (docs/ARCHITECTURE.md).
//
// Hazards: results are forwarded from MEM and WB into EX; an instruction that
// needs the result of a load directly ahead of it waits one cycle in ID;
// branches are predicted not-taken and resolved in EX, so a taken branch or
// jump discards the two younger instructions.
//
// There is no CSR or trap handling yet (milestone M3). An instruction that
// cannot be executed is carried down the pipeline marked as a trap, has no
// effect on registers or memory, and when it reaches WB it is reported once
// with rvfi_trap and the core stops (`trap` stays high). Everything older
// retires normally first; everything younger is discarded.
`default_nettype none

module rv32_core #(
    parameter [31:0] RESET_PC = 32'h8000_0000
) (
    input  wire        clk,
    input  wire        rst,

    // Instruction bus (read only).
    output wire        ibus_req_valid,
    input  wire        ibus_req_ready,
    output wire [31:0] ibus_req_addr,
    input  wire        ibus_rsp_valid,
    input  wire        ibus_rsp_err,
    input  wire [31:0] ibus_rsp_rdata,

    // Data bus. Addresses are word-aligned; wstrb selects byte lanes and is
    // zero for a read.
    output wire        dbus_req_valid,
    input  wire        dbus_req_ready,
    output wire [31:0] dbus_req_addr,
    output wire [31:0] dbus_req_wdata,
    output wire [3:0]  dbus_req_wstrb,
    input  wire        dbus_rsp_valid,
    input  wire        dbus_rsp_err,
    input  wire [31:0] dbus_rsp_rdata,

    // High from the cycle after a trapping instruction reached WB.
    output reg         trap,

    // Retire trace, valid for one cycle per instruction leaving WB.
    output wire        rvfi_valid,
    output wire        rvfi_trap,       // this instruction trapped: no effects
    output wire [3:0]  rvfi_cause,      // mcause code when rvfi_trap
    output wire [31:0] rvfi_tval,       // faulting address when rvfi_trap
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
    // Trap causes, numbered as in the privileged spec's mcause.
    localparam [3:0] CAUSE_FETCH_MISALIGNED = 4'd0,
                     CAUSE_FETCH_ACCESS     = 4'd1,
                     CAUSE_ILLEGAL          = 4'd2,
                     CAUSE_LOAD_MISALIGNED  = 4'd4,
                     CAUSE_LOAD_ACCESS      = 4'd5,
                     CAUSE_STORE_MISALIGNED = 4'd6,
                     CAUSE_STORE_ACCESS     = 4'd7;

    // =================================================================
    // Pipeline registers
    // =================================================================
    // ID/EX
    reg        ex_valid;
    reg [31:0] ex_pc, ex_insn, ex_rs1v, ex_rs2v, ex_imm;
    reg [4:0]  ex_rs1, ex_rs2, ex_rd;
    reg [2:0]  ex_funct3;
    reg        ex_rd_wen, ex_is_lui, ex_is_auipc, ex_is_jal, ex_is_jalr, ex_is_branch;
    reg        ex_is_load, ex_is_store, ex_is_fencei, ex_alu_imm, ex_alu_alt;
    reg        ex_trap;             // already known to trap when it left ID
    reg [3:0]  ex_cause;

    // EX/MEM
    reg        mem_valid;
    reg [31:0] mem_pc, mem_insn, mem_npc, mem_result, mem_addr, mem_wdata;
    reg [4:0]  mem_rd;
    reg [2:0]  mem_funct3;
    reg [3:0]  mem_lanes;
    reg        mem_rd_wen, mem_is_load, mem_is_store;
    reg        mem_trap;
    reg [3:0]  mem_cause;
    reg [31:0] mem_tval;

    // MEM/WB
    reg        wb_valid;
    reg [31:0] wb_pc, wb_insn, wb_npc, wb_result, wb_addr, wb_wdata, wb_rdata;
    reg [4:0]  wb_rd;
    reg [3:0]  wb_lanes;
    reg        wb_rd_wen, wb_is_load, wb_is_store;
    reg        wb_trap;
    reg [3:0]  wb_cause;
    reg [31:0] wb_tval;

    // Set when a trapping instruction leaves EX or MEM: nothing younger may
    // enter the pipeline any more.
    reg        halted;

    reg [31:0] regs [0:31];

    // =================================================================
    // Stage movement, back to front
    // =================================================================
    // MEM holds its instruction until the data-bus response is there.
    wire mem_access  = mem_valid && !mem_trap && (mem_is_load || mem_is_store);
    wire mem_wait    = mem_access && !dbus_rsp_valid;
    wire mem_advance = !mem_wait;
    // A bus error makes the instruction in MEM trap, which kills EX and ID.
    wire mem_bus_err = mem_access && dbus_rsp_valid && dbus_rsp_err;

    wire ex_trap_now;               // the instruction in EX traps
    wire ex_access   = ex_valid && !ex_trap_now && (ex_is_load || ex_is_store);
    // The request goes out only in a cycle where MEM can take the
    // instruction, so that it is issued exactly once and at most one
    // response is ever outstanding.
    wire ex_req      = ex_access && mem_advance && !mem_bus_err;
    wire ex_wait     = ex_req && !dbus_req_ready;
    wire ex_advance  = mem_advance && !ex_wait;
    wire ex_kill     = mem_bus_err;

    wire id_valid, load_use;
    wire id_advance  = ex_advance && !load_use;

    // =================================================================
    // IF
    // =================================================================
    wire        flush;
    wire [31:0] flush_pc;
    wire [31:0] id_pc, id_insn;
    wire        id_fetch_err;
    wire        if_valid;

    rv32_fetch #(.RESET_PC(RESET_PC)) fetch (
        .clk       (clk),
        .rst       (rst),
        .flush     (flush),
        .flush_pc  (flush_pc),
        .halt      (halted || trap),
        .req_valid (ibus_req_valid),
        .req_ready (ibus_req_ready),
        .req_addr  (ibus_req_addr),
        .rsp_valid (ibus_rsp_valid),
        .rsp_err   (ibus_rsp_err),
        .rsp_rdata (ibus_rsp_rdata),
        .out_valid (if_valid),
        .out_ready (id_advance && !halted),
        .out_pc    (id_pc),
        .out_insn  (id_insn),
        .out_err   (id_fetch_err)
    );

    // =================================================================
    // ID
    // =================================================================
    assign id_valid = if_valid && !halted;

    wire        id_illegal, id_uses_rs1, id_uses_rs2, id_rd_wen;
    wire [4:0]  id_rs1, id_rs2, id_rd;
    wire [31:0] id_imm;
    wire [2:0]  id_funct3;
    wire        id_is_lui, id_is_auipc, id_is_jal, id_is_jalr, id_is_branch;
    wire        id_is_load, id_is_store, id_is_fencei, id_alu_imm, id_alu_alt;

    rv32_decode decode (
        .insn      (id_insn),
        .illegal   (id_illegal),
        .rs1       (id_rs1),
        .rs2       (id_rs2),
        .rd        (id_rd),
        .uses_rs1  (id_uses_rs1),
        .uses_rs2  (id_uses_rs2),
        .rd_wen    (id_rd_wen),
        .imm       (id_imm),
        .is_lui    (id_is_lui),
        .is_auipc  (id_is_auipc),
        .is_jal    (id_is_jal),
        .is_jalr   (id_is_jalr),
        .is_branch (id_is_branch),
        .is_load   (id_is_load),
        .is_store  (id_is_store),
        .is_fencei (id_is_fencei),
        .alu_imm   (id_alu_imm),
        .alu_alt   (id_alu_alt),
        .funct3    (id_funct3)
    );

    wire id_trap = id_fetch_err || id_illegal;

    // Register read. WB writes at the coming clock edge, so the value it is
    // writing is bypassed here; anything still in EX or MEM is forwarded
    // later, in EX.
    wire        wb_wen  = wb_valid && !wb_trap && wb_rd_wen && wb_rd != 5'd0;
    wire [31:0] id_rs1v = (id_rs1 == 5'd0)           ? 32'd0 :
                          (wb_wen && wb_rd == id_rs1) ? wb_result : regs[id_rs1];
    wire [31:0] id_rs2v = (id_rs2 == 5'd0)           ? 32'd0 :
                          (wb_wen && wb_rd == id_rs2) ? wb_result : regs[id_rs2];

    // Load data is only available in WB. If the instruction in EX is a load
    // whose result this one reads, hold this one in ID for a cycle.
    assign load_use = id_valid && !id_trap && ex_valid && ex_is_load && !ex_trap && ex_rd != 5'd0 &&
                      ((id_uses_rs1 && id_rs1 == ex_rd) || (id_uses_rs2 && id_rs2 == ex_rd));

    // =================================================================
    // EX
    // =================================================================
    // Forwarding: the youngest older instruction that writes the register
    // wins, so MEM is checked before WB. MEM never holds a load here: the
    // load-use stall keeps a dependent instruction in ID until the load is
    // in WB.
    wire mem_fwd = mem_valid && !mem_trap && mem_rd_wen && !mem_is_load && mem_rd != 5'd0;

    wire [31:0] ex_a = (mem_fwd && mem_rd == ex_rs1) ? mem_result :
                       (wb_wen  && wb_rd  == ex_rs1) ? wb_result  : ex_rs1v;
    wire [31:0] ex_b = (mem_fwd && mem_rd == ex_rs2) ? mem_result :
                       (wb_wen  && wb_rd  == ex_rs2) ? wb_result  : ex_rs2v;

    wire [31:0] alu_y;
    rv32_alu alu (
        .a      (ex_a),
        .b      (ex_alu_imm ? ex_imm : ex_b),
        .funct3 (ex_funct3),
        .alt    (ex_alu_alt),
        .y      (alu_y)
    );

    reg ex_taken;
    always @* begin
        case (ex_funct3)
            3'b000:  ex_taken = ex_a == ex_b;
            3'b001:  ex_taken = ex_a != ex_b;
            3'b100:  ex_taken = $signed(ex_a) <  $signed(ex_b);
            3'b101:  ex_taken = $signed(ex_a) >= $signed(ex_b);
            3'b110:  ex_taken = ex_a <  ex_b;
            default: ex_taken = ex_a >= ex_b;
        endcase
    end

    wire [31:0] ex_pc4     = ex_pc + 32'd4;
    wire [31:0] ex_pc_imm  = ex_pc + ex_imm;                 // JAL, branch, AUIPC
    wire [31:0] ex_rs1_imm = ex_a + ex_imm;                  // JALR target, data address
    wire        ex_jump    = ex_is_jal || ex_is_jalr || (ex_is_branch && ex_taken);
    wire [31:0] ex_target  = ex_is_jalr ? {ex_rs1_imm[31:1], 1'b0} : ex_pc_imm;
    wire [31:0] ex_npc     = ex_jump ? ex_target : ex_pc4;

    // Byte lanes of the data access, and its alignment.
    reg [3:0] ex_lanes;
    always @* begin
        case (ex_funct3[1:0])
            2'b00:   ex_lanes = 4'b0001 << ex_rs1_imm[1:0];
            2'b01:   ex_lanes = 4'b0011 << ex_rs1_imm[1:0];
            default: ex_lanes = 4'b1111;
        endcase
    end
    wire ex_data_misaligned = (ex_is_load || ex_is_store) &&
                              ((ex_funct3[1:0] == 2'b01 && ex_rs1_imm[0]) ||
                               (ex_funct3[1:0] == 2'b10 && ex_rs1_imm[1:0] != 2'b00));
    // Without the C extension a jump to an address that is not a multiple of
    // four traps, on the jump itself. Bit 0 of a target is always zero.
    wire ex_jump_misaligned = ex_jump && ex_target[1];

    assign ex_trap_now = ex_valid && (ex_trap || ex_data_misaligned || ex_jump_misaligned);
    wire [3:0]  ex_cause_now = ex_trap            ? ex_cause :
                               ex_jump_misaligned ? CAUSE_FETCH_MISALIGNED :
                               ex_is_load         ? CAUSE_LOAD_MISALIGNED :
                                                    CAUSE_STORE_MISALIGNED;
    wire [31:0] ex_tval_now  = ex_trap            ? ex_pc :
                               ex_jump_misaligned ? ex_target : ex_rs1_imm;

    wire [31:0] ex_result = ex_is_lui                ? ex_imm    :
                            ex_is_auipc              ? ex_pc_imm :
                            (ex_is_jal | ex_is_jalr) ? ex_pc4    :
                                                       alu_y;

    assign dbus_req_valid = ex_req;
    assign dbus_req_addr  = {ex_rs1_imm[31:2], 2'b00};
    assign dbus_req_wdata = ex_b << {ex_rs1_imm[1:0], 3'b000};
    assign dbus_req_wstrb = ex_is_store ? ex_lanes : 4'b0000;

    // The instruction in EX leaves it this cycle and is not being killed.
    wire ex_go = ex_valid && ex_advance && !ex_kill;

    // Redirect the fetch when a jump leaves EX. FENCE.I refetches the
    // instructions behind it, which may have been fetched before an older
    // store changed them.
    assign flush    = ex_go && !ex_trap_now && (ex_jump || ex_is_fencei);
    assign flush_pc = ex_npc;

    // =================================================================
    // MEM
    // =================================================================
    wire [31:0] lane_mask  = {{8{mem_lanes[3]}}, {8{mem_lanes[2]}}, {8{mem_lanes[1]}}, {8{mem_lanes[0]}}};
    wire [15:0] load_h     = mem_addr[1] ? dbus_rsp_rdata[31:16] : dbus_rsp_rdata[15:0];
    wire [7:0]  load_b     = mem_addr[0] ? load_h[15:8] : load_h[7:0];
    reg  [31:0] load_val;
    always @* begin
        case (mem_funct3)
            3'b000:  load_val = {{24{load_b[7]}},  load_b};
            3'b001:  load_val = {{16{load_h[15]}}, load_h};
            3'b100:  load_val = {24'd0, load_b};
            3'b101:  load_val = {16'd0, load_h};
            default: load_val = dbus_rsp_rdata;
        endcase
    end

    // =================================================================
    // WB and retire
    // =================================================================
    assign rvfi_valid     = wb_valid;
    assign rvfi_trap      = wb_trap;
    assign rvfi_cause     = wb_trap ? wb_cause : 4'd0;
    assign rvfi_tval      = wb_trap ? wb_tval  : 32'd0;
    assign rvfi_insn      = wb_insn;
    assign rvfi_pc_rdata  = wb_pc;
    assign rvfi_pc_wdata  = wb_npc;
    assign rvfi_rd_addr   = wb_wen ? wb_rd : 5'd0;
    assign rvfi_rd_wdata  = wb_wen ? wb_result : 32'd0;
    wire   wb_ld          = !wb_trap && wb_is_load;
    wire   wb_st          = !wb_trap && wb_is_store;
    assign rvfi_mem_addr  = (wb_ld || wb_st) ? wb_addr : 32'd0;
    assign rvfi_mem_rmask = wb_ld ? wb_lanes : 4'd0;
    assign rvfi_mem_wmask = wb_st ? wb_lanes : 4'd0;
    assign rvfi_mem_rdata = wb_ld ? wb_rdata : 32'd0;
    assign rvfi_mem_wdata = wb_st ? wb_wdata : 32'd0;

    // =================================================================
    // Sequential logic
    // =================================================================
    always @(posedge clk) begin
        if (wb_wen)
            regs[wb_rd] <= wb_result;
    end

    always @(posedge clk) begin
        if (rst) begin
            ex_valid  <= 1'b0;
            mem_valid <= 1'b0;
            wb_valid  <= 1'b0;
            halted    <= 1'b0;
            trap      <= 1'b0;
        end else begin
            // ---------------- MEM -> WB
            wb_valid <= mem_valid && mem_advance;
            if (mem_valid && mem_advance) begin
                wb_pc       <= mem_pc;
                wb_insn     <= mem_insn;
                wb_npc      <= mem_npc;
                wb_rd       <= mem_rd;
                wb_rd_wen   <= mem_rd_wen;
                wb_result   <= mem_is_load ? load_val : mem_result;
                wb_is_load  <= mem_is_load;
                wb_is_store <= mem_is_store;
                wb_addr     <= {mem_addr[31:2], 2'b00};
                wb_lanes    <= mem_lanes;
                wb_wdata    <= mem_wdata & lane_mask;
                wb_rdata    <= dbus_rsp_rdata & lane_mask;
                wb_trap     <= mem_trap || mem_bus_err;
                wb_cause    <= mem_trap     ? mem_cause :
                               mem_is_load  ? CAUSE_LOAD_ACCESS : CAUSE_STORE_ACCESS;
                wb_tval     <= mem_trap     ? mem_tval : mem_addr;
            end
            if (wb_valid && wb_trap)
                trap <= 1'b1;
            if (mem_bus_err)
                halted <= 1'b1;

            // ---------------- EX -> MEM
            if (mem_advance) begin
                mem_valid <= ex_go;
                if (ex_go) begin
                    mem_pc       <= ex_pc;
                    mem_insn     <= ex_insn;
                    mem_npc      <= ex_npc;
                    mem_result   <= ex_result;
                    mem_rd       <= ex_rd;
                    mem_rd_wen   <= ex_rd_wen;
                    mem_funct3   <= ex_funct3;
                    mem_is_load  <= ex_is_load;
                    mem_is_store <= ex_is_store;
                    mem_addr     <= ex_rs1_imm;
                    mem_lanes    <= ex_lanes;
                    mem_wdata    <= dbus_req_wdata;
                    mem_trap     <= ex_trap_now;
                    mem_cause    <= ex_cause_now;
                    mem_tval     <= ex_tval_now;
                    if (ex_trap_now)
                        halted <= 1'b1;
                end
            end

            // ---------------- ID -> EX
            if (ex_advance || ex_kill) begin
                // A trap or a load-use stall puts a bubble into EX instead
                // of the instruction in ID. So does a taken jump: the fetch
                // unit withdraws its output (id_valid) while `flush` is high.
                ex_valid <= id_valid && id_advance && !ex_kill &&
                            !(ex_go && ex_trap_now);
                ex_pc        <= id_pc;
                ex_insn      <= id_insn;
                ex_rs1       <= id_rs1;
                ex_rs2       <= id_rs2;
                ex_rd        <= id_rd;
                ex_rs1v      <= id_rs1v;
                ex_rs2v      <= id_rs2v;
                ex_imm       <= id_imm;
                ex_funct3    <= id_funct3;
                ex_rd_wen    <= id_rd_wen;
                ex_is_lui    <= id_is_lui;
                ex_is_auipc  <= id_is_auipc;
                ex_is_jal    <= id_is_jal;
                ex_is_jalr   <= id_is_jalr;
                ex_is_branch <= id_is_branch;
                ex_is_load   <= id_is_load;
                ex_is_store  <= id_is_store;
                ex_is_fencei <= id_is_fencei;
                ex_alu_imm   <= id_alu_imm;
                ex_alu_alt   <= id_alu_alt;
                ex_trap      <= id_trap;
                ex_cause     <= id_fetch_err ? CAUSE_FETCH_ACCESS : CAUSE_ILLEGAL;
            end else begin
                // EX is held while MEM and WB may move on, taking the values
                // being forwarded with them. Capture those values now.
                ex_rs1v <= ex_a;
                ex_rs2v <= ex_b;
            end
        end
    end
endmodule

`default_nettype wire
