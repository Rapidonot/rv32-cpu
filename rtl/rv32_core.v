// rv32_core.v - five-stage pipelined RV32IMAC core.
//
//   IF   rv32_fetch issues the address on the instruction bus
//   ID   the instruction arrives; expand it if compressed, decode, read registers
//   EX   forward operands, ALU, resolve branches, issue the data-bus request
//   MEM  wait for the data-bus response, align load data
//   WB   write the register file; the instruction retires (rvfi_*)
//
// Both buses use a request/response protocol that suits synchronous-read
// block RAM and tolerates any number of wait states (docs/ARCHITECTURE.md).
//
// Hazards: results are forwarded from MEM and WB into EX; an instruction that
// needs the result of a load directly ahead of it waits one cycle in ID;
// jumps and branches are resolved in EX, and one that the fetch did not
// follow (see BPRED) discards the instruction behind it: one cycle lost.
//
// Traps and CSRs: an instruction commits when it leaves MEM. Up to that point
// it has changed nothing but (for a load or store) the data bus, and an
// instruction marked as trapping never reaches the bus. At commit a trapping
// instruction writes mepc/mcause/mtval and redirects the fetch to mtvec
// instead of taking effect; CSR instructions read and write the CSRs there,
// and MRET returns to mepc. All three discard every younger instruction, so
// nothing is ever executed under CSR state older than its own.
//
// Interrupts are taken like exceptions. While an enabled interrupt is pending
// the instruction in EX is marked as trapping before it can reach the data
// bus, and commits as a trap with mepc = its own pc. Which interrupt it is
// (mcause) is chosen when it commits. The three inputs are levels and must
// be synchronous to clk.
//
// With SUPERVISOR = 1 there are supervisor and user modes and Sv32 paging
// (rv32_csr.v, rv32_mmu.v; docs/ARCHITECTURE.md, "Privilege modes and
// paging"). The privilege mode, satp and the mstatus bits that govern
// memory access only change when an instruction commits, and every such
// commit discards everything younger, so the fetch and execute stages may
// use them as they are. Addresses are translated where the bus requests are
// made: the fetch address between the fetch unit and the instruction bus,
// the data address in EX. A translation that is not in the TLB makes the
// requester wait while the walker reads the page table through the data
// bus. Page faults travel with the instruction like the other exceptions.
`default_nettype none

module rv32_core #(
    parameter [31:0] RESET_PC = 32'h8000_0000,
    // Number of PMP entries, 0 to 16. Each one costs comparators on the
    // fetch address and on the data address; 0 removes PMP and its CSRs.
    parameter        PMP_ENTRIES = 4,
    // 1: MUL* take one cycle in a 33 x 33 multiplier. 0: they take 33 cycles
    // of shift-and-add in the divider's datapath (see rv32_muldiv.v).
    parameter        MUL_FAST = 1,
    // With MUL_FAST = 0: multiplier bits per cycle, 1 or 4.
    parameter        MUL_BITS = 4,
    // 1: the C extension. Instructions are 16 or 32 bits long and start at
    // any even address. 0: 16-bit encodings are illegal instructions, and a
    // jump to an address that is not a multiple of four traps (see
    // docs/ARCHITECTURE.md for what else differs).
    parameter        RVC = 1,
    // 1: JAL, and conditional branches that go backwards, are predicted
    // taken in ID and the fetch continues at their target at once, so that
    // they cost no cycle when the prediction is right. 0: every taken
    // branch and jump costs one cycle (docs/ARCHITECTURE.md, "Branch
    // prediction").
    parameter        BPRED = 1,
    // 1: supervisor and user modes, the supervisor CSRs, trap delegation,
    // SRET, SFENCE.VMA and Sv32 paging. 0: machine mode only, as small as
    // before; the board builds use this.
    parameter        SUPERVISOR = 0,
    // With SUPERVISOR = 1: translations the TLB holds (a power of two).
    parameter        TLB_ENTRIES = 16,
    // What mhartid reads: this core's number in a system of several.
    parameter [31:0] HARTID = 32'd0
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
    // zero for a read. A load or store that crosses a word boundary is made
    // as two requests, lower word first.
    output wire        dbus_req_valid,
    input  wire        dbus_req_ready,
    output wire [31:0] dbus_req_addr,
    output wire [31:0] dbus_req_wdata,
    output wire [3:0]  dbus_req_wstrb,
    input  wire        dbus_rsp_valid,
    input  wire        dbus_rsp_err,
    input  wire [31:0] dbus_rsp_rdata,
    // For testbenches: this request is the page-table walker's, not part of
    // any instruction. (Always 0 without SUPERVISOR.)
    output wire        dbus_req_ptw,

    // Several cores on one data bus (docs/MP.md). A core that is alone has
    // mp_lock_grant tied to 1 and mp_snoop_valid to 0, and is then exactly
    // the core it was without these ports.
    //  - mp_lock_req: this core is executing LR, SC or an AMO and wants
    //    the data bus to itself; it makes none of that instruction's
    //    requests, and SC does not look at the reservation, before
    //    mp_lock_grant, which must then stay until mp_lock_req falls.
    //    While one core holds the lock no other core's request may be
    //    accepted.
    //  - mp_snoop_valid: in this cycle the bus accepted another core's
    //    write to the physical word mp_snoop_word. It ends this core's
    //    reservation of that word.
    output wire        mp_lock_req,
    input  wire        mp_lock_grant,
    input  wire        mp_snoop_valid,
    input  wire [29:0] mp_snoop_word,

    // Interrupt requests: levels, synchronous to clk, held until the handler
    // removes the cause. They appear in mip as MSIP, MTIP and MEIP.
    input  wire        irq_software,
    input  wire        irq_timer,
    input  wire        irq_external,

    // Retire trace, valid for one cycle per instruction leaving WB.
    output wire        rvfi_valid,
    output wire        rvfi_trap,       // this instruction trapped: no effects
    output wire [31:0] rvfi_cause,      // value written to mcause when rvfi_trap (bit 31: interrupt)
    output wire [31:0] rvfi_tval,       // value written to mtval when rvfi_trap
    output wire        rvfi_csr_wen,    // a CSR instruction wrote ...
    output wire [11:0] rvfi_csr_addr,   // ... this CSR ...
    output wire [31:0] rvfi_csr_wdata,  // ... with this value (before WARL masking)
    output wire [31:0] rvfi_insn,
    output wire [31:0] rvfi_pc_rdata,   // pc of this instruction
    output wire [31:0] rvfi_pc_wdata,   // pc of the next one
    output wire [4:0]  rvfi_rs1_addr,   // source registers the instruction reads; 0 if it
    output wire [4:0]  rvfi_rs2_addr,   // does not read one (or reads x0), or traps
    output wire [31:0] rvfi_rs1_rdata,  // the values it used for them (after
    output wire [31:0] rvfi_rs2_rdata,  // forwarding); 0 when the address is 0
    output wire [4:0]  rvfi_rd_addr,    // 0 when no register is written
    output wire [31:0] rvfi_rd_wdata,   // 0 when rd_addr is 0
    output wire [31:0] rvfi_mem_addr,   // word-aligned; 0 when no access
    output wire [3:0]  rvfi_mem_rmask,  // byte lanes read
    output wire [3:0]  rvfi_mem_wmask,  // byte lanes written
    output wire [31:0] rvfi_mem_rdata,  // only lanes in rmask, others 0
    output wire [31:0] rvfi_mem_wdata,  // only lanes in wmask, others 0
    // The physical word addresses of the bus requests the access was made
    // as: the first (or only) one, and the second of an access that spans
    // two words. rvfi_mem_addr is the virtual address. For an instruction
    // that trapped: of the last request it made, should it have made any.
    output wire [29:0] rvfi_mem_pword1,
    output wire [29:0] rvfi_mem_pword2
);
    localparam S = SUPERVISOR != 0;

    // Trap causes, numbered as in the privileged spec's mcause.
    localparam [3:0] CAUSE_FETCH_MISALIGNED = 4'd0,
                     CAUSE_FETCH_ACCESS     = 4'd1,
                     CAUSE_ILLEGAL          = 4'd2,
                     CAUSE_BREAKPOINT       = 4'd3,
                     CAUSE_LOAD_MISALIGNED  = 4'd4,
                     CAUSE_LOAD_ACCESS      = 4'd5,
                     CAUSE_STORE_MISALIGNED = 4'd6,
                     CAUSE_STORE_ACCESS     = 4'd7,
                     CAUSE_ECALL_M          = 4'd11,
                     CAUSE_FETCH_PAGE       = 4'd12,
                     CAUSE_LOAD_PAGE        = 4'd13,
                     CAUSE_STORE_PAGE       = 4'd15;

    // =================================================================
    // Pipeline registers
    // =================================================================
    // ID/EX
    reg        ex_valid;
    reg [31:0] ex_pc, ex_insn, ex_rs1v, ex_rs2v, ex_imm;
    reg [4:0]  ex_rs1, ex_rs2, ex_rd;
    reg [2:0]  ex_funct3;
    reg        ex_rd_wen, ex_is_lui, ex_is_auipc, ex_is_jal, ex_is_jalr, ex_is_branch;
    reg        ex_is_load, ex_is_store, ex_is_fencei, ex_is_muldiv, ex_alu_imm, ex_alu_alt;
    reg        ex_is_csr, ex_csr_writes, ex_csr_imm, ex_is_mret;
    reg        ex_is_lr, ex_is_sc, ex_is_amo;
    reg        ex_is_sret, ex_is_sfence;
    // The page-table walk for this instruction's data address ended in a
    // page fault / could not read the page table.
    reg        ex_walk_pf, ex_walk_af;
    reg        ex_uses_rs1, ex_uses_rs2;    // for the retire port only
    reg        ex_pred;             // predicted taken in ID: the fetch already follows its target
    reg        ex_trap;             // already known to trap when it left ID
    reg [3:0]  ex_cause;
    reg        ex_fetch_err2;       // the fetch failed in the instruction's second parcel
    reg        ex_second;           // doing the second half of a split access
    reg        ex_req_held;         // its bus request was offered and not yet accepted

    // EX/MEM
    reg        mem_valid;
    reg [31:0] mem_pc, mem_insn, mem_npc, mem_result, mem_addr, mem_wdata;
    reg [4:0]  mem_rd;
    reg [2:0]  mem_funct3;
    reg        mem_rd_wen, mem_is_load, mem_is_store;
    reg        mem_is_csr, mem_csr_writes, mem_is_mret;
    reg        mem_is_lr, mem_is_sc, mem_is_amo;
    reg        mem_is_sret, mem_is_sfence;
    reg [29:0] mem_pword;           // physical word address of the request this half made
    reg [29:0] first_pword;         // ... and of the first half, kept like first_rdata
    reg        mem_trap;
    reg        mem_irq;             // ... because it was interrupted
    reg [3:0]  mem_cause;
    reg [31:0] mem_tval;
    reg        mem_first;           // first half of a split access: not the whole instruction
    reg        mem_second;          // second half: combine with first_rdata
    reg [31:0] first_rdata;         // what the first half of a split load read
                                    // (for an AMO: the old value of the word)

    // The reservation made by LR.W: set when an LR commits, cleared when
    // any SC commits, successful or not. Nothing else touches it; a trap
    // handler that switches context must clear it with an SC of its own.
    reg        resv_valid;
    reg [29:0] resv_word;
    reg [29:0] resv_pword;          // the physical word, for the other cores' stores

    // The source registers and the operand values an instruction used, on
    // their way to the retire port. Nothing in the core reads them: when
    // the port is left unconnected (the SoC), synthesis removes them.
    reg [4:0]  mem_rs1, mem_rs2, wb_rs1, wb_rs2;
    reg [31:0] mem_rs1v, mem_rs2v, wb_rs1v, wb_rs2v;

    // MEM/WB
    reg        wb_valid;
    reg [31:0] wb_pc, wb_insn, wb_npc, wb_result, wb_addr, wb_wdata, wb_rdata;
    reg [4:0]  wb_rd;
    reg [3:0]  wb_mask;
    reg        wb_rd_wen, wb_is_load, wb_is_store, wb_is_amo;
    reg        wb_trap, wb_irq;
    reg [3:0]  wb_cause;
    reg [31:0] wb_tval;
    reg        wb_csr_wen;
    reg [31:0] wb_csr_wdata;
    reg [29:0] wb_pword1, wb_pword2;

    reg [31:0] regs [0:31];

    // =================================================================
    // Stage movement, back to front
    // =================================================================
    // MEM holds its instruction until the data-bus response is there.
    wire mem_access  = mem_valid && !mem_trap && (mem_is_load || mem_is_store);
    wire mem_wait    = mem_access && !dbus_rsp_valid;
    wire mem_advance = !mem_wait;
    // A bus error makes the instruction in MEM trap.
    wire mem_bus_err = mem_access && dbus_rsp_valid && dbus_rsp_err;

    // Commit: the instruction in MEM leaves it in this cycle. The first
    // half of a split access is not a whole instruction and only commits if
    // it fails, as that instruction's access fault.
    wire mem_trap_any = mem_trap || mem_bus_err;
    wire mem_commit   = mem_valid && mem_advance && !(mem_first && !mem_bus_err);
    wire take_trap    = mem_commit && mem_trap_any;
    wire do_mret      = mem_commit && !mem_trap_any && mem_is_mret;
    wire do_csr       = mem_commit && !mem_trap_any && mem_is_csr;
    wire do_sret      = mem_commit && !mem_trap_any && mem_is_sret;
    wire do_sfence    = mem_commit && !mem_trap_any && mem_is_sfence;
    // Traps, MRET and CSR instructions discard everything younger and
    // restart the fetch (at mtvec, mepc, or the next instruction).
    // So do SRET (to sepc) and SFENCE.VMA (the next instruction).
    wire mem_flush    = take_trap || do_mret || do_csr || do_sret || do_sfence;
    // The same condition without waiting for the bus response, to keep a
    // younger load or store off the bus in the cycle the flush happens.
    wire mem_kills_ex = (mem_valid && (mem_trap || mem_is_mret || mem_is_csr)) || mem_bus_err ||
                        (mem_valid && (mem_is_sret || mem_is_sfence));

    wire ex_trap_now;               // the instruction in EX traps
    wire ex_split;                  // its data access crosses a word boundary
    wire ex_mem_op   = ex_is_load || ex_is_store || ex_is_amo;
    wire ex_sc_fail;                // an SC.W without a matching reservation: no store
    wire ex_access   = ex_valid && !ex_trap_now && ex_mem_op && !ex_sc_fail;
    // Two A-extension cases wait in EX for the instruction in MEM to leave:
    //  - SC.W, because the reservation it tests is updated when LR and SC
    //    commit, so it must see MEM empty to see it up to date;
    //  - the write half of an AMO, so that the value it writes is computed
    //    from the registered read data rather than straight off the bus.
    wire a_wait      = ex_valid && mem_valid && (ex_is_sc || (ex_is_amo && ex_second));
    // And the accesses of all three kinds wait for the lock on the data bus
    // when there are other cores (mp_lock_grant is 1 when there are none):
    // LR keeps it until it has committed and the reservation is made, so
    // that no store of another core falls between its read and its
    // reservation; an AMO holds it from its read to its write; SC makes its
    // request with the lock held, so that the request, once made, cannot
    // lose its reservation to another core's store and have to be taken
    // back (an SC whose reservation is gone already makes no request and
    // does not wait).
    assign mp_lock_req = (ex_valid && (ex_is_lr || ex_is_sc || ex_is_amo)) || (mem_valid && mem_is_lr);
    wire lock_wait   = (ex_is_lr || ex_is_sc || ex_is_amo) && !mp_lock_grant;
    // With paging, a data access also waits in EX while its translation is
    // being fetched, and while the page-table walker has the data bus.
    wire d_wait;
    // The request goes out only in a cycle where MEM can take the
    // instruction, so that it is issued exactly once and at most one
    // response is ever outstanding.
    wire ex_req      = ex_access && mem_advance && !mem_kills_ex && !a_wait && !d_wait;
    wire ex_wait     = ex_req && !dbus_req_ready;
    // ex_step: whatever EX is doing moves on to MEM in this cycle.
    // ex_advance: the instruction itself leaves EX, which for a split access
    // is only after its second half.
    wire ex_first    = ex_access && ex_split && !ex_second;
    wire md_wait;                   // a multiply or divide is still being computed
    wire ex_step     = mem_advance && !ex_wait && !md_wait && !a_wait && !d_wait;
    wire ex_advance  = ex_step && !ex_first;
    wire ex_kill     = mem_flush;

    wire id_valid, load_use;
    wire id_advance  = ex_advance && !load_use;

    // =================================================================
    // IF
    // =================================================================
    wire        flush, ex_flush;
    wire [31:0] flush_pc, mem_flush_pc, ex_npc;
    wire [31:0] id_pc, id_raw;
    wire        id_fetch_err, id_fetch_err2;
    wire        if_valid;
    wire        pmp_f_deny, pmp_d_deny;
    // What follows is all there in both configurations, to keep the code
    // below free of conditions, but SUPERVISOR decides which of it is used
    // (and no one reads the G, V and reserved bits of a page-table entry).
    /* verilator lint_off UNUSEDSIGNAL */
    wire [29:0] if_rsp_word;
    wire        pmp_w_deny;

    // Privilege mode and the CSR fields that govern memory access (all
    // constant without SUPERVISOR: machine mode, no translation).
    wire [1:0]  priv, st_mpp;
    wire        st_mprv, st_sum, st_mxr, st_tvm, st_tw, st_tsr, satp_mode;
    wire [21:0] satp_ppn;
    localparam [1:0] PRV_U = 2'b00, PRV_S = 2'b01, PRV_M = 2'b11;

    // The TLB and the page-table walker (rv32_mmu.v).
    wire        mmu_flush;
    wire [19:0] f_vpn, d_vpn;
    wire        f_hit, d_hit, f_walk, d_walk;
    wire [21:0] f_ppn, d_ppn;
    wire [7:0]  f_pte, d_pte;
    wire        mmu_fault, mmu_fault_data, mmu_fault_page, mmu_busy;
    wire [19:0] mmu_fault_vpn;
    wire        mmu_req_valid, mmu_grant;
    wire [31:0] mmu_req_addr;
    wire [29:0] mmu_pmp_word;

    // The fetch unit's bus: the instruction bus itself without SUPERVISOR,
    // otherwise translated in between (below).
    wire        fq_valid, fq_ready, fr_valid, fr_err;
    wire [31:0] fq_addr, fr_rdata;
    wire [29:0] f_pmp_word;
    /* verilator lint_on UNUSEDSIGNAL */
    // Declared here because the fetch instance below uses them; they are
    // assigned in the decode section. Icarus Verilog 13 rejects use before
    // declaration.
    wire        id_pred;
    wire [31:0] id_target;

    // PMP is applied to every word as it arrives from the instruction bus:
    // a word that may not be executed is treated like one that could not be
    // fetched. The PMP registers cannot change between that moment and the
    // word's use, because a CSR write flushes everything fetched.
    rv32_fetch #(.RESET_PC(RESET_PC), .RVC(RVC)) fetch (
        .clk       (clk),
        .rst       (rst),
        .flush     (flush),
        .flush_pc  (flush_pc),
        .redirect  (id_pred),
        .redirect_pc (id_target),
        .req_valid (fq_valid),
        .req_ready (fq_ready),
        .req_addr  (fq_addr),
        .rsp_valid (fr_valid),
        .rsp_err   (fr_err),
        .rsp_rdata (fr_rdata),
        .rsp_word  (if_rsp_word),
        .out_valid (if_valid),
        .out_ready (id_advance),
        .out_pc    (id_pc),
        .out_insn  (id_raw),
        .out_err   (id_fetch_err),
        .out_err2  (id_fetch_err2)
    );

    generate
        if (!S) begin : fbus_plain
            assign ibus_req_valid = fq_valid;
            assign ibus_req_addr  = fq_addr;
            assign fq_ready       = ibus_req_ready;
            assign fr_valid       = ibus_rsp_valid;
            assign fr_err         = ibus_rsp_err || pmp_f_deny;
            assign fr_rdata       = ibus_rsp_rdata;
            assign f_pmp_word     = if_rsp_word;
            assign f_vpn          = 20'd0;
            assign f_walk         = 1'b0;
        end else begin : fbus_xlate
            // Fetch addresses are translated below machine mode when satp
            // says so. The page must be executable, belong to the mode that
            // fetches (a user page is never executed in supervisor mode)
            // and have its A bit set.
            wire f_xlate   = satp_mode && priv != PRV_M;
            wire f_perm_ok = f_pte[3] && f_pte[6] && (priv == PRV_U ? f_pte[4] : !f_pte[4]);
            // In the cycle something commits that changes the mode or the
            // translation (every such commit flushes), the fetch unit
            // already asks for the new address; it is translated one cycle
            // later, when the new state is there.
            wire f_hold    = mem_flush;
            wire f_ok      = !f_xlate || (f_hit && f_perm_ok && f_ppn[21:20] == 2'b00);
            wire f_pf      = f_xlate && f_hit && !f_perm_ok;
            wire f_af      = f_xlate && f_hit && f_perm_ok && f_ppn[21:20] != 2'b00;    // beyond 4 GiB
            // The walk for this very page has just failed.
            wire f_wfault  = f_xlate && !f_hit && mmu_fault && !mmu_fault_data && mmu_fault_vpn == f_vpn;
            // A fetch that faults never reaches the bus. The fetch unit is
            // answered as a bus would, one cycle later, with an error; the
            // kind of fault travels in the data, which nothing else reads
            // in a failed word: bit 0 of each half is set for a page fault
            // and clear for an access fault (ID looks at it, id_fetch_pf).
            wire f_fake    = fq_valid && !f_hold && (f_pf || f_af || f_wfault);
            reg  fake_rsp, fake_pf;
            reg  [29:0] if_pword;       // physical word of the request on the bus, for PMP
            assign f_vpn          = fq_addr[31:12];
            assign f_walk         = fq_valid && !f_hold && f_xlate && !f_hit;
            assign ibus_req_valid = fq_valid && !f_hold && f_ok;
            assign ibus_req_addr  = f_xlate ? {f_ppn[19:0], fq_addr[11:0]} : fq_addr;
            assign fq_ready       = f_fake || (ibus_req_valid && ibus_req_ready);
            assign fr_valid       = ibus_rsp_valid || fake_rsp;
            assign fr_err         = fake_rsp || ibus_rsp_err || pmp_f_deny;
            assign fr_rdata       = fake_rsp ? (fake_pf ? 32'h0001_0001 : 32'd0) :
                                    (ibus_rsp_err || pmp_f_deny) ? 32'd0 : ibus_rsp_rdata;
            assign f_pmp_word     = if_pword;
            always @(posedge clk) begin
                if (rst) begin
                    fake_rsp <= 1'b0;
                end else begin
                    fake_rsp <= f_fake;
                    fake_pf  <= f_pf || (f_wfault && mmu_fault_page);
                    if (ibus_req_valid && ibus_req_ready)
                        if_pword <= ibus_req_addr[31:2];
                end
            end
        end
    endgenerate

    // =================================================================
    // ID
    // =================================================================
    assign id_valid = if_valid;

    // A compressed instruction is replaced by its 32-bit expansion for
    // decoding. id_insn is the instruction as it was fetched, for the retire
    // trace and for mtval: 16 bits, zero-extended, if it is compressed.
    wire        id_is_c = (RVC != 0) && id_raw[1:0] != 2'b11;
    wire [31:0] id_expanded;
    wire        id_c_illegal;
    rv32_cexpand cexpand (
        .c       (id_raw[15:0]),
        .insn    (id_expanded),
        .illegal (id_c_illegal)
    );
    wire [31:0] id_insn = id_is_c ? {16'd0, id_raw[15:0]} : id_raw;
    wire [31:0] id_dec  = id_is_c ? id_expanded : id_raw;
    wire        id_dec_illegal;
    // Privileged instructions the current mode may not execute: MRET below
    // machine mode; SRET, WFI and SFENCE.VMA in user mode, and in supervisor
    // mode when mstatus.TSR, TW and TVM respectively say so.
    wire        id_is_sret, id_is_wfi, id_is_sfence;
    wire        id_priv_illegal = S && ((id_is_mret   && priv != PRV_M) ||
                                        (id_is_sret   && (priv == PRV_U || (priv == PRV_S && st_tsr))) ||
                                        (id_is_wfi    && (priv == PRV_U || (priv == PRV_S && st_tw))) ||
                                        (id_is_sfence && (priv == PRV_U || (priv == PRV_S && st_tvm))));
    wire        id_illegal = id_dec_illegal || (id_is_c && id_c_illegal) || id_priv_illegal;

    wire        id_uses_rs1, id_uses_rs2, id_rd_wen;
    wire [4:0]  id_rs1, id_rs2, id_rd;
    wire [31:0] id_imm;
    wire [2:0]  id_funct3;
    wire        id_is_lui, id_is_auipc, id_is_jal, id_is_jalr, id_is_branch;
    wire        id_is_load, id_is_store, id_is_fencei, id_is_muldiv, id_alu_imm, id_alu_alt;
    wire        id_is_csr, id_csr_writes, id_csr_imm, id_is_ecall, id_is_ebreak, id_is_mret;
    wire        id_csr_exists;
    wire        id_is_lr, id_is_sc, id_is_amo;

    rv32_decode #(.SUPERVISOR(SUPERVISOR)) decode (
        .insn      (id_dec),
        .csr_exists(id_csr_exists),
        .is_csr    (id_is_csr),
        .csr_writes(id_csr_writes),
        .csr_imm   (id_csr_imm),
        .is_ecall  (id_is_ecall),
        .is_ebreak (id_is_ebreak),
        .is_mret   (id_is_mret),
        .is_sret   (id_is_sret),
        .is_wfi    (id_is_wfi),
        .is_sfence (id_is_sfence),
        .illegal   (id_dec_illegal),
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
        .is_muldiv (id_is_muldiv),
        .is_lr     (id_is_lr),
        .is_sc     (id_is_sc),
        .is_amo    (id_is_amo),
        .alu_imm   (id_alu_imm),
        .alu_alt   (id_alu_alt),
        .funct3    (id_funct3)
    );

    // A fetch that failed: bus error, or PMP does not allow execution there.
    wire       id_no_exec = id_fetch_err;
    wire       id_trap  = id_no_exec || id_illegal || id_is_ecall || id_is_ebreak;
    // Branch prediction, static: a JAL is always taken, a conditional
    // branch probably is if it goes backwards (the bottom of a loop). The
    // target of both is pc + immediate. EX checks the outcome and corrects
    // the fetch if the branch went the other way (see ex_flush).
    assign      id_pred   = (BPRED != 0) && id_valid && !id_trap &&
                            (id_is_jal || (id_is_branch && id_imm[31]));
    assign      id_target = id_pc + id_imm;

    // Which kind of failure a failed fetch was (see fbus_xlate): the mark
    // is in the parcel that failed.
    wire       id_fetch_pf = S && (id_fetch_err2 ? id_raw[16] : id_raw[0]);
    // ECALL: cause 8, 9 or 11 from U, S or M mode.
    wire [3:0] id_cause = id_no_exec   ? (id_fetch_pf ? CAUSE_FETCH_PAGE : CAUSE_FETCH_ACCESS) :
                          id_illegal   ? CAUSE_ILLEGAL :
                          id_is_ecall  ? (CAUSE_ECALL_M & {2'b11, priv}) : CAUSE_BREAKPOINT;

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
    // An AMO is like a load here: its result is what it read.
    assign load_use = id_valid && !id_trap && ex_valid && (ex_is_load || ex_is_amo) && !ex_trap && ex_rd != 5'd0 &&
                      ((id_uses_rs1 && id_rs1 == ex_rd) || (id_uses_rs2 && id_rs2 == ex_rd));

    // =================================================================
    // EX
    // =================================================================
    // Forwarding: the youngest older instruction that writes the register
    // wins, so MEM is checked before WB. MEM never holds a load here: the
    // load-use stall keeps a dependent instruction in ID until the load is
    // in WB.
    // (Nor the write half of an AMO, for the same reason; its read half
    // counts as a load here.)
    wire mem_fwd = mem_valid && !mem_trap && mem_rd_wen && !mem_is_load && !mem_is_csr &&
                   mem_rd != 5'd0;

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

    wire        ex_is_c    = (RVC != 0) && ex_insn[1:0] != 2'b11;
    wire [31:0] ex_pc4     = ex_pc + (ex_is_c ? 32'd2 : 32'd4);     // the next instruction
    wire [31:0] ex_pc_imm  = ex_pc + ex_imm;                 // JAL, branch, AUIPC
    wire [31:0] ex_rs1_imm = ex_a + ex_imm;                  // JALR target, data address
    wire        ex_jump    = ex_is_jal || ex_is_jalr || (ex_is_branch && ex_taken);
    wire [31:0] ex_target  = ex_is_jalr ? {ex_rs1_imm[31:1], 1'b0} : ex_pc_imm;
    assign      ex_npc     = ex_jump ? ex_target : ex_pc4;

    // Byte lanes of the data access. A byte, half or word starting at byte
    // offset 0..3 of a word covers up to eight lanes; lanes 4..7 lie in the
    // next word and are accessed by a second request.
    wire [1:0] ex_off  = ex_rs1_imm[1:0];
    wire [3:0] ex_mask = (ex_funct3[1:0] == 2'b00) ? 4'b0001 :
                         (ex_funct3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [7:0] ex_lanes8  = {4'b0000, ex_mask} << ex_off;
    wire [63:0] ex_wdata8 = {32'd0, ex_b} << {ex_off, 3'b000};
    // An AMO is two requests as well, a read and then a write, but both for
    // the same word.
    assign ex_split = ((ex_is_load || ex_is_store) && ex_lanes8[7:4] != 4'b0000) || ex_is_amo;
    wire [29:0] ex_word = ex_rs1_imm[31:2] + {29'd0, ex_second && !ex_is_amo};

    // A extension. The address of LR, SC and the AMOs must be word-aligned.
    wire ex_a_misaligned = (ex_is_lr || ex_is_sc || ex_is_amo) && ex_rs1_imm[1:0] != 2'b00;
    // SC stores only if the reservation is for this word. (a_wait holds it
    // back until the reservation is up to date.)
    assign ex_sc_fail = ex_is_sc && !(resv_valid && resv_word == ex_rs1_imm[31:2]);
    // What an AMO writes back: the old value of the word (first_rdata) and
    // rs2, combined as insn[31:27] says.
    wire        amo_lt  = (ex_insn[30] ? 1'b0 : (first_rdata[31] ^ ex_b[31])) ?
                              first_rdata[31] : (first_rdata < ex_b);    // signed unless insn[30]
    reg  [31:0] amo_wdata;
    always @* begin
        case (ex_insn[31:27])
            5'b00001: amo_wdata = ex_b;                                  // AMOSWAP
            5'b00000: amo_wdata = first_rdata + ex_b;                    // AMOADD
            5'b00100: amo_wdata = first_rdata ^ ex_b;                    // AMOXOR
            5'b01100: amo_wdata = first_rdata & ex_b;                    // AMOAND
            5'b01000: amo_wdata = first_rdata | ex_b;                    // AMOOR
            // AMOMIN[U] (insn[29] = 0) keeps the smaller, AMOMAX[U] the larger.
            default:  amo_wdata = (amo_lt ^ ex_insn[29]) ? first_rdata : ex_b;
        endcase
    end

    // Without the C extension a jump to an address that is not a multiple of
    // four traps, on the jump itself. With it every even address will do.
    // Bit 0 of a target is always zero.
    wire ex_jump_misaligned = (RVC == 0) && ex_jump && ex_target[1];

    // Interrupts. If an enabled interrupt is pending, whatever is in EX is
    // interrupted: it will commit as a trap and be executed after the
    // handler returns. The exceptions are an instruction that has already
    // put a request on the data bus (the second half of a split access, or a
    // request still waiting to be accepted, which may not be withdrawn):
    // that one completes and the next instruction is interrupted instead.
    // irq_pending depends on mstatus and mie; it is always current for the
    // instruction in EX because whatever changes those CSRs flushes EX.
    wire        irq_pending;        // mstatus.MIE and some bit of mip & mie
    wire        irq_any;            // some bit of mip & mie
    wire [3:0]  irq_code;           // the one to take: 11, 3 or 7 (0 if none)
    wire        ex_irq = ex_valid && irq_pending && !ex_second && !ex_req_held;

    // Translation of the data address (SUPERVISOR only; otherwise d_xlate
    // is 0 and the word requested is the word addressed). Data accesses are
    // made in the mode in mstatus.MPP when MPRV is set in machine mode.
    wire [1:0]  dpriv    = (priv == PRV_M && st_mprv) ? st_mpp : priv;
    wire        d_xlate  = S && satp_mode && dpriv != PRV_M;
    // The access the instruction in EX is about to request, if it is not
    // going to trap for another reason first.
    wire        d_cand   = ex_valid && ex_mem_op && !ex_sc_fail && !ex_trap && !ex_a_misaligned && !ex_irq;
    wire        d_write  = ex_is_store || ex_is_amo;
    // What the page-table entry must allow: W for a store, R for a load (X
    // will do when mstatus.MXR is set); a user page in user mode, or in
    // supervisor mode with mstatus.SUM, and only a supervisor page
    // otherwise; A set, and D for a store (nothing here sets them).
    wire        d_perm_ok = (d_write ? d_pte[2] : (d_pte[1] || (st_mxr && d_pte[3]))) &&
                            (d_pte[4] ? (dpriv == PRV_U || st_sum) : dpriv == PRV_S) &&
                            d_pte[6] && (!d_write || d_pte[7]);
    wire        d_miss    = d_xlate && d_cand && !d_hit && !ex_walk_pf && !ex_walk_af;
    // While the walker is busy the data bus is its own, except for a
    // request that EX has already offered: that one stays (bus rule 5) and
    // the walker waits for it.
    wire        d_block   = mmu_busy && !ex_req_held;
    assign      d_wait    = ex_access && (d_miss || d_block || lock_wait);
    assign      d_vpn     = ex_word[29:10];
    assign      d_walk    = d_miss && !mem_kills_ex;
    wire        ex_page_fault = d_xlate && d_cand && ((d_hit && !d_perm_ok) || ex_walk_pf);
    // The page table could not be read, or the page lies beyond 4 GiB.
    wire        ex_xlate_af   = d_xlate && d_cand && (ex_walk_af || (d_hit && d_perm_ok && d_ppn[21:20] != 2'b00));
    wire [29:0] d_pword   = d_xlate ? {d_ppn[19:0], ex_word[9:0]} : ex_word;
    // The walker's fault is for this access if it is still waiting for
    // that page.
    wire        d_wfault  = mmu_fault && mmu_fault_data && d_miss && mmu_fault_vpn == d_vpn;

    // PMP denies this load or store (the word it is about to request): it
    // becomes an access fault here, without ever reaching the bus.
    // A failing SC accesses nothing and cannot fault. An AMO needs write
    // permission from the start, and faults as a store.
    // (With paging: the physical word, once the translation is there.)
    wire        ex_pmp_fault = ex_mem_op && !ex_sc_fail && !ex_trap && !ex_a_misaligned && pmp_d_deny &&
                               (!d_xlate || (d_hit && d_perm_ok));
    wire [31:0] ex_fault_addr = ex_second ? {ex_word, 2'b00} : ex_rs1_imm;

    // An interrupt takes priority over any exception of the same instruction.
    assign ex_trap_now = ex_valid && (ex_irq || ex_trap || ex_jump_misaligned || ex_pmp_fault ||
                                      ex_a_misaligned || ex_page_fault || ex_xlate_af);
    wire [3:0]  ex_cause_now = ex_irq       ? irq_code :
                               ex_trap      ? ex_cause :
                               ex_a_misaligned ? (ex_is_load ? CAUSE_LOAD_MISALIGNED : CAUSE_STORE_MISALIGNED) :
                               ex_page_fault ? (ex_is_load ? CAUSE_LOAD_PAGE : CAUSE_STORE_PAGE) :
                               (ex_pmp_fault || ex_xlate_af) ? (ex_is_load ? CAUSE_LOAD_ACCESS : CAUSE_STORE_ACCESS) :
                                              CAUSE_FETCH_MISALIGNED;
    // mtval: the address that could not be fetched or accessed, the
    // instruction word for an illegal instruction, zero for ECALL/EBREAK and
    // for interrupts.
    wire [31:0] ex_tval_now  = ex_irq  ? 32'd0 :
                               ex_trap ? ((ex_cause == CAUSE_FETCH_ACCESS || ex_cause == CAUSE_FETCH_PAGE) ?
                                                                           ex_pc + {30'd0, ex_fetch_err2, 1'b0} :
                                          ex_cause == CAUSE_ILLEGAL      ? ex_insn : 32'd0) :
                               ex_a_misaligned ? ex_rs1_imm :
                               (ex_pmp_fault || ex_page_fault || ex_xlate_af) ? ex_fault_addr :
                               ex_target;

    // Multiply and divide. The instruction waits in EX until the result is
    // there. If it is interrupted or discarded meanwhile, the unit is told
    // that it has left and starts afresh for the next one.
    wire        md_valid = ex_valid && ex_is_muldiv && !ex_trap_now;
    wire        md_done;
    wire [31:0] md_result;
    assign      md_wait  = md_valid && !md_done;

    rv32_muldiv #(.MUL_FAST(MUL_FAST), .MUL_BITS(MUL_BITS)) muldiv (
        .clk    (clk),
        .rst    (rst),
        .valid  (md_valid),
        .leave  (ex_advance || ex_kill),
        .funct3 (ex_funct3),
        .a      (ex_a),
        .b      (ex_b),
        .done   (md_done),
        .result (md_result)
    );

    // For a CSR instruction the "result" carried to MEM is its source
    // operand (rs1 or the 5-bit immediate); the CSR itself is read there.
    wire [31:0] ex_result = ex_is_lui                ? ex_imm    :
                            ex_is_muldiv             ? md_result :
                            ex_is_auipc              ? ex_pc_imm :
                            (ex_is_jal | ex_is_jalr) ? ex_pc4    :
                            ex_is_csr                ? (ex_csr_imm ? {27'd0, ex_rs1} : ex_a) :
                            ex_is_sc                 ? {31'd0, ex_sc_fail} :    // 0: stored
                                                       alu_y;

    // The page-table walker reads through the data bus when EX is not
    // using it and no response is outstanding (MEM is not waiting for one).
    assign mmu_grant      = mmu_req_valid && mem_advance && !ex_req;
    assign dbus_req_ptw   = mmu_grant;
    assign dbus_req_valid = ex_req || mmu_grant;
    assign dbus_req_addr  = mmu_grant ? mmu_req_addr : {d_pword, 2'b00};
    wire   ex_amo_write   = ex_is_amo && ex_second;
    assign dbus_req_wstrb = mmu_grant    ? 4'b0000 :
                            ex_amo_write ? 4'b1111 :
                            !ex_is_store ? 4'b0000 :
                            ex_second    ? ex_lanes8[7:4] : ex_lanes8[3:0];
    // A read carries zero as write data. Nothing reads it, but a request
    // that is not accepted must stay as it is (rule 5 of the bus protocol),
    // and what would otherwise be here is not stable: a load has no rs2,
    // yet ex_b follows whatever register its immediate happens to name,
    // and that register may be written by the instruction in front.
    assign dbus_req_wdata = (dbus_req_wstrb == 4'b0000) ? 32'd0 :
                            ex_is_amo ? amo_wdata :
                            ex_second ? ex_wdata8[63:32] : ex_wdata8[31:0];

    // What EX holds moves to MEM this cycle / the instruction leaves EX this
    // cycle; neither if it is being killed.
    wire ex_go_step = ex_valid && ex_step    && !ex_kill;
    wire ex_go      = ex_valid && ex_advance && !ex_kill;

    // Redirect the fetch when an instruction leaves EX and the fetch is not
    // where it should be: a jump or taken branch that was not predicted
    // (to its target), or a branch predicted taken that is not (to the next
    // instruction); ex_npc is right in both cases. FENCE.I refetches the
    // instructions behind it, which may have been fetched before an older
    // store changed them.
    assign ex_flush = ex_go && !ex_trap_now && ((ex_jump != ex_pred) || ex_is_fencei);

    // A flush from MEM is older than one from EX and wins.
    assign flush    = mem_flush || ex_flush;
    assign flush_pc = mem_flush ? mem_flush_pc : ex_npc;

    // =================================================================
    // MEM
    // =================================================================
    // Load data: the word just read, or for a split load both words, moved
    // down so that the addressed byte is byte 0.
    wire [31:0] load_lo = mem_second ? first_rdata : dbus_rsp_rdata;
    wire [23:0] load_hi = mem_second ? dbus_rsp_rdata[23:0] : 24'd0;
    reg  [31:0] load_raw;
    always @* begin
        case (mem_addr[1:0])
            2'd0:    load_raw = load_lo;
            2'd1:    load_raw = {load_hi[7:0],  load_lo[31:8]};
            2'd2:    load_raw = {load_hi[15:0], load_lo[31:16]};
            default: load_raw = {load_hi[23:0], load_lo[31:24]};
        endcase
    end
    reg  [31:0] load_val;
    always @* begin
        case (mem_funct3)
            3'b000:  load_val = {{24{load_raw[7]}},  load_raw[7:0]};
            3'b001:  load_val = {{16{load_raw[15]}}, load_raw[15:0]};
            3'b100:  load_val = {24'd0, load_raw[7:0]};
            3'b101:  load_val = {16'd0, load_raw[15:0]};
            default: load_val = load_raw;
        endcase
    end
    // For the retire trace: the bytes accessed, zero-extended.
    wire [3:0]  mem_mask  = (mem_funct3[1:0] == 2'b00) ? 4'b0001 :
                            (mem_funct3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [31:0] byte_mask = {{8{mem_mask[3]}}, {8{mem_mask[2]}}, {8{mem_mask[1]}}, {8{mem_mask[0]}}};
    // The address of the word the failing request was for: the access
    // address itself, or the start of the next word for a second half.
    wire [31:0] mem_fault_addr = (mem_second && !mem_is_amo) ? {mem_addr[31:2] + 30'd1, 2'b00} : mem_addr;

    // ----------------------------------------------------------- CSRs
    wire [31:0] csr_rdata_m, pmp_rdata, trap_vector, mepc;
    wire        csr_is_pmp = mem_insn[31:22] == 10'b0011_1010_00 || mem_insn[31:24] == 8'h3b;
    wire [31:0] csr_rdata  = csr_is_pmp ? pmp_rdata : csr_rdata_m;
    // CSRRW writes the operand, CSRRS sets its bits, CSRRC clears them.
    wire [31:0] csr_wdata = (mem_funct3[1:0] == 2'b01) ? mem_result :
                            (mem_funct3[1:0] == 2'b10) ? (csr_rdata |  mem_result) :
                                                         (csr_rdata & ~mem_result);
    wire        csr_wen   = do_csr && mem_csr_writes;

    // The cause of an interrupt is the highest-priority one pending now, at
    // commit, which may be a different one from when the instruction was
    // marked a cycle or more ago. Should the request have gone away since
    // (a source that does not hold its level), the cause seen in EX is used.
    wire [3:0]  trap_cause = (mem_irq && irq_any) ? irq_code  :
                             mem_trap             ? mem_cause :
                             (mem_is_load && !mem_is_amo) ? CAUSE_LOAD_ACCESS : CAUSE_STORE_ACCESS;
    wire [31:0] trap_tval  = mem_trap    ? mem_tval : mem_fault_addr;

    // The TLB forgets everything at SFENCE.VMA and when satp is written.
    assign mmu_flush = do_sfence || (csr_wen && mem_insn[31:20] == 12'h180);
    generate
        if (S) begin : paging
            rv32_mmu #(.ENTRIES(TLB_ENTRIES)) mmu (
                .clk        (clk),
                .rst        (rst),
                .flush      (mmu_flush),
                .kill       (mem_flush),
                .satp_ppn   (satp_ppn),
                .f_vpn      (f_vpn),
                .f_hit      (f_hit),
                .f_ppn      (f_ppn),
                .f_pte      (f_pte),
                .d_vpn      (d_vpn),
                .d_hit      (d_hit),
                .d_ppn      (d_ppn),
                .d_pte      (d_pte),
                .f_walk     (f_walk),
                .d_walk     (d_walk),
                .fault      (mmu_fault),
                .fault_data (mmu_fault_data),
                .fault_page (mmu_fault_page),
                .fault_vpn  (mmu_fault_vpn),
                .busy       (mmu_busy),
                .req_valid  (mmu_req_valid),
                .req_addr   (mmu_req_addr),
                .req_ready  (mmu_grant && dbus_req_ready),
                .rsp_valid  (dbus_rsp_valid),
                .rsp_err    (dbus_rsp_err),
                .rsp_rdata  (dbus_rsp_rdata),
                .pmp_word   (mmu_pmp_word),
                .pmp_deny   (pmp_w_deny)
            );
        end else begin : no_paging
            assign f_hit = 1'b0;
            assign f_ppn = 22'd0;
            assign f_pte = 8'd0;
            assign d_hit = 1'b0;
            assign d_ppn = 22'd0;
            assign d_pte = 8'd0;
            assign mmu_fault      = 1'b0;
            assign mmu_fault_data = 1'b0;
            assign mmu_fault_page = 1'b0;
            assign mmu_fault_vpn  = 20'd0;
            assign mmu_busy       = 1'b0;
            assign mmu_req_valid  = 1'b0;
            assign mmu_req_addr   = 32'd0;
            assign mmu_pmp_word   = 30'd0;
        end
    endgenerate

    rv32_pmp #(.ENTRIES(PMP_ENTRIES)) pmp (
        .clk       (clk),
        .rst       (rst),
        .csr_addr  (mem_insn[31:20]),
        .csr_rdata (pmp_rdata),
        .csr_wen   (csr_wen),
        .csr_wdata (csr_wdata),
        .f_word    (f_pmp_word),
        .f_mmode   (priv == PRV_M),
        .f_deny    (pmp_f_deny),
        .d_word    (d_pword),
        .d_write   (ex_is_store || ex_is_amo),
        .d_mmode   (dpriv == PRV_M),
        .d_deny    (pmp_d_deny),
        .w_word    (mmu_pmp_word),
        .w_deny    (pmp_w_deny)
    );

    wire [31:0] sepc;
    rv32_csr #(.HAS_PMP(PMP_ENTRIES != 0), .RVC(RVC), .SUPERVISOR(SUPERVISOR), .HARTID(HARTID)) csr (
        .clk          (clk),
        .rst          (rst),
        .chk_addr     (id_dec[31:20]),
        .chk_exists   (id_csr_exists),
        .addr         (mem_insn[31:20]),
        .rdata        (csr_rdata_m),
        .wen          (csr_wen),
        .wdata        (csr_wdata),
        .instr_commit (mem_commit && !mem_trap_any),
        .trap_take    (take_trap),
        .trap_epc     (mem_pc),
        .trap_interrupt (mem_irq),
        .trap_code    ({1'b0, trap_cause}),
        .trap_tval    (trap_tval),
        .mret_take    (do_mret),
        .sret_take    (do_sret),
        .irq_software (irq_software),
        .irq_timer    (irq_timer),
        .irq_external (irq_external),
        .irq_pending  (irq_pending),
        .irq_any      (irq_any),
        .irq_code     (irq_code),
        .trap_vector  (trap_vector),
        .mepc_out     (mepc),
        .sepc_out     (sepc),
        .priv         (priv),
        .st_mpp       (st_mpp),
        .st_mprv      (st_mprv),
        .st_sum       (st_sum),
        .st_mxr       (st_mxr),
        .st_tvm       (st_tvm),
        .st_tw        (st_tw),
        .st_tsr       (st_tsr),
        .satp_mode    (satp_mode),
        .satp_ppn     (satp_ppn)
    );

    assign mem_flush_pc = take_trap ? trap_vector :
                          do_sret   ? sepc :
                          do_mret   ? mepc : mem_npc;

    // =================================================================
    // WB and retire
    // =================================================================
    assign rvfi_valid     = wb_valid;
    assign rvfi_trap      = wb_trap;
    assign rvfi_cause     = wb_trap ? {wb_irq, 27'd0, wb_cause} : 32'd0;
    assign rvfi_csr_wen   = wb_csr_wen;
    assign rvfi_csr_addr  = wb_csr_wen ? wb_insn[31:20] : 12'd0;
    assign rvfi_csr_wdata = wb_csr_wen ? wb_csr_wdata : 32'd0;
    assign rvfi_tval      = wb_trap ? wb_tval  : 32'd0;
    assign rvfi_insn      = wb_insn;
    assign rvfi_pc_rdata  = wb_pc;
    assign rvfi_pc_wdata  = wb_npc;
    // An instruction that traps has read nothing as far as anyone can tell
    // (and what EX held for it may be stale: there is no load-use stall for
    // an instruction already known to trap).
    assign rvfi_rs1_addr  = wb_trap ? 5'd0  : wb_rs1;
    assign rvfi_rs2_addr  = wb_trap ? 5'd0  : wb_rs2;
    assign rvfi_rs1_rdata = wb_trap ? 32'd0 : wb_rs1v;
    assign rvfi_rs2_rdata = wb_trap ? 32'd0 : wb_rs2v;
    assign rvfi_rd_addr   = wb_wen ? wb_rd : 5'd0;
    assign rvfi_rd_wdata  = wb_wen ? wb_result : 32'd0;
    wire   wb_ld          = !wb_trap && (wb_is_load || wb_is_amo);
    wire   wb_st          = !wb_trap && wb_is_store;
    assign rvfi_mem_addr  = (wb_ld || wb_st) ? wb_addr : 32'd0;
    assign rvfi_mem_rmask = wb_ld ? wb_mask : 4'd0;
    assign rvfi_mem_wmask = wb_st ? wb_mask : 4'd0;
    assign rvfi_mem_rdata = wb_ld ? wb_rdata : 32'd0;
    assign rvfi_mem_wdata = wb_st ? wb_wdata : 32'd0;
    assign rvfi_mem_pword1 = wb_pword1;
    assign rvfi_mem_pword2 = wb_pword2;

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
            ex_second <= 1'b0;
            ex_req_held <= 1'b0;
            resv_valid <= 1'b0;
            ex_walk_pf <= 1'b0;
            ex_walk_af <= 1'b0;
        end else begin
            ex_req_held <= ex_wait;

            // Another core's store to the reserved word ends the
            // reservation. (An LR committing in this same cycle holds the
            // lock, so nothing is snooped then.)
            if (mp_snoop_valid && mp_snoop_word == resv_pword)
                resv_valid <= 1'b0;

            // ---------------- MEM -> WB
            wb_valid <= mem_commit;
            if (mem_valid && mem_advance && mem_first) begin
                first_rdata <= dbus_rsp_rdata;
                first_pword <= mem_pword;
            end
            if (mem_commit && !mem_trap_any) begin
                if (mem_is_lr) begin
                    resv_valid <= 1'b1;
                    resv_word  <= mem_addr[31:2];
                    resv_pword <= mem_pword;
                end else if (mem_is_sc) begin
                    resv_valid <= 1'b0;
                end
            end
            if (mem_commit) begin
                wb_pc       <= mem_pc;
                wb_insn     <= mem_insn;
                wb_npc      <= mem_flush ? mem_flush_pc : mem_npc;
                wb_rs1      <= mem_rs1;
                wb_rs2      <= mem_rs2;
                wb_rs1v     <= mem_rs1v;
                wb_rs2v     <= mem_rs2v;
                wb_rd       <= mem_rd;
                wb_rd_wen   <= mem_rd_wen;
                // (At an AMO's commit mem_is_load is clear: it is the write
                // half that commits. load_val is then the word read first.)
                wb_result   <= (mem_is_load || mem_is_amo) ? load_val :
                               mem_is_csr  ? csr_rdata : mem_result;
                wb_is_amo   <= mem_is_amo;
                wb_csr_wen  <= csr_wen;
                wb_csr_wdata <= csr_wdata;
                wb_is_load  <= mem_is_load;
                wb_is_store <= mem_is_store;
                wb_addr     <= mem_addr;
                wb_mask     <= mem_mask;
                wb_wdata    <= mem_wdata & byte_mask;
                wb_rdata    <= load_raw & byte_mask;
                wb_trap     <= mem_trap_any;
                wb_irq      <= mem_irq;
                wb_cause    <= trap_cause;
                wb_tval     <= trap_tval;
                wb_pword1   <= mem_second ? first_pword : mem_pword;
                wb_pword2   <= mem_pword;
            end

            // ---------------- EX -> MEM
            if (mem_advance) begin
                mem_valid <= ex_go_step;
                if (ex_go_step) begin
                    mem_pc       <= ex_pc;
                    mem_insn     <= ex_insn;
                    mem_npc      <= ex_npc;
                    mem_rs1      <= ex_uses_rs1 ? ex_rs1 : 5'd0;
                    mem_rs2      <= ex_uses_rs2 ? ex_rs2 : 5'd0;
                    mem_rs1v     <= (ex_uses_rs1 && ex_rs1 != 5'd0) ? ex_a : 32'd0;
                    mem_rs2v     <= (ex_uses_rs2 && ex_rs2 != 5'd0) ? ex_b : 32'd0;
                    mem_result   <= ex_result;
                    mem_rd       <= ex_rd;
                    mem_rd_wen   <= ex_rd_wen;
                    mem_funct3   <= ex_funct3;
                    // An AMO is a load in MEM for its first half and a
                    // store for its second. A failing SC is neither.
                    mem_is_load  <= ex_is_load  || (ex_is_amo && !ex_second);
                    mem_is_store <= (ex_is_store && !ex_sc_fail) || ex_amo_write;
                    mem_is_lr    <= ex_is_lr;
                    mem_is_sc    <= ex_is_sc;
                    mem_is_amo   <= ex_is_amo;
                    mem_addr     <= ex_rs1_imm;
                    mem_wdata    <= ex_is_amo ? amo_wdata : ex_b;
                    mem_first    <= ex_first;
                    mem_second   <= ex_second;
                    mem_trap     <= ex_trap_now;
                    mem_irq      <= ex_irq;
                    mem_cause    <= ex_cause_now;
                    mem_tval     <= ex_tval_now;
                    mem_is_csr     <= ex_is_csr;
                    mem_csr_writes <= ex_csr_writes;
                    mem_is_mret    <= ex_is_mret;
                    mem_is_sret    <= ex_is_sret;
                    mem_is_sfence  <= ex_is_sfence;
                    mem_pword      <= d_pword;
                end
            end

            // ---------------- a failed page-table walk for the access in EX
            if (ex_advance || ex_kill) begin
                ex_walk_pf <= 1'b0;
                ex_walk_af <= 1'b0;
            end else if (d_wfault) begin
                ex_walk_pf <= mmu_fault_page;
                ex_walk_af <= !mmu_fault_page;
            end

            // ---------------- split accesses
            if (ex_advance || ex_kill)
                ex_second <= 1'b0;
            else if (ex_go_step && ex_first)
                ex_second <= 1'b1;

            // ---------------- ID -> EX
            if (ex_advance || ex_kill) begin
                // A load-use stall puts a bubble into EX instead of the
                // instruction in ID. So does any flush: the fetch unit
                // withdraws its output (id_valid) while `flush` is high.
                ex_valid <= id_valid && id_advance;
                ex_pc        <= id_pc;
                ex_insn      <= id_insn;
                ex_rs1       <= id_rs1;
                ex_rs2       <= id_rs2;
                ex_rd        <= id_rd;
                ex_uses_rs1  <= id_uses_rs1;
                ex_uses_rs2  <= id_uses_rs2;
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
                ex_is_muldiv <= id_is_muldiv;
                ex_alu_imm   <= id_alu_imm;
                ex_alu_alt   <= id_alu_alt;
                ex_is_csr    <= id_is_csr;
                ex_csr_writes <= id_csr_writes;
                ex_csr_imm   <= id_csr_imm;
                ex_is_mret   <= id_is_mret;
                ex_is_sret   <= id_is_sret;
                ex_is_sfence <= id_is_sfence;
                ex_is_lr     <= id_is_lr;
                ex_is_sc     <= id_is_sc;
                ex_is_amo    <= id_is_amo;
                ex_pred      <= id_pred;
                ex_trap      <= id_trap;
                ex_cause     <= id_cause;
                ex_fetch_err2 <= id_fetch_err2;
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
