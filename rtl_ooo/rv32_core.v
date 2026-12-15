// rtl_ooo/rv32_core.v - the out-of-order core (roadmap X1; docs/OOO.md).
//
// The module is called rv32_core and has the ports and parameters of the
// pipeline (rtl/rv32_core.v), so that every testbench and the SoC take
// either: a build reads this file instead of that one, and everything else
// of rtl/ (fetch, decode, ALU, multiplier, CSRs, MMU, PMP), which this core
// uses unchanged. The privileged architecture is therefore the pipeline's
// by construction: the same rv32_csr, rv32_mmu and rv32_pmp.
//
// Up to four instructions a cycle are renamed and up to four retired
// (DISPATCH_W, RETIRE_W); in between they execute as their operands
// arrive.
//
//   front     ooo_fetch (an instruction cache, up to four instructions a
//             cycle) or the pipeline's rv32_fetch (OWN_FETCH); the
//             pipeline's decode, once for each; prediction by ooo_bpred
//   rename    32 registers onto NP physical ones (rat, free list); an
//             entry in the reorder buffer (rob); for most instructions an
//             entry in the issue queue (iq)
//   execute   out of the issue queue, oldest ready first of its kind:
//               - ALU, branches and jumps: one cycle; 1 + MORE_ALUS
//                 ALUs, the first of which does the branches and jumps
//               - divide: rv32_muldiv, one at a time; multiply: ooo_mul, a
//                 pipeline (OOO_MULP; 0: rv32_muldiv for both)
//               - loads: speculatively, if the address is in the TLB, is
//                 allowed, and lies where reading has no side effect
//                 (SPEC_BASE/SPEC_MASK): from an older store still in the
//                 buffer that covers it, else from the data cache
//                 (ooo_dcache.v), else from the bus. Never past an
//                 older store whose address is not known.
//               - stores: only "captured" here (address translated, data
//                 kept), for the loads behind them
//   retire    at the head of the reorder buffer, in order. Here, and only
//             here, happens everything that cannot be taken back: stores
//             are written; loads that could not be done speculatively
//             are done (a TLB miss, a fault, two words, a device); LR, SC
//             and the AMOs; CSR instructions, returns, SFENCE.VMA,
//             FENCE.I; traps and interrupts. This part is the pipeline's
//             EX and MEM stages again, one instruction at a time.
//
// Recovery is one mechanism: when an instruction retires that the
// instructions behind it must not have followed (a mispredicted branch or
// jump, a trap, anything that changes CSRs or translations), everything
// younger is dropped, the rename table goes back to the retired one
// (crat), and the fetch restarts. A mispredicted branch or jump does not
// wait for that (EARLY): when it executes, the entries younger than it
// are taken out of the buffer and the queue, the rename table is put back
// by undoing them youngest first (each entry knows which register its
// destination had before), and the fetch restarts at the real target.
//
// What speculation may touch: physical registers, the TLB (never: only
// retiring instructions ask for page-table walks for data), and the data
// bus with reads inside the SPEC region (whose answers the data cache
// keeps: they are memory's words, whoever asked). Requests on the data bus still
// come one at a time, and one that was offered is offered until accepted
// (bus rules 3 and 5); a speculative read that is no longer wanted is
// completed and its answer dropped.
`default_nettype none

// The parts of the branch predictor (docs/OOO.md, "Branch prediction") can
// be left out one by one from the command line, to measure what each
// gains: -DOOO_BP_TAGE=0 and so on. (Not parameters of the testbenches,
// which the pipeline shares.)
`ifndef OOO_BP_TAGE
`define OOO_BP_TAGE 1
`endif
`ifndef OOO_BP_RAS
`define OOO_BP_RAS 1
`endif
`ifndef OOO_BP_IND
`define OOO_BP_IND 1
`endif
// 1: the core's own fetch unit with its instruction cache
// (rtl_ooo/ooo_fetch.v); 0: the pipeline's (rtl/rv32_fetch.v).
`ifndef OOO_FETCH
`define OOO_FETCH 1
`endif
// How many instructions may be renamed in one cycle (1 to 4; more than
// one needs the core's own fetch unit).
`ifndef OOO_DISPATCH_W
`define OOO_DISPATCH_W 4
`endif
// ALUs besides the one that also does branches and jumps (0 to 2).
`ifndef OOO_MORE_ALUS
`define OOO_MORE_ALUS 2
`endif
// How many instructions may retire in one cycle (1 to 8).
`ifndef OOO_RETIRE_W
`define OOO_RETIRE_W 4
`endif
// 1: loads look in the data cache (rtl_ooo/ooo_dcache.v) before they go
// to the bus.
`ifndef OOO_DCACHE
`define OOO_DCACHE 1
`endif
// Reorder buffer entries, as a power of two (64 since the thirty-first
// run: docs/OOO.md, "A larger window").
// Physical registers, as a power of two (64 or 128: the reset loops are
// written for Verilator up to 128), and issue queue entries (a power of
// two). With 64 registers and a buffer of 64 the buffer holds as many
// instructions as there are registers, and the free list can run out
// before the buffer is full: `make ooo` has such a build (ooo-rob64), for
// the checks that never bind with the default sizes, and one with the
// sizes of before (ooo-small: 32, 64, 16), where the buffer and the queue
// are full far more often.
`ifndef OOO_PREG_BITS
`define OOO_PREG_BITS 7
`endif
`ifndef OOO_IQ_SIZE
`define OOO_IQ_SIZE 32
`endif
`ifndef OOO_ROB_BITS
`define OOO_ROB_BITS 6
`endif
// 1: a mispredicted branch or jump is acted on when it executes; 0: only
// when it retires (the mechanism that traps and the instructions done at
// the head use anyway). `make ooo` has a build with 0: only there does an
// instruction that retires normally drop instructions that are behind it
// in the buffer, already executed.
// Lines of the data cache, as a power of two (docs/OOO.md, "The data
// cache"; 9: 16 KiB, what every figure of this core was measured with
// unless it says otherwise).
`ifndef OOO_DC_BITS
`define OOO_DC_BITS 9
`endif
// Cycles the memory model adds to every answer on the instruction and
// data buses (docs/OOO.md, "A memory with a latency"). Every figure of
// this core says which value it was measured with.
`ifndef OOO_MEM_LAT
`define OOO_MEM_LAT 0
`endif
// Entries of the store buffer (docs/OOO.md, "The store buffer"), a power
// of two; 0: none, every store is written to the bus before it retires.
`ifndef OOO_SB
`define OOO_SB 8
`endif
// 1: a second store may retire in a cycle, from behind the head of the
// reorder buffer into the store buffer (docs/OOO.md, "A second store a
// cycle"); 0: stores retire as the head only, one a cycle, as before.
`ifndef OOO_ST2
`define OOO_ST2 1
`endif
// 1: a load that misses the data cache brings the rest of its line of
// eight words behind it (docs/OOO.md, "The refill of a line"); 0: only
// its own word, as before.
`ifndef OOO_DC_REFILL
`define OOO_DC_REFILL 1
`endif
// How many lines may be on their way at a time (1 to 4), and whether a
// store whose address is known and whose line the cache has nothing of
// has it fetched (docs/OOO.md, "Several refills at a time"): 0 no, 1 the
// whole line, 2 the store's own word only (the default since the
// thirty-first run: one word shows the line is memory, which is all the
// store needs to go into the store buffer; "A larger window").
`ifndef OOO_DC_FILLS
`define OOO_DC_FILLS 4
`endif
`ifndef OOO_DC_STFILL
`define OOO_DC_STFILL 2
`endif
// 1: a stride prefetcher starts refills ahead of loads and stores that
// walk through memory in equal steps (docs/OOO.md, "The prefetcher");
// OOO_DC_PF_SHIFT: how far ahead, as a power of two of steps.
`ifndef OOO_DC_PF
`define OOO_DC_PF 1
`endif
`ifndef OOO_DC_PF_SHIFT
`define OOO_DC_PF_SHIFT 4
`endif
// 1: the fetch unit asks for the words of a line one behind the other
// without waiting for each answer (rtl_ooo/ooo_fetch.v, PIPE); 0: one
// request at a time.
`ifndef OOO_IC_PIPE
`define OOO_IC_PIPE 1
`endif
`ifndef OOO_EARLY
`define OOO_EARLY 1
`endif
// 1: the group renamed in a cycle goes on behind a branch that is
// predicted not taken (up to the next branch or jump: there is still one
// prediction a cycle); 0: it ends behind every branch.
// OOO_L2: a second-level cache behind both first-level caches
// (rtl_ooo/ooo_l2.v; docs/OOO.md, "The second level"). 0: none.
// OOO_L2_BITS: 2^n lines of 32 bytes. OOO_L2_LAT: a read answered from it
// is answered that many cycles + 1 after the request.
`ifndef OOO_L2
`define OOO_L2 0
`endif
`ifndef OOO_L2_BITS
`define OOO_L2_BITS 13
`endif
`ifndef OOO_L2_LAT
`define OOO_L2_LAT 3
`endif
// OOO_L2S (defined or not; several cores only): the second level is not
// in the core but one cache on the bus the cores share (rtl_ooo/ooo_l2s.v;
// docs/OOO.md, "A second level the cores share"). The core then has two
// more ports, by which each answer says whether that cache gave it, and
// hands itself such an answer OOO_L2_LAT cycles after it came, any other
// OOO_MEM_LAT cycles after (rtl_ooo/ooo_memlat2.v). Not with OOO_L2.
`ifndef OOO_PAST_NT
`define OOO_PAST_NT 1
`endif
// 1: a branch target buffer in the fetch unit (rtl_ooo/ooo_fetch.v;
// docs/OOO.md, "The branch target buffer"): its lookups go on at a jump's
// target before the jump is decoded, and the group renamed in a cycle
// goes on behind a jump that was followed to where it is predicted to
// go. 0: none. OOO_BTB_BITS: 2^n entries.
`ifndef OOO_BTB
`define OOO_BTB 1
`endif
`ifndef OOO_BTB_BITS
`define OOO_BTB_BITS 10
`endif
// The multiplier (rtl_ooo/ooo_mul.v; docs/OOO.md, "The multiplier"): n > 0:
// multiplications go through a pipeline of n cycles that takes a new one
// every cycle, whatever MUL_FAST and MUL_BITS say; divisions stay with
// rv32_muldiv. 0: both in rv32_muldiv, one at a time, as in X1.
`ifndef OOO_MULP
`define OOO_MULP 3
`endif
// Loads past stores whose address is not known yet (docs/OOO.md, "Loads
// past stores"): 1: a load goes ahead of them unless the table of loads
// that were wrong before says wait; a store whose address then turns out
// to be the load's has the load made again when it retires, and what is
// behind it dropped. 0: every load waits for every older store's address.
`ifndef OOO_MDP
`define OOO_MDP 1
`endif
// A second load a cycle (docs/OOO.md, "A second load a cycle"): 1: the
// oldest ready load that the memory port has not taken is answered in
// the same cycle if the data cache has its word or an older store in
// the reorder buffer covers it; it never goes to the bus. 0: one load
// or store address a cycle, as until the twenty-eighth run.
`ifndef OOO_LD2
`define OOO_LD2 1
`endif
// The table has 2^OOO_MDP_BITS bits and is emptied every
// 2^OOO_MDP_CLEAR cycles.
`ifndef OOO_MDP_BITS
`define OOO_MDP_BITS 6
`endif
`ifndef OOO_MDP_CLEAR
`define OOO_MDP_CLEAR 15
`endif

module rv32_core #(
    parameter [31:0] RESET_PC = 32'h8000_0000,
    parameter        PMP_ENTRIES = 4,
    parameter        MUL_FAST = 1,
    parameter        MUL_BITS = 4,
    parameter        RVC = 1,
    parameter        BPRED = 1,
    parameter        SUPERVISOR = 0,
    parameter        TLB_ENTRIES = 16,
    // Reorder buffer entries (2^ROB_BITS), physical registers (2^PREG_BITS,
    // more than 32), issue queue entries.
    parameter        ROB_BITS = `OOO_ROB_BITS,
    parameter        PREG_BITS = `OOO_PREG_BITS,
    parameter        IQ_SIZE = `OOO_IQ_SIZE,
    // 1: a mispredicted branch or jump is acted on when it executes; 0:
    // when it retires.
    parameter        EARLY = `OOO_EARLY,
    // Branch prediction beyond the pipeline's static rule (all of it only
    // if BPRED is on): the direction of branches by TAGE, returns by a
    // stack of 2^RAS_BITS return addresses, other indirect jumps by a
    // table of targets. GH bits of branch history are kept.
    parameter        BP_TAGE = `OOO_BP_TAGE,
    parameter        BP_RAS  = `OOO_BP_RAS,
    parameter        BP_IND  = `OOO_BP_IND,
    parameter        RAS_BITS = 4,
    // Instructions retired in one cycle, at most (docs/OOO.md, "Retiring
    // several"). The retire port shows the first; the others are on
    // wbx_*, for testbenches.
    parameter        RETIRE_W = `OOO_RETIRE_W,
    // The front end (docs/OOO.md, "The front end"): the core's own fetch
    // unit with a cache of 2^IC_BITS lines of 32 bytes, or the pipeline's.
    parameter        OWN_FETCH = `OOO_FETCH,
    // Instructions renamed in one cycle, at most (docs/OOO.md, "Renaming
    // several").
    parameter        DISPATCH_W = `OOO_DISPATCH_W,
    // ALUs besides the first: these do arithmetic only, not branches or
    // jumps (0 to 2).
    parameter        MORE_ALUS = `OOO_MORE_ALUS,
    parameter        IC_BITS = 9,
    // The data cache (docs/OOO.md, "The data cache"): 2^DC_BITS lines of
    // 32 bytes, or none.
    parameter        DCACHE = `OOO_DCACHE,
    parameter        DC_BITS = `OOO_DC_BITS,
    // The memory model: every answer on either bus reaches the core this
    // many cycles later than the bus gives it (rtl_ooo/ooo_memlat.v). 0: a
    // memory that answers in the cycle after the request, as the SoC's
    // and the testbench's do.
    parameter        MEM_LAT = `OOO_MEM_LAT,
    // The store buffer: stores that have retired and are not yet on the
    // bus (a power of two; 0: none).
    parameter        SB = `OOO_SB,
    // A second store a cycle into it, from behind the head (needs SB).
    parameter        ST2 = `OOO_ST2,
    parameter        DC_REFILL = `OOO_DC_REFILL,
    parameter        DC_FILLS = `OOO_DC_FILLS,
    parameter        DC_STFILL = `OOO_DC_STFILL,
    parameter        DC_PF = `OOO_DC_PF,
    parameter        DC_PF_SHIFT = `OOO_DC_PF_SHIFT,
    parameter        IC_PIPE = `OOO_IC_PIPE,
    parameter        L2 = `OOO_L2,
    parameter        L2_BITS = `OOO_L2_BITS,
    parameter        L2_LAT = `OOO_L2_LAT,
    parameter        PAST_NT = `OOO_PAST_NT,
    parameter        BTB = `OOO_BTB,
    parameter        BTB_BITS = `OOO_BTB_BITS,
    parameter        MULP = `OOO_MULP,
    parameter        MDP = `OOO_MDP,
    parameter        LD2 = `OOO_LD2,
    parameter        MDP_BITS = `OOO_MDP_BITS,
    parameter        MDP_CLEAR = `OOO_MDP_CLEAR,
    parameter        GH = 64,
    // Where a load may be made before it is known to retire: physical
    // addresses a with (a & SPEC_MASK) == SPEC_BASE. That must be memory:
    // reading it changes nothing.
    parameter [31:0] SPEC_BASE = 32'h8000_0000,
    parameter [31:0] SPEC_MASK = 32'hf000_0000,
    // What mhartid reads: this core's number in a system of several.
    parameter [31:0] HARTID = 32'd0
) (
    input  wire        clk,
    input  wire        rst,

    output wire        ibus_req_valid,
    input  wire        ibus_req_ready,
    output wire [31:0] ibus_req_addr,
    input  wire        ibus_rsp_valid,
    input  wire        ibus_rsp_err,
    input  wire [31:0] ibus_rsp_rdata,

    output wire        dbus_req_valid,
    input  wire        dbus_req_ready,
    output wire [31:0] dbus_req_addr,
    output wire [31:0] dbus_req_wdata,
    output wire [3:0]  dbus_req_wstrb,
    input  wire        dbus_rsp_valid,
    input  wire        dbus_rsp_err,
    input  wire [31:0] dbus_rsp_rdata,
    output wire        dbus_req_ptw,
`ifdef OOO_L2S
    // With each bus's answer: it is the shared second level's.
    input  wire        ibus_rsp_fast,
    input  wire        dbus_rsp_fast,
`endif
    // Several cores on one data bus: the pipeline's ports (rtl/rv32_core.v,
    // docs/MP.md; for this core docs/OOO.md, "Several of this core"). A
    // core that is alone has mp_lock_grant tied to 1 and mp_snoop_valid
    // to 0 and is then, cycle for cycle, the core it was.
    //  - mp_lock_req: LR, SC or an AMO is at the head of the reorder
    //    buffer; none of its bus requests is made before mp_lock_grant,
    //    which then stays until mp_lock_req falls (when it retires).
    //  - mp_snoop_valid: in this cycle the bus accepted another core's
    //    write to the physical word mp_snoop_word. What this core holds
    //    of that word is no longer memory's: the data cache's copy, a
    //    read of it that is on its way, the value a load that has not
    //    retired was given, and the reservation.
    output wire        mp_lock_req,
    input  wire        mp_lock_grant,
    input  wire        mp_snoop_valid,
    input  wire [29:0] mp_snoop_word,

    input  wire        irq_software,
    input  wire        irq_timer,
    input  wire        irq_external,

    output wire        rvfi_valid,
    output wire        rvfi_trap,
    output wire [31:0] rvfi_cause,
    output wire [31:0] rvfi_tval,
    output wire        rvfi_csr_wen,
    output wire [11:0] rvfi_csr_addr,
    output wire [31:0] rvfi_csr_wdata,
    output wire [31:0] rvfi_insn,
    output wire [31:0] rvfi_pc_rdata,
    output wire [31:0] rvfi_pc_wdata,
    output wire [4:0]  rvfi_rs1_addr,
    output wire [4:0]  rvfi_rs2_addr,
    output wire [31:0] rvfi_rs1_rdata,
    output wire [31:0] rvfi_rs2_rdata,
    output wire [4:0]  rvfi_rd_addr,
    output wire [31:0] rvfi_rd_wdata,
    output wire [31:0] rvfi_mem_addr,
    output wire [3:0]  rvfi_mem_rmask,
    output wire [3:0]  rvfi_mem_wmask,
    output wire [31:0] rvfi_mem_rdata,
    output wire [31:0] rvfi_mem_wdata,
    output wire [29:0] rvfi_mem_pword1,
    output wire [29:0] rvfi_mem_pword2
);
    // The answers of both buses, as late as the memory model makes them
    // (rtl_ooo/ooo_memlat.v; MEM_LAT = 0: as they come). Nothing below
    // reads the ports' answers, and nothing but the second level reads
    // these: the core's two sides offer their requests as iq_* and dq_*
    // and are answered by ia_rsp_* and da_rsp_*, which are the bus's
    // requests and the memory model's answers unless there is a second
    // level ("The second level", further down, where they are joined).
    wire        iq_valid, iq_ready, dq_valid, dq_ready;
    wire [31:0] iq_addr;
    wire        ia_rsp_valid, ia_rsp_err, da_rsp_valid, da_rsp_err;
    wire [31:0] ia_rsp_rdata, da_rsp_rdata;
    wire        il_rsp_valid, il_rsp_err, dl_rsp_valid, dl_rsp_err;
    wire [31:0] il_rsp_rdata, dl_rsp_rdata;
`ifdef OOO_L2S
    // (The shared second level: an answer of its own comes L2_LAT cycles
    // late, memory's MEM_LAT, in the order they came.)
    ooo_memlat2 #(.LAT(MEM_LAT), .FAST_LAT(L2_LAT)) ilat (
        .clk (clk), .rst (rst),
        .in_valid  (ibus_rsp_valid), .in_fast (ibus_rsp_fast),
        .in_err    (ibus_rsp_err),   .in_rdata (ibus_rsp_rdata),
        .out_valid (il_rsp_valid),   .out_err (il_rsp_err),   .out_rdata (il_rsp_rdata)
    );
    ooo_memlat2 #(.LAT(MEM_LAT), .FAST_LAT(L2_LAT)) dlat (
        .clk (clk), .rst (rst),
        .in_valid  (dbus_rsp_valid), .in_fast (dbus_rsp_fast),
        .in_err    (dbus_rsp_err),   .in_rdata (dbus_rsp_rdata),
        .out_valid (dl_rsp_valid),   .out_err (dl_rsp_err),   .out_rdata (dl_rsp_rdata)
    );
`else
    ooo_memlat #(.LAT(MEM_LAT)) ilat (
        .clk (clk), .rst (rst),
        .in_valid  (ibus_rsp_valid), .in_err  (ibus_rsp_err), .in_rdata  (ibus_rsp_rdata),
        .out_valid (il_rsp_valid),   .out_err (il_rsp_err),   .out_rdata (il_rsp_rdata)
    );
    ooo_memlat #(.LAT(MEM_LAT)) dlat (
        .clk (clk), .rst (rst),
        .in_valid  (dbus_rsp_valid), .in_err  (dbus_rsp_err), .in_rdata  (dbus_rsp_rdata),
        .out_valid (dl_rsp_valid),   .out_err (dl_rsp_err),   .out_rdata (dl_rsp_rdata)
    );
`endif
    localparam S  = SUPERVISOR != 0;
    localparam NR = 1 << ROB_BITS;
    localparam NP = 1 << PREG_BITS;
    localparam RB = ROB_BITS;
    localparam PB = PREG_BITS;
    localparam QB = $clog2(IQ_SIZE);    // (IQ_SIZE is a power of two, 8 at least)
    localparam RW = RETIRE_W;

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
    localparam [1:0] PRV_U = 2'b00, PRV_S = 2'b01, PRV_M = 2'b11;

    // Kinds of issue-queue entry.
    localparam [1:0] K_ALU = 2'd0, K_MD = 2'd1, K_LOAD = 2'd2, K_STORE = 2'd3;

    integer i, j;

    // =================================================================
    // The reorder buffer
    // =================================================================
    reg [RB-1:0] head, tail;
    reg [RB:0]   count;
    wire         rob_empty = count == {(RB+1){1'b0}};

    reg [31:0]   r_pc    [0:NR-1];
    reg [31:0]   r_insn  [0:NR-1];      // as fetched: 16 bits, zero-extended, if compressed
    reg [31:0]   r_imm   [0:NR-1];
    reg [31:0]   r_npc   [0:NR-1];      // where execution goes after it
    reg [4:0]    r_rd    [0:NR-1];
    reg [4:0]    r_rs1   [0:NR-1];      // 0 if the instruction does not read one
    reg [4:0]    r_rs2   [0:NR-1];
    reg [PB-1:0] r_preg  [0:NR-1];      // the physical register it writes
    reg [PB-1:0] r_opreg [0:NR-1];      // the one rd had before
    reg [PB-1:0] r_ps1   [0:NR-1];
    reg [PB-1:0] r_ps2   [0:NR-1];
    reg [2:0]    r_f3    [0:NR-1];
    reg [3:0]    r_cause [0:NR-1];      // of a trap known at decode
    reg [3:0]    r_ecause[0:NR-1];      // of one found in execution
    reg [31:0]   r_etval [0:NR-1];
    reg [31:0]   r_maddr [0:NR-1];      // a speculative load's address / a captured store's
    reg [29:0]   r_pword [0:NR-1];      // physical word of that
    reg [3:0]    r_lanes [0:NR-1];      // byte lanes of that word
    reg [31:0]   r_mdata [0:NR-1];      // load: what was read, moved down; store: the word's lanes
    reg [NR-1:0] r_rdw;                 // writes a physical register
    reg [NR-1:0] r_done;
    reg [31:0]   r_pnpc  [0:NR-1];      // where the fetch went after it (the prediction)
    reg [GH-1:0] r_ghr   [0:NR-1];      // the branch history before it
    reg [RAS_BITS-1:0] r_rsp [0:NR-1];  // the return stack's top after it
    reg [NR-1:0] r_tk;                  // a branch: taken (known once done)
    reg [NR-1:0] r_ret;                 // a JALR predicted by the return stack
    reg [NR-1:0] r_misp;                // went the other way
    reg [NR-1:0] r_trap;                // traps, known at decode
    reg [NR-1:0] r_err2;
    reg [NR-1:0] r_exc;                 // traps, found in execution
    reg [NR-1:0] r_load, r_store, r_lr, r_sc, r_amo;
    reg [NR-1:0] r_csr, r_csrw, r_csri, r_mret, r_sret, r_sfence, r_fencei, r_wfi;
    reg [NR-1:0] r_fence;               // FENCE: retires once the store buffer is written
    reg [NR-1:0] r_lui, r_auipc, r_jal, r_jalr, r_branch, r_aimm, r_aalt;
    reg [NR-1:0] r_slow;                // a load that must be done when it retires
    reg [NR-1:0] r_cap;                 // a store that has been through the issue queue
    reg [NR-1:0] r_sknown;              // ... and whose word and lanes are known (one word, translated)
    // A store's address is taken from the issue queue as soon as its
    // register is there, before its data if need be:
    reg [NR-1:0] r_aknown;              // the address has been looked at
    reg [NR-1:0] r_lspec;               // a load made past a store whose address was not known
    reg [NR-1:0] r_replay;              // ... which was that store's: made again at the head, the rest dropped
    reg [NR-1:0] r_aok;                 // ... and is one word, translated and permitted

    // =================================================================
    // Renaming
    // =================================================================
    reg [PB-1:0] rat  [0:31];           // as renamed so far
    reg [PB-1:0] crat [0:31];           // as retired
    reg [31:0]   prf  [0:NP-1];
    reg [NP-1:0] prf_rdy;
    // The free list: a ring of register numbers. Registers are taken at
    // fl_head in program order and come back at fl_tail when the
    // instruction that replaced them retires; fl_chead is where fl_head
    // would be had only retired instructions taken any, which is where it
    // returns to when everything younger is dropped.
    reg [PB-1:0] fl [0:NP-1];
    reg [PB:0]   fl_head, fl_chead, fl_tail;

    // =================================================================
    // Flush (decided at retirement, below)
    // =================================================================
    wire        flush;
    wire [31:0] flush_pc;
    // The fetch unit's own: it is also turned round early, at a
    // mispredicted branch (below), and then left alone when that retires.
    wire        f_flush;
    wire [31:0] f_flush_pc;

    // =================================================================
    // Front end: fetch, translation of the fetch address, decode. This is
    // the pipeline's IF and ID.
    // =================================================================
    wire [31:0] id_pc, id_raw;
    wire        id_fetch_err, id_fetch_err2;
    wire        if_valid;
    wire        pmp_f_deny, pmp_d_deny;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [29:0] if_rsp_word;
    wire        pmp_w_deny;
    wire [1:0]  priv, st_mpp;
    wire        st_mprv, st_sum, st_mxr, st_tvm, st_tw, st_tsr, satp_mode;
    wire [21:0] satp_ppn;
    wire        mmu_flush;
    wire [19:0] f_vpn, d_vpn;
    wire        f_hit, d_hit, f_walk, d_walk;
    wire [21:0] f_ppn, d_ppn;
    wire [7:0]  f_pte, d_pte;
    wire        mmu_fault, mmu_fault_data, mmu_fault_page, mmu_busy;
    wire [19:0] mmu_fault_vpn;
    wire        mmu_req_valid;
    wire [31:0] mmu_req_addr;
    wire [29:0] mmu_pmp_word;
    wire        fq_valid, fq_ready, fr_valid, fr_err, fq_none;
    wire [31:0] fq_addr, fr_rdata;
    wire [29:0] f_pmp_word;
    /* verilator lint_on UNUSEDSIGNAL */
    wire        id_pred;
    wire [31:0] id_target;
    wire        dispatch;

    wire ic_clear;
    // Up to four instructions from the fetch unit, the oldest in slot 0.
    wire [3:0]   f_valid, f_err;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [3:0]   f_err2;                // (slot 0's is id_fetch_err2)
    /* verilator lint_on UNUSEDSIGNAL */
    wire [127:0] f_pc, f_raw;
    // Behind the instruction in this slot the fetch unit went elsewhere
    // by itself (its branch target buffer), to f_tgt.
    wire [3:0]   f_jmp;
    wire [127:0] f_tgt;
    wire         f_redirect;            // the fetch unit is sent elsewhere behind the group
    wire [31:0]  f_redirect_pc;
    wire         bt_u, bt_set;          // what its branch target buffer is told
    wire [31:0]  bt_key;
    wire [2:0]   nd;                    // how many of them are renamed in this cycle
    generate
        if (OWN_FETCH != 0) begin : own_fetch
            // Four are cut from the buffer; the core takes the first.
            ooo_fetch #(.RESET_PC(RESET_PC), .RVC(RVC), .FW(4), .IC_BITS(IC_BITS), .PIPE(IC_PIPE),
                        .BTB(BTB), .BTB_BITS(BTB_BITS)) fetch (
                .clk         (clk),
                .rst         (rst),
                .flush       (f_flush),
                .hold        (flush),
                .flush_pc    (f_flush_pc),
                .redirect    (f_redirect),
                .redirect_pc (f_redirect_pc),
                .take        (nd),
                .bt_u        (bt_u),
                .bt_set      (bt_set),
                .bt_key      (bt_key),
                .bt_tgt      (id_target),
                .ic_clear    (ic_clear),
                .priv        (priv),
                .req_valid   (fq_valid),
                .req_ready   (fq_ready),
                .req_addr    (fq_addr),
                .req_none    (fq_none),
                .rsp_valid   (fr_valid),
                .rsp_err     (fr_err),
                .rsp_rdata   (fr_rdata),
                .rsp_word    (if_rsp_word),
                .out_valid   (f_valid),
                .out_pc      (f_pc),
                .out_insn    (f_raw),
                .out_err     (f_err),
                .out_err2    (f_err2),
                .out_jmp     (f_jmp),
                .out_tgt     (f_tgt)
            );
            assign if_valid      = f_valid[0];
            assign id_pc         = f_pc[31:0];
            assign id_raw        = f_raw[31:0];
            assign id_fetch_err  = f_err[0];
            assign id_fetch_err2 = f_err2[0];
        end else begin : their_fetch
            assign fq_none = 1'b1;      // (it never asks while it waits)
            assign f_valid = {3'd0, if_valid};
            assign f_pc    = {96'd0, id_pc};
            assign f_raw   = {96'd0, id_raw};
            assign f_err   = {3'd0, id_fetch_err};
            assign f_err2  = {3'd0, id_fetch_err2};
            assign f_jmp   = 4'd0;
            assign f_tgt   = 128'd0;
        rv32_fetch #(.RESET_PC(RESET_PC), .RVC(RVC)) fetch (
            .clk       (clk),
            .rst       (rst),
            .flush     (f_flush),
            .flush_pc  (f_flush_pc),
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
            .out_ready (dispatch),
            .out_pc    (id_pc),
            .out_insn  (id_raw),
            .out_err   (id_fetch_err),
            .out_err2  (id_fetch_err2)
        );
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_f = &{1'b0, ic_clear, f_redirect, f_redirect_pc, bt_u, bt_set, bt_key, 1'b0};
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    // The instruction bus itself has one request at a time (bus rule 3),
    // whatever the memory model behind it lets the fetch unit have under
    // way.
    reg  ip_wait;                       // the bus has accepted a request and not answered it
    wire ip_free = !ip_wait || ibus_rsp_valid;
    always @(posedge clk) begin
        if (rst)
            ip_wait <= 1'b0;
        else if (ibus_req_valid && ibus_req_ready)
            ip_wait <= 1'b1;
        else if (ibus_rsp_valid)
            ip_wait <= 1'b0;
    end
    generate
        if (!S) begin : fbus_plain
            assign iq_valid       = fq_valid && ip_free;
            assign iq_addr        = fq_addr;
            assign fq_ready       = ip_free && iq_ready;
            assign fr_valid       = ia_rsp_valid;
            assign fr_err         = ia_rsp_err || pmp_f_deny;
            assign fr_rdata       = ia_rsp_rdata;
            assign f_pmp_word     = if_rsp_word;
            assign f_vpn          = 20'd0;
            assign f_walk         = 1'b0;
        end else begin : fbus_xlate
            // As in the pipeline (rtl/rv32_core.v, fbus_xlate), where the
            // reasons are given.
            wire f_xlate   = satp_mode && priv != PRV_M;
            wire f_perm_ok = f_pte[3] && f_pte[6] && (priv == PRV_U ? f_pte[4] : !f_pte[4]);
            wire f_hold    = flush;
            wire f_ok      = !f_xlate || (f_hit && f_perm_ok && f_ppn[21:20] == 2'b00);
            wire f_pf      = f_xlate && f_hit && !f_perm_ok;
            wire f_af      = f_xlate && f_hit && f_perm_ok && f_ppn[21:20] != 2'b00;
            wire f_wfault  = f_xlate && !f_hit && mmu_fault && !mmu_fault_data && mmu_fault_vpn == f_vpn;
            // (A fetch that fails here is answered in the next cycle:
            // only when no real answer is still on its way, which would
            // then come behind it.)
            wire f_fake    = fq_valid && !f_hold && (f_pf || f_af || f_wfault) && fq_none;
            reg  fake_rsp, fake_pf;
            // The physical words asked for and not yet answered, oldest
            // first: PMP looks at the answer's.
            reg  [29:0] ipq [0:7];
            reg  [2:0]  ipq_h, ipq_t;
            wire [29:0] if_pword = ipq[ipq_h];
            assign f_vpn          = fq_addr[31:12];
            assign f_walk         = fq_valid && !f_hold && f_xlate && !f_hit;
            assign iq_valid       = fq_valid && !f_hold && f_ok && ip_free;
            assign iq_addr        = f_xlate ? {f_ppn[19:0], fq_addr[11:0]} : fq_addr;
            assign fq_ready       = f_fake || (iq_valid && iq_ready);
            assign fr_valid       = ia_rsp_valid || fake_rsp;
            assign fr_err         = fake_rsp || ia_rsp_err || pmp_f_deny;
            assign fr_rdata       = fake_rsp ? (fake_pf ? 32'h0001_0001 : 32'd0) :
                                    (ia_rsp_err || pmp_f_deny) ? 32'd0 : ia_rsp_rdata;
            assign f_pmp_word     = if_pword;
            always @(posedge clk) begin
                if (rst) begin
                    fake_rsp <= 1'b0;
                    ipq_h    <= 3'd0;
                    ipq_t    <= 3'd0;
                end else begin
                    fake_rsp <= f_fake;
                    fake_pf  <= f_pf || (f_wfault && mmu_fault_page);
                    if (iq_valid && iq_ready) begin
                        ipq[ipq_t] <= iq_addr[31:2];
                        ipq_t      <= ipq_t + 3'd1;
                    end
                    if (ia_rsp_valid)
                        ipq_h <= ipq_h + 3'd1;
                end
            end
        end
    endgenerate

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
    wire        id_is_sret, id_is_wfi, id_is_sfence;
    wire        id_uses_rs1, id_uses_rs2, id_rd_wen;
    wire [4:0]  id_rs1, id_rs2, id_rd;
    wire [31:0] id_imm;
    wire [2:0]  id_funct3;
    wire        id_is_lui, id_is_auipc, id_is_jal, id_is_jalr, id_is_branch;
    wire        id_is_load, id_is_store, id_is_fencei, id_is_muldiv, id_alu_imm, id_alu_alt;
    wire        id_is_csr, id_csr_writes, id_csr_imm, id_is_ecall, id_is_ebreak, id_is_mret;
    wire        id_csr_exists;
    wire        id_is_lr, id_is_sc, id_is_amo;
    // The privilege mode used here is the retired one. An instruction
    // decoded while something older is about to change it is dropped when
    // that retires, like everything else behind it.
    wire        id_priv_illegal = S && ((id_is_mret   && priv != PRV_M) ||
                                        (id_is_sret   && (priv == PRV_U || (priv == PRV_S && st_tsr))) ||
                                        (id_is_wfi    && (priv == PRV_U || (priv == PRV_S && st_tw))) ||
                                        (id_is_sfence && (priv == PRV_U || (priv == PRV_S && st_tvm))));
    wire        id_illegal = id_dec_illegal || (id_is_c && id_c_illegal) || id_priv_illegal;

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

    wire       id_no_exec = id_fetch_err;
    wire       id_trap    = id_no_exec || id_illegal || id_is_ecall || id_is_ebreak;
    // ---- prediction (docs/OOO.md, "Branch prediction")
    // The history of branch outcomes and the return stack, as the
    // instructions renamed so far leave them (ghr, ras_sp) and as the
    // retired ones do (cghr, cras_sp).
    localparam NRAS = 1 << RAS_BITS;
    reg  [GH-1:0]       ghr, cghr;
    reg  [RAS_BITS-1:0] ras_sp, cras_sp;
    reg  [31:0]         ras [0:NRAS-1];
    reg  [NRAS-1:0]     ras_v;
    wire        bp_known, bp_taken, bp_ind_hit;
    wire [31:0] bp_ind_target;
    wire        bp_u_valid, bp_u_taken, bp_u_ind;
    wire [31:0] bp_u_pc, bp_u_target;
    generate
        if (BPRED != 0 && (BP_TAGE != 0 || BP_IND != 0)) begin : bp
            ooo_bpred #(.GH(GH)) bpred (
                .clk          (clk),
                .p_pc         (c_pc),
                .p_ghr        (ghr),
                .p_known      (bp_known),
                .p_taken      (bp_taken),
                .p_ind_hit    (bp_ind_hit),
                .p_ind_target (bp_ind_target),
                .u_valid      (bp_u_valid),
                .u_taken      (bp_u_taken),
                .u_ind_valid  (bp_u_ind),
                .u_ind_target (bp_u_target),
                .u_pc         (bp_u_pc),
                .u_ghr        (cghr)
            );
        end else begin : no_bp
            assign bp_known      = 1'b0;
            assign bp_taken      = 1'b0;
            assign bp_ind_hit    = 1'b0;
            assign bp_ind_target = 32'd0;
        end
    endgenerate
    // The one branch or jump of the group renamed in this cycle: the
    // first among the slots (kc: found from what the slots hold alone,
    // before it is known how many of them the group takes); c_v: the
    // group has taken it. It is the group's last instruction, unless it
    // is a branch predicted not taken (c_stop, below): then the group
    // goes on behind it, up to the next branch or jump, which waits for
    // the next cycle's prediction.
    wire        c_v;
    wire [1:0]  kc;
    wire [3:0]  s_isctl;                // the slot holds a branch or jump that could be taken into the group
    wire [31:0] c_pc     = f_pc[{kc, 5'd0} +: 32];
    wire [31:0] c_imm    = s_imm[{kc, 5'd0} +: 32];
    wire [4:0]  c_rd     = s_rd[{1'b0, kc, 2'd0} + {3'd0, kc} +: 5];
    wire [4:0]  c_rs1    = s_rs1raw[{1'b0, kc, 2'd0} + {3'd0, kc} +: 5];
    wire        c_jal    = s_jal[kc], c_jalr = s_jalr[kc], c_branch = s_branch[kc];
    wire [31:0] c_pc_next = c_pc + (s_c[kc] ? 32'd2 : 32'd4);
    // Calls and returns, by the registers the calling convention uses
    // (the unprivileged specification's table of hints for JALR).
    wire       id_rd_link  = c_rd == 5'd1 || c_rd == 5'd5;
    wire       id_rs1_link = c_rs1 == 5'd1 || c_rs1 == 5'd5;
    wire       id_push = (BPRED != 0) && (BP_RAS != 0) && c_v && (c_jal || c_jalr) && id_rd_link;
    wire       id_pop  = (BPRED != 0) && (BP_RAS != 0) && c_v && c_jalr && id_rs1_link &&
                         !(id_rd_link && c_rd == c_rs1);
    wire [RAS_BITS-1:0] ras_top = ras_sp - {{(RAS_BITS-1){1'b0}}, 1'b1};
    wire       id_ret_ok  = id_pop && ras_v[ras_top];
    wire       id_ind_ok  = (BP_IND != 0) && c_v && c_jalr && !id_pop && bp_ind_hit;
    // The same for slot kc whether or not the group takes it (c_v):
    // what decides how far the group goes may not depend on c_v.
    wire       c_pop      = (BPRED != 0) && (BP_RAS != 0) && c_jalr && id_rs1_link &&
                            !(id_rd_link && c_rd == c_rs1);
    wire       c_ret_ok   = c_pop && ras_v[ras_top];
    wire       c_ind_ok   = (BP_IND != 0) && c_jalr && !c_pop && bp_ind_hit;
    // The direction of a branch: the tables', if they know it; else
    // backward taken, as in the pipeline.
    wire       id_dir     = ((BP_TAGE != 0) && bp_known) ? bp_taken : c_imm[31];
    assign     id_pred    = (BPRED != 0) && c_v &&
                            (c_jal || (c_branch && id_dir) || id_ret_ok || id_ind_ok);
    assign     id_target  = c_ret_ok ? ras[ras_top] : c_ind_ok ? bp_ind_target : c_pc + c_imm;
    // Slot kc is predicted to go to id_target (else: straight on).
    wire       c_tk       = (BPRED != 0) && (c_jal || (c_branch && id_dir) || c_ret_ok || c_ind_ok);
    // Nothing is renamed behind slot kc in this cycle: a jump, or a
    // branch predicted taken. (Not from c_v, which depends on this.)
    wire       c_stop     = (PAST_NT == 0) || (BPRED == 0) || c_jal || c_jalr || (c_branch && id_dir);
    wire [RAS_BITS-1:0] ras_sp_after = ras_sp + {{(RAS_BITS-1){1'b0}}, id_push && !id_pop} -
                                                {{(RAS_BITS-1){1'b0}}, id_pop && !id_push};
    wire       id_fetch_pf = S && (id_fetch_err2 ? id_raw[16] : id_raw[0]);
    wire [3:0] id_cause = id_no_exec   ? (id_fetch_pf ? CAUSE_FETCH_PAGE : CAUSE_FETCH_ACCESS) :
                          id_illegal   ? CAUSE_ILLEGAL :
                          id_is_ecall  ? (CAUSE_ECALL_M & {2'b11, priv}) : CAUSE_BREAKPOINT;

    // What the instruction is to the back end.
    // Retired one at a time, in order, without an issue-queue entry:
    // FENCE (the pipeline's decoder calls it a no-op, which it is for
    // one hart that writes every store before it retires). Here stores
    // retire into a store buffer, and with several cores a FENCE between
    // a store and a load must see the store in memory first: it waits at
    // the head for the buffer to be written (docs/OOO.md, "Several of
    // this core"). The loads behind it are not held back: one that read
    // early is made again if another core writes its word before it
    // retires, so it is as good as made when it retires, after the FENCE.
    wire id_is_fence = id_dec[6:0] == 7'b0001111 && id_dec[14:12] == 3'b000;
    wire id_at_head = id_trap || id_is_csr || id_is_mret || id_is_sret || id_is_sfence || id_is_fencei ||
                      id_is_wfi || id_is_lr || id_is_sc || id_is_amo || id_is_fence;
    // ... and of those, the ones behind which nothing is of use, because
    // they drop everything younger when they retire:
    wire id_stops   = id_trap || id_is_csr || id_is_mret || id_is_sret || id_is_sfence || id_is_fencei;
    wire id_dest    = !id_trap && id_rd_wen && id_rd != 5'd0;
    wire [4:0] id_s1 = (!id_trap && id_uses_rs1) ? id_rs1 : 5'd0;
    wire [4:0] id_s2 = (!id_trap && id_uses_rs2) ? id_rs2 : 5'd0;

    // ---- the instructions behind the first (docs/OOO.md, "Renaming
    // several"). Slots 1 to 3 are decoded like slot 0, and are renamed in
    // the same cycle only if they are ordinary instructions: nothing that
    // traps and nothing that is done at the head of the buffer. Anything
    // else waits until it is in slot 0.
    wire [3:0]   s_ok, s_c, s_dest, s_load, s_store, s_lui, s_auipc, s_jal, s_jalr, s_branch, s_aimm, s_aalt,
                 s_md, s_athead;
    wire [127:0] s_insn, s_imm;
    wire [19:0]  s_rd, s_s1, s_s2, s_rs1raw;
    wire [11:0]  s_f3;
    assign s_ok[0]         = 1'b1;
    assign s_c[0]          = id_is_c;
    assign s_dest[0]       = id_dest;
    assign s_load[0]       = id_is_load;
    assign s_store[0]      = id_is_store;
    assign s_lui[0]        = id_is_lui;
    assign s_auipc[0]      = id_is_auipc;
    assign s_jal[0]        = id_is_jal && !id_trap;
    assign s_jalr[0]       = id_is_jalr && !id_trap;
    assign s_branch[0]     = id_is_branch && !id_trap;
    assign s_aimm[0]       = id_alu_imm;
    assign s_aalt[0]       = id_alu_alt;
    assign s_md[0]         = id_is_muldiv;
    assign s_athead[0]     = id_at_head;
    assign s_insn[31:0]    = id_insn;
    assign s_imm[31:0]     = id_imm;
    assign s_rd[4:0]       = id_rd;
    assign s_s1[4:0]       = id_s1;
    assign s_s2[4:0]       = id_s2;
    assign s_rs1raw[4:0]   = id_rs1;
    assign s_f3[2:0]       = id_funct3;
    genvar gs;
    generate
        for (gs = 1; gs < 4; gs = gs + 1) begin : xdec
            wire [31:0] x_raw = f_raw[32*gs +: 32];
            wire        x_c   = (RVC != 0) && x_raw[1:0] != 2'b11;
            wire [31:0] x_exp;
            wire        x_c_illegal, x_illegal;
            rv32_cexpand cexpand (
                .c       (x_raw[15:0]),
                .insn    (x_exp),
                .illegal (x_c_illegal)
            );
            wire [31:0] x_dec = x_c ? x_exp : x_raw;
            wire        x_csr, x_ecall, x_ebreak, x_mret, x_sret, x_wfi, x_sfence, x_fencei, x_lr, x_sc, x_amo;
            wire        x_u1, x_u2, x_wen;
            wire [4:0]  x_rs1, x_rs2, x_rd;
            /* verilator lint_off UNUSEDSIGNAL */
            wire        x_csrw, x_csri;     // (a CSR instruction is never taken here)
            /* verilator lint_on UNUSEDSIGNAL */
            rv32_decode #(.SUPERVISOR(SUPERVISOR)) decode (
                .insn      (x_dec),
                .csr_exists(1'b0),
                .is_csr    (x_csr),
                .csr_writes(x_csrw),
                .csr_imm   (x_csri),
                .is_ecall  (x_ecall),
                .is_ebreak (x_ebreak),
                .is_mret   (x_mret),
                .is_sret   (x_sret),
                .is_wfi    (x_wfi),
                .is_sfence (x_sfence),
                .illegal   (x_illegal),
                .rs1       (x_rs1),
                .rs2       (x_rs2),
                .rd        (x_rd),
                .uses_rs1  (x_u1),
                .uses_rs2  (x_u2),
                .rd_wen    (x_wen),
                .imm       (s_imm[32*gs +: 32]),
                .is_lui    (s_lui[gs]),
                .is_auipc  (s_auipc[gs]),
                .is_jal    (s_jal[gs]),
                .is_jalr   (s_jalr[gs]),
                .is_branch (s_branch[gs]),
                .is_load   (s_load[gs]),
                .is_store  (s_store[gs]),
                .is_fencei (x_fencei),
                .is_muldiv (s_md[gs]),
                .is_lr     (x_lr),
                .is_sc     (x_sc),
                .is_amo    (x_amo),
                .alu_imm   (s_aimm[gs]),
                .alu_alt   (s_aalt[gs]),
                .funct3    (s_f3[3*gs +: 3])
            );
            assign s_ok[gs]     = !(f_err[gs] || x_illegal || (x_c && x_c_illegal) || x_ecall || x_ebreak ||
                                    x_csr || x_mret || x_sret || x_wfi || x_sfence || x_fencei ||
                                    x_lr || x_sc || x_amo ||
                                    (x_dec[6:0] == 7'b0001111 && x_dec[14:12] == 3'b000));   // (FENCE: the first of its group)
            assign s_c[gs]      = x_c;
            assign s_athead[gs] = 1'b0;
            assign s_insn[32*gs +: 32]  = x_c ? {16'd0, x_raw[15:0]} : x_raw;
            assign s_rd[5*gs +: 5]      = x_rd;
            assign s_rs1raw[5*gs +: 5]  = x_rs1;
            assign s_dest[gs]           = x_wen && x_rd != 5'd0;
            assign s_s1[5*gs +: 5]      = x_u1 ? x_rs1 : 5'd0;
            assign s_s2[5*gs +: 5]      = x_u2 ? x_rs2 : 5'd0;
        end
    endgenerate

    // After an instruction that will drop everything behind it, nothing
    // more is taken in until it has.
    reg  halt;
    reg  [QB:0] iq_n;                    // entries in the issue queue
    // The group: as many of the slots, from the first, as are there, may
    // be taken, and have room: an entry in the buffer, a free register if
    // one is written, an entry in the issue queue if one is needed. It
    // ends behind a branch or jump (one prediction a cycle) and behind an
    // instruction that is done at the head (always slot 0, alone).
    wire [PB:0] fl_free = fl_tail - fl_head;
    wire [3:0]  go;
    // ---- the fetch unit's own jumps (docs/OOO.md, "The branch target
    // buffer"). s_exp: where the fetch should be behind the slot's
    // instruction: where slot kc is predicted to go, straight on for all
    // others. s_bad: the fetch unit went elsewhere behind it, and not
    // there. Such a slot is the group's last, and the fetch unit is
    // redirected to s_exp, as it is behind a jump predicted taken that it
    // did not follow at all.
    wire [127:0] s_exp;
    wire [3:0]   s_bad;
    genvar ge;
    generate
        for (ge = 0; ge < 4; ge = ge + 1) begin : exp
            wire [31:0] seq = f_pc[32*ge +: 32] + (s_c[ge] ? 32'd2 : 32'd4);
            assign s_exp[32*ge +: 32] = (s_isctl[ge] && kc == ge && c_tk) ? {id_target[31:1], 1'b0} : seq;
            assign s_bad[ge] = f_jmp[ge] && f_tgt[32*ge +: 32] != s_exp[32*ge +: 32];
        end
    endgenerate
    wire [3:0]  go_bad   = go & s_bad;
    wire        any_bad  = |go_bad;
    wire [1:0]  kb       = go_bad[0] ? 2'd0 : go_bad[1] ? 2'd1 : go_bad[2] ? 2'd2 : 2'd3;
    wire        id_plain = id_pred && !f_jmp[kc];   // predicted taken, and the fetch unit went straight on
    assign f_redirect    = any_bad || id_plain;
    assign f_redirect_pc = any_bad ? s_exp[{kb, 5'd0} +: 32] : id_target;
    // The buffer learns where the fetch should have gone: the target, or
    // that there is none.
    wire [1:0]  ku       = any_bad ? kb : kc;
    assign bt_u   = any_bad || c_v;
    assign bt_set = any_bad ? (s_isctl[kb] && kc == kb && c_tk) : c_tk;
    assign bt_key = f_pc[{ku, 5'd0} +: 32] + (s_c[ku] ? 32'd0 : 32'd2);
    wire [2:0]  g_dst;                  // registers the group takes
    // (Slot after slot in continuous assignments, like the renaming
    // below and for the same reason.)
    genvar gk;
    generate
        for (gk = 0; gk < 4; gk = gk + 1) begin : grp
            // As the slots before this one leave it: whether the group
            // is still open, and what it has taken.
            wire       open;
            wire [2:0] n, dst, iq;
            wire       take, ctl;       // it is taken; ... and is a branch or jump
            if (gk == 0) begin : first
                assign open = !flush && !halt;
                assign n    = 3'd0;
                assign dst  = 3'd0;
                assign iq   = 3'd0;
            end else begin : later
                // (Not behind a jump or a branch predicted taken, unless
                // the fetch unit went where it is predicted to go; and
                // not behind anything after which the fetch unit went
                // somewhere the instruction does not go.)
                assign open = grp[gk-1].take && !s_athead[gk-1] &&
                              (f_jmp[gk-1] ? !s_bad[gk-1] : !(grp[gk-1].ctl && c_stop));
                assign n    = grp[gk-1].n   + {2'd0, grp[gk-1].take};
                assign dst  = grp[gk-1].dst + {2'd0, grp[gk-1].take && s_dest[gk-1]};
                assign iq   = grp[gk-1].iq  + {2'd0, grp[gk-1].take && !s_athead[gk-1]};
            end
            // (A second branch or jump: one prediction a cycle.)
            assign take = open && gk < DISPATCH_W && f_valid[gk] && s_ok[gk] && !(s_isctl[gk] && kc != gk) &&
                          count + {{(RB-2){1'b0}}, n} < NR[RB:0] &&
                          (!s_dest[gk] || {{(PB-2){1'b0}}, dst} < fl_free) &&
                          (s_athead[gk] || iq_n + {{(QB-2){1'b0}}, iq} < IQ_SIZE[QB:0]);
            assign ctl  = take && (s_jal[gk] || s_jalr[gk] || s_branch[gk]);
        end
    endgenerate
    assign go    = {grp[3].take, grp[2].take, grp[1].take, grp[0].take};
    assign nd    = grp[3].n   + {2'd0, grp[3].take};
    assign g_dst = grp[3].dst + {2'd0, grp[3].take && s_dest[3]};
    assign c_v   = grp[0].ctl || grp[1].ctl || grp[2].ctl || grp[3].ctl;
    assign s_isctl = f_valid & s_ok & (s_jal | s_jalr | s_branch);
    assign kc    = s_isctl[0] ? 2'd0 : s_isctl[1] ? 2'd1 : s_isctl[2] ? 2'd2 : s_isctl[3] ? 2'd3 : 2'd0;
    assign dispatch = go[0];

    // Renaming: sources from the table, or from an instruction earlier
    // in the same group that writes that register (then not ready yet);
    // destinations from the free list, in order.
    wire [4*PB-1:0] n_ps1, n_ps2, n_op, n_np;
    wire [3:0]      n_in1, n_in2;
    // (Continuous assignments, slot by slot and one earlier slot after
    // another, and not a loop in a block: the decoders' outputs arrive
    // one after another, and an event-driven simulator would run such a
    // block whole for each of them.)
    genvar rk, rj;
    generate
        for (rk = 0; rk < 4; rk = rk + 1) begin : ren
            // Registers given to the slots before this one.
            wire [2:0] n_d;
            if (rk == 0) begin : first
                assign n_d = 3'd0;
            end else begin : later
                assign n_d = ren[rk-1].n_d + {2'd0, s_dest[rk-1]};
            end
            wire [PB-1:0] np = fl[fl_head[PB-1:0] + {{(PB-3){1'b0}}, n_d}];
            // by[j]: as the table and slots 0 to j - 1 have it; a later
            // slot's word counts over an earlier one's.
            for (rj = 0; rj <= rk; rj = rj + 1) begin : by
                wire [PB-1:0] p1, p2, po;
                wire          i1, i2;
                if (rj == 0) begin : tab
                    assign p1 = rat[s_s1[5*rk +: 5]];
                    assign p2 = rat[s_s2[5*rk +: 5]];
                    assign po = rat[s_rd[5*rk +: 5]];
                    assign i1 = 1'b0;
                    assign i2 = 1'b0;
                end else begin : grp
                    wire h1 = s_dest[rj-1] && s_rd[5*(rj-1) +: 5] == s_s1[5*rk +: 5];
                    wire h2 = s_dest[rj-1] && s_rd[5*(rj-1) +: 5] == s_s2[5*rk +: 5];
                    wire ho = s_dest[rj-1] && s_rd[5*(rj-1) +: 5] == s_rd[5*rk +: 5];
                    assign p1 = h1 ? ren[rj-1].np : by[rj-1].p1;
                    assign p2 = h2 ? ren[rj-1].np : by[rj-1].p2;
                    assign po = ho ? ren[rj-1].np : by[rj-1].po;
                    assign i1 = h1 || by[rj-1].i1;
                    assign i2 = h2 || by[rj-1].i2;
                end
            end
            assign n_np[PB*rk +: PB]  = np;
            assign n_ps1[PB*rk +: PB] = by[rk].p1;
            assign n_ps2[PB*rk +: PB] = by[rk].p2;
            assign n_op[PB*rk +: PB]  = by[rk].po;
            assign n_in1[rk]          = by[rk].i1;
            assign n_in2[rk]          = by[rk].i2;
        end
    endgenerate
    reg [RB-1:0] dt;                    // the entry being filled

    // =================================================================
    // The issue queue: entries in order of age, the oldest at 0.
    // =================================================================
    reg [IQ_SIZE-1:0] q_v, q_r1, q_r2;
    reg [IQ_SIZE-1:0] q_ad;             // a store whose address has been taken; it waits for its data
    reg [IQ_SIZE-1:0] q_pk;             // a load set aside: its word is on its way with a refill
    reg [IQ_SIZE-1:0] q_ps;             // the prefetcher has been shown this access
    reg [RB-1:0]      q_rob [0:IQ_SIZE-1];
    reg [PB-1:0]      q_p1  [0:IQ_SIZE-1];
    reg [PB-1:0]      q_p2  [0:IQ_SIZE-1];
    reg [1:0]         q_k   [0:IQ_SIZE-1];

    // Results written to physical registers in this cycle (up to eight),
    // which is also what wakes waiting entries up.
    wire          w_alu, w_md, w_ld, w_hd, w_mp, w_l2;
    wire [PB-1:0] w_alu_p, w_md_p, w_ld_p, w_hd_p, w_mp_p, w_l2_p;
    wire [31:0]   w_alu_v, w_md_v, w_ld_v, w_hd_v, w_mp_v, w_l2_v;
    wire [1:0]      w_x;                // the other ALUs'
    wire [2*PB-1:0] w_x_p;
    wire [63:0]     w_x_v;
    function woken;
        input [PB-1:0] p;
        input          a, b, c, d, e, f;
        input [PB-1:0] pa, pb, pc, pd, pe, pf;
        input [1:0]      x;
        input [2*PB-1:0] px;
        woken = (a && pa == p) || (b && pb == p) || (c && pc == p) || (d && pd == p) || (e && pe == p) || (f && pf == p) ||
                (x[0] && px[PB-1:0] == p) || (x[1] && px[2*PB-1:PB] == p);
    endfunction
    `define WOKEN(p) woken(p, w_alu, w_md, w_ld, w_hd, w_mp, w_l2, w_alu_p, w_md_p, w_ld_p, w_hd_p, w_mp_p, w_l2_p, w_x, w_x_p)

    // Selection: the oldest ready entry of each kind. Of the ALU's kind,
    // the first ALU takes the oldest branch or jump that is ready (the
    // sooner a wrong guess is found the better), or else the oldest of
    // the others; the other ALUs take the next oldest that are not
    // branches or jumps.
    reg               sel_alu_v, sel_md_v, sel_mem_v;
    reg [QB:0]        sel_alu, sel_md, sel_mem;
    reg [1:0]         sel_x_v;
    reg [2*QB+1:0]    sel_x;
    reg               sel_ctl_v, q_ctl;
    reg [1:0]         sel_xn;
    integer           si;
    reg sel_alu_v_t;
    reg sel_md_v_t;
    reg sel_mem_v_t;
    // The oldest store that has given its address and whose data is now there.
    reg               sel_sd_v;
    reg [QB:0]        sel_sd;
    reg sel_sd_v_t;
    reg [QB:0] sel_sd_t;
    reg [QB:0] sel_alu_t;
    reg [QB:0] sel_md_t;
    // The oldest ready multiplication, when the multiplier is the pipeline
    // (then sel_md is the oldest ready division).
    reg               sel_mp_v;
    reg [QB:0]        sel_mp;
    reg sel_mp_v_t;
    reg [QB:0] sel_mp_t;
    reg [QB:0] sel_mem_t;
    // The oldest ready load that the memory port does not take (LD2 != 0).
    reg               sel_m2_v;
    reg [QB:0]        sel_m2;
    reg sel_m2_v_t;
    reg [QB:0] sel_m2_t;
    reg [1:0] sel_x_v_t;
    reg [2*QB+1:0] sel_x_t;
    always @* begin
        sel_md_v_t = 1'b0; sel_mem_v_t = 1'b0; sel_ctl_v = 1'b0;
        sel_sd_v_t = 1'b0; sel_sd_t = {(QB+1){1'b0}};
        sel_mp_v_t = 1'b0; sel_mp_t = {(QB+1){1'b0}};
        sel_md_t = {(QB+1){1'b0}}; sel_mem_t = {(QB+1){1'b0}}; sel_alu_t = {(QB+1){1'b0}};
        for (i = IQ_SIZE - 1; i >= 0; i = i - 1) begin
            if (q_v[i] && q_r1[i] && q_r2[i]) begin
                if (q_k[i] == K_ALU && (r_branch[q_rob[i]] || r_jal[q_rob[i]] || r_jalr[q_rob[i]])) begin
                    sel_ctl_v = 1'b1;
                    sel_alu_t   = i[QB:0];
                end
                if (q_k[i] == K_MD && (MULP == 0 || r_f3[q_rob[i]][2])) begin sel_md_v_t  = 1'b1; sel_md_t  = i[QB:0]; end
                if (q_k[i] == K_MD && MULP != 0 && !r_f3[q_rob[i]][2])  begin sel_mp_v_t  = 1'b1; sel_mp_t  = i[QB:0]; end
                if (q_k[i] == K_LOAD && !q_pk[i]) begin sel_mem_v_t = 1'b1; sel_mem_t = i[QB:0]; end
                if (q_k[i] == K_STORE && q_ad[i]) begin sel_sd_v_t = 1'b1; sel_sd_t = i[QB:0]; end
            end
            // A store goes to the memory port for its address alone.
            if (q_v[i] && q_r1[i] && q_k[i] == K_STORE && !q_ad[i]) begin sel_mem_v_t = 1'b1; sel_mem_t = i[QB:0]; end
        end
        sel_alu_v_t = sel_ctl_v;
        sel_x_v_t = 2'd0; sel_x_t = {(2*QB+2){1'b0}}; sel_xn = 2'd0; q_ctl = 1'b0;
        for (si = 0; si < IQ_SIZE; si = si + 1) begin
            q_ctl = r_branch[q_rob[si]] || r_jal[q_rob[si]] || r_jalr[q_rob[si]];
            if (q_v[si] && q_r1[si] && q_r2[si] && q_k[si] == K_ALU && !q_ctl) begin
                if (!sel_alu_v_t) begin
                    sel_alu_v_t = 1'b1;
                    sel_alu_t   = si[QB:0];
                end else if (sel_xn < MORE_ALUS[1:0]) begin
                    sel_x_v_t[sel_xn[0]]        = 1'b1;
                    if (sel_xn[0]) sel_x_t[2*QB+1:QB+1] = si[QB:0];
                    else           sel_x_t[QB:0] = si[QB:0];
                    sel_xn = sel_xn + 2'd1;
                end
            end
        end
        // (sel_mem is the oldest of all that the memory port could take,
        // so whatever is found here is younger than it.)
        sel_m2_v_t = 1'b0; sel_m2_t = {(QB+1){1'b0}};
        for (i = IQ_SIZE - 1; i >= 0; i = i - 1) begin
            if (LD2 != 0 && q_v[i] && q_r1[i] && q_r2[i] && q_k[i] == K_LOAD && !q_pk[i] && i[QB:0] != sel_mem_t) begin
                sel_m2_v_t = 1'b1;
                sel_m2_t   = i[QB:0];
            end
        end
        sel_m2_v = sel_m2_v_t;
        sel_m2 = sel_m2_t;
        sel_alu_v = sel_alu_v_t;
        sel_md_v = sel_md_v_t;
        sel_mem_v = sel_mem_v_t;
        sel_alu = sel_alu_t;
        sel_md = sel_md_t;
        sel_mem = sel_mem_t;
        sel_sd_v = sel_sd_v_t;
        sel_sd = sel_sd_t;
        sel_mp_v = sel_mp_v_t;
        sel_mp = sel_mp_t;
        sel_x_v = sel_x_v_t;
        sel_x = sel_x_t;
    end

    // ---- the other ALUs: arithmetic, LUI, AUIPC
    wire [2*RB-1:0] x_rob2;
    genvar ga;
    generate
        for (ga = 0; ga < 2; ga = ga + 1) begin : xalu
            wire [QB-1:0] qi   = sel_x[(QB+1)*ga +: QB];
            wire [RB-1:0] rob  = q_rob[qi];
            wire [31:0]   va   = prf[q_p1[qi]];
            wire [31:0]   vb   = prf[q_p2[qi]];
            wire [31:0]   y;
            rv32_alu alu (
                .a      (va),
                .b      (r_aimm[rob] ? r_imm[rob] : vb),
                .funct3 (r_f3[rob]),
                .alt    (r_aalt[rob]),
                .y      (y)
            );
            assign x_rob2[RB*ga +: RB] = rob;
            assign w_x[ga]             = sel_x_v[ga] && r_rdw[rob];
            assign w_x_p[PB*ga +: PB]  = r_preg[rob];
            assign w_x_v[32*ga +: 32]  = r_lui[rob] ? r_imm[rob] : r_auipc[rob] ? r_pc[rob] + r_imm[rob] : y;
        end
    endgenerate
    // Whether each selected entry leaves the queue in this cycle.
    wire go_alu, go_md, go_mem;

    // =================================================================
    // Execute: ALU, branches, jumps
    // =================================================================
    wire [RB-1:0] a_rob = q_rob[sel_alu[QB-1:0]];
    wire [1:0]    a_insn = r_insn[a_rob][1:0];     // (all that is asked of it: is it compressed)
    wire [31:0]   a_pc  = r_pc[a_rob];
    wire [31:0]   a_imm = r_imm[a_rob];
    wire [31:0]   a_a   = prf[q_p1[sel_alu[QB-1:0]]];
    wire [31:0]   a_b   = prf[q_p2[sel_alu[QB-1:0]]];
    wire          a_is_c = (RVC != 0) && a_insn[1:0] != 2'b11;
    wire          a_lui = r_lui[a_rob], a_auipc = r_auipc[a_rob], a_jal = r_jal[a_rob],
                  a_jalr = r_jalr[a_rob], a_branch = r_branch[a_rob], a_opimm = r_aimm[a_rob];
    wire [2:0]    a_f3  = r_f3[a_rob];
    wire          a_alt = r_aalt[a_rob];
    wire [31:0]   alu_y;
    rv32_alu alu (
        .a      (a_a),
        .b      (a_opimm ? a_imm : a_b),
        .funct3 (a_f3),
        .alt    (a_alt),
        .y      (alu_y)
    );
    reg a_taken;
    always @* begin
        case (a_f3)
            3'b000:  a_taken = a_a == a_b;
            3'b001:  a_taken = a_a != a_b;
            3'b100:  a_taken = $signed(a_a) <  $signed(a_b);
            3'b101:  a_taken = $signed(a_a) >= $signed(a_b);
            3'b110:  a_taken = a_a <  a_b;
            default: a_taken = a_a >= a_b;
        endcase
    end
    wire [31:0] a_pc4     = a_pc + (a_is_c ? 32'd2 : 32'd4);
    wire [31:0] a_pc_imm  = a_pc + a_imm;
    wire [31:0] a_rs1_imm = a_a + a_imm;
    wire        a_jump    = a_jal || a_jalr || (a_branch && a_taken);
    wire [31:0] a_target  = a_jalr ? {a_rs1_imm[31:1], 1'b0} : a_pc_imm;
    wire [31:0] a_npc     = a_jump ? a_target : a_pc4;
    wire        a_jump_mis = (RVC == 0) && a_jump && a_target[1];
    wire [31:0] a_result  = a_lui ? a_imm : a_auipc ? a_pc_imm : (a_jal || a_jalr) ? a_pc4 : alu_y;
    assign go_alu  = sel_alu_v;
    // A mispredicted branch or jump: everything younger goes, now. (Not if
    // it is about to trap itself, and not in a cycle in which something
    // older drops everything anyway.)
    wire [RB-1:0] a_age   = a_rob - head;
    wire        a_wrong   = a_npc != r_pnpc[a_rob];     // the fetch went elsewhere
    wire        early     = (EARLY != 0) && go_alu && !flush && a_wrong && !a_jump_mis;
    // Entry x of the buffer is younger than that branch.
    function [MDP_BITS-1:0] mdp_idx;
        /* verilator lint_off UNUSEDSIGNAL */
        input [31:0] pc;
        /* verilator lint_on UNUSEDSIGNAL */
        mdp_idx = pc[MDP_BITS:1];
    endfunction
    function younger;
        input [RB-1:0] x;
        input [RB-1:0] hd;
        input [RB-1:0] age;
        younger = (x - hd) > age;
    endfunction
    assign w_alu   = go_alu && r_rdw[a_rob];
    assign w_alu_p = r_preg[a_rob];
    assign w_alu_v = a_result;

    // =================================================================
    // Execute: multiply and divide, one at a time
    // =================================================================
    reg           md_busy;
    reg [RB-1:0]  md_rob;
    reg [31:0]    md_a, md_b;
    reg [2:0]     md_f3;
    wire          md_done;
    wire [31:0]   md_result;
    wire          md_finish = md_busy && md_done;
    assign go_md   = sel_md_v && !md_busy;
    wire          md_cancel = early && md_busy && younger(md_rob, head, a_age);
    rv32_muldiv #(.MUL_FAST(MUL_FAST), .MUL_BITS(MUL_BITS)) muldiv (
        .clk    (clk),
        .rst    (rst),
        .valid  (md_busy),
        .leave  (md_finish || flush || md_cancel),
        .funct3 (md_f3),
        .a      (md_a),
        .b      (md_b),
        .done   (md_done),
        .result (md_result)
    );
    assign w_md   = md_finish && !flush && r_rdw[md_rob];
    assign w_md_p = r_preg[md_rob];
    assign w_md_v = md_result;

    // =================================================================
    // Execute: multiply, a new one every cycle (MULP != 0)
    // =================================================================
    // Nothing holds a multiplication back: the pipeline always takes it.
    wire [RB-1:0] mp_in_rob = q_rob[sel_mp[QB-1:0]];
    wire          go_mp     = sel_mp_v;
    wire          mp_done;
    wire [RB-1:0] mp_rob;
    generate
        if (MULP != 0) begin : g_mulp
            ooo_mul #(.STAGES(MULP), .RB(RB)) mul (
                .clk       (clk),
                .rst       (rst),
                .start     (go_mp && !(early && younger(mp_in_rob, head, a_age))),
                .start_rob (mp_in_rob),
                .funct3    (r_f3[mp_in_rob][1:0]),
                .a         (prf[q_p1[sel_mp[QB-1:0]]]),
                .b         (prf[q_p2[sel_mp[QB-1:0]]]),
                .flush     (flush),
                .kill      (early),
                .head      (head),
                .age       (a_age),
                .done      (mp_done),
                .done_rob  (mp_rob),
                .result    (w_mp_v)
            );
        end else begin : g_no_mulp
            assign mp_done = 1'b0;
            assign mp_rob  = {RB{1'b0}};
            assign w_mp_v  = 32'd0;
        end
    endgenerate
    assign w_mp   = mp_done && !flush && r_rdw[mp_rob];
    assign w_mp_p = r_preg[mp_rob];

    // =================================================================
    // The data bus: one request at a time, from three places.
    // =================================================================
    localparam [2:0] B_HEAD = 3'd0, B_PTW = 3'd1, B_SPEC = 3'd2, B_SB = 3'd3, B_RF = 3'd4;
    reg         bus_wait;               // a request (not a store buffer's) was accepted and its answer is not there yet
    reg  [2:0]  bus_owner;              // whose
    reg         held;                   // a request was offered and not accepted
    reg  [2:0]  held_who;
    reg  [31:0] held_addr, held_wdata;
    reg  [3:0]  held_wstrb;
    reg  [1:0]  held_fb;                // (a refill's read: of which fill buffer)
    // The store buffer (docs/OOO.md, "The store buffer"): stores that
    // have retired, oldest first, on their way to the bus. One is put on
    // the bus whenever the bus takes a request, without waiting for the
    // answers of those before it; while there is one here, nothing else
    // of this core's is put on the data bus, so that every other access
    // finds memory as the retired stores left it.
    localparam SBN = (SB == 0) ? 1 : SB;
    localparam SBB = (SBN <= 2) ? 1 : $clog2(SBN);
    reg  [29:0] sb_word  [0:SBN-1];
    reg  [3:0]  sb_strb  [0:SBN-1];
    reg  [31:0] sb_data  [0:SBN-1];
    reg  [SBB-1:0] sb_h, sb_t;
    reg  [SBB:0]   sb_n;
    wire        sb_push;                // the store at the head goes in
    wire [SBB-1:0] sb_t2 = sb_t + {{(SBB-1){1'b0}}, sb_push};   // where a second store of the cycle goes
    wire        sb_req   = (SB != 0) && sb_n != {(SBB+1){1'b0}};
    // Nothing of the buffer's is left that the bus has not accepted.
    wire        sb_quiet = !sb_req && !(held && held_who == B_SB);
    // Requests whose answers are still to come, oldest first: is it a
    // store buffer's write (whose answer nobody waits for)? The memory
    // model answers late (MEM_LAT) and in order; the bus itself still has
    // one request at a time (p_wait: bus rule 3).
    localparam OQ = 16;
    reg  [OQ-1:0] oq_sb;                // nobody waits for it: a store buffer's write, or a refill's read
    reg  [OQ-1:0] oq_rf;                // a refill's read
    reg  [2:0]  oq_off [0:OQ-1];        // ... of this word of the line
    reg  [1:0]  oq_fb  [0:OQ-1];        // ... for this fill buffer
    reg  [3:0]  oq_h, oq_t;
    reg  [4:0]  oq_n;
    reg         p_wait;                 // the bus has accepted a request and not answered it
    wire        p_free   = !p_wait || dbus_rsp_valid;
    wire        oq_room  = oq_n < 5'd15;
    wire        rsp_n    = da_rsp_valid && !oq_sb[oq_h];     // an answer somebody waits for
    wire        bus_free = !bus_wait || rsp_n;
    wire        hd_req;                 // the retiring instruction wants the bus
    wire [31:0] hd_req_addr, hd_req_wdata;
    wire [3:0]  hd_req_wstrb;
    wire        sp_req;                 // a speculative load does
    wire [31:0] sp_req_addr;
    // The refill of lines of the data cache (docs/OOO.md, "The refill
    // of a line", "Several refills at a time"). A line that is being
    // fetched has a fill buffer: its address and which of its words are
    // still to be asked for and still to come. The reads are reads
    // nobody waits for, one whenever the bus takes a request and nothing
    // else wants it, their answers in the order of the requests (the
    // memory model takes a request a cycle). NF lines at a time.
    localparam NF = (DC_FILLS < 1) ? 1 : (DC_FILLS > 4) ? 4 : DC_FILLS;
    reg  [26:0] rf_line [0:3];          // the line (a word address without its last three bits)
    reg  [2:0]  rf_base [0:3];          // the word asked for first; the others in order behind it
    reg  [7:0]  rf_todo [0:3];          // words still to be asked for
    reg  [7:0]  rf_keep [0:3];          // words whose answer is still to come and will be kept
    reg  [3:0]  rf_out  [0:3];          // reads offered to the bus and not answered
    reg  [3:0]  rf_fresh;               // nothing of this line has been asked for yet
    reg  [3:0]  rf_st;                  // it was begun for a store: nobody waits for more than its first word
    wire [3:0]  rf_has_todo = {rf_todo[3] != 8'd0, rf_todo[2] != 8'd0, rf_todo[1] != 8'd0, rf_todo[0] != 8'd0};
    wire [3:0]  rf_busy     = rf_has_todo | {rf_out[3] != 4'd0, rf_out[2] != 4'd0, rf_out[1] != 4'd0, rf_out[0] != 4'd0};
    function [2:0] rf_first;            // the first word to ask for: from `base` on, and round
        input [2:0] base;
        input [7:0] todo;
        integer     k;
        reg [2:0]   c;
        begin
            rf_first = base;
            for (k = 7; k >= 0; k = k - 1) begin
                c = base + k[2:0];
                if (todo[c])
                    rf_first = c;
            end
        end
    endfunction
    // Which buffer asks next: one that has asked for nothing yet (the
    // word somebody is waiting for is its first); else one begun for a
    // load; a line begun for a store last (its stores, as they retire,
    // take the words they write off the list, and the bus has enough
    // to carry without reads of words about to be overwritten).
    wire [3:0]  rf_ft    = rf_has_todo & rf_fresh;
    wire [3:0]  rf_lt    = rf_has_todo & ~rf_st;
    wire [3:0]  rf_cand  = (rf_ft != 4'd0) ? rf_ft : (rf_lt != 4'd0) ? rf_lt : rf_has_todo;
    wire [1:0]  rf_sel   = rf_cand[0] ? 2'd0 : rf_cand[1] ? 2'd1 : rf_cand[2] ? 2'd2 : {2{rf_cand[3]}};
    wire [2:0]  rf_next  = rf_first(rf_base[rf_sel], rf_todo[rf_sel]);
    wire        rf_req   = (DC_REFILL != 0) && rf_has_todo != 4'd0;
    // A buffer that is free.
    wire [3:0]  rf_idle  = ~rf_busy & ((4'd1 << NF) - 4'd1);
    wire        rf_free  = rf_idle != 4'd0;
    wire [1:0]  rf_new   = rf_idle[0] ? 2'd0 : rf_idle[1] ? 2'd1 : rf_idle[2] ? 2'd2 : {2{rf_idle[3]}};
    wire        any_req  = hd_req || mmu_req_valid || sp_req;
    wire        own_req  = bus_free && any_req;         // one whose answer is waited for
    wire [2:0]  pick     = sb_req ? B_SB : !own_req ? B_RF : hd_req ? B_HEAD : mmu_req_valid ? B_PTW : B_SPEC;
    wire [2:0]  req_who  = held ? held_who : pick;
    assign dq_valid       = held || (p_free && oq_room && (sb_req || own_req || rf_req));
    assign dbus_req_addr  = held ? held_addr  : sb_req ? {sb_word[sb_h], 2'b00} :
                            !own_req ? {rf_line[rf_sel], rf_next, 2'b00} :
                            hd_req ? hd_req_addr : mmu_req_valid ? mmu_req_addr : sp_req_addr;
    assign dbus_req_wdata = held ? held_wdata : sb_req ? sb_data[sb_h] : (own_req && hd_req) ? hd_req_wdata : 32'd0;
    assign dbus_req_wstrb = held ? held_wstrb : sb_req ? sb_strb[sb_h] : (own_req && hd_req) ? hd_req_wstrb : 4'd0;
    assign dbus_req_ptw   = dbus_req_valid && req_who == B_PTW;
    wire        bus_fire  = dq_valid && dq_ready;
    wire        hd_fire   = bus_fire && req_who == B_HEAD;
    wire        ptw_fire  = bus_fire && req_who == B_PTW;
    wire        sp_offer  = dq_valid && req_who == B_SPEC && !held;   // offered now for the first time
    wire        sp_fire   = bus_fire && req_who == B_SPEC;
    // (It leaves the buffer when it is first offered: from then on the
    // request is the bus's, or kept in held_*.)
    wire        sb_pop    = dq_valid && req_who == B_SB && !held;
    // (So does a refill's read leave rf_todo.)
    wire        rf_offer  = dq_valid && req_who == B_RF && !held;
    wire [1:0]  rf_sel_q  = held ? held_fb : rf_sel;    // the buffer of the request on the bus
    wire        rf_rsp    = da_rsp_valid && oq_rf[oq_h];
    wire [2:0]  rf_rsp_off = oq_off[oq_h];
    wire [1:0]  rf_rsp_fb  = oq_fb[oq_h];
    // Is line `l` being fetched, and is its word `w` still to come?
    function rf_has;
        input [26:0] l;
        input [3:0]  busy;
        input [26:0] l0, l1, l2, l3;
        begin
            rf_has = (busy[0] && l0 == l) || (busy[1] && l1 == l) || (busy[2] && l2 == l) || (busy[3] && l3 == l);
        end
    endfunction
    `define RF_HAS(l) rf_has(l, rf_busy, rf_line[0], rf_line[1], rf_line[2], rf_line[3])
    wire        hd_rsp    = bus_wait && rsp_n && bus_owner == B_HEAD;
    wire        ptw_rsp   = bus_wait && rsp_n && bus_owner == B_PTW;
    wire        sp_rsp    = bus_wait && rsp_n && bus_owner == B_SPEC;
    // For testbenches: this request is the write of a store that retired
    // before (dut.dbus_req_sb), and the store retiring now has gone into
    // the store buffer (dut.wb_sb, below).
    wire        dbus_req_sb = dbus_req_valid && req_who == B_SB;
    // For testbenches: this request is a speculative read (a load's, or
    // a refill's: a read of memory that belongs to no instruction).
    wire        dbus_req_spec = dbus_req_valid && (req_who == B_SPEC || req_who == B_RF);

    // =================================================================
    // The second level (rtl_ooo/ooo_l2.v; docs/OOO.md, "The second
    // level")
    // =================================================================
    // A read that may be made ahead of retirement (a fetch from plain
    // memory; a speculative load's read or a refill's) and whose word
    // the second level has is answered there and is not put on the bus.
    // Everything else goes to the bus as it always did: every write, the
    // retiring instruction's own reads, the page table walker's, and
    // whatever is not plain memory. A request the bus was offered and
    // has not accepted stays on the bus, whatever has arrived meanwhile
    // (bus rule 5).
    wire        i_plain = (iq_addr & SPEC_MASK) == SPEC_BASE;
    wire        d_plain = (dbus_req_addr & SPEC_MASK) == SPEC_BASE;
    assign      ibus_req_addr = iq_addr;
    generate
        if (L2 != 0) begin : l2
            reg  i_again;               // offered to the bus in the last cycle and not accepted
            wire l2_ihit, l2_dhit;
            always @(posedge clk)
                i_again <= !rst && ibus_req_valid && !ibus_req_ready;
            ooo_l2 #(.L2_BITS(L2_BITS), .L2_LAT(L2_LAT)) c (
                .clk (clk), .rst (rst),
                .i_look      (iq_valid && i_plain && !i_again),
                .i_word      (iq_addr[31:2]),
                .i_hit       (l2_ihit),
                .i_fire      (iq_valid && iq_ready),
                .i_fill      (i_plain),
                .i_m_valid   (il_rsp_valid),
                .i_m_err     (il_rsp_err),
                .i_m_rdata   (il_rsp_rdata),
                .i_rsp_valid (ia_rsp_valid),
                .i_rsp_err   (ia_rsp_err),
                .i_rsp_rdata (ia_rsp_rdata),
                .d_look      (dq_valid && !held && (req_who == B_SPEC || req_who == B_RF) && d_plain),
                .d_word      (dbus_req_addr[31:2]),
                .d_hit       (l2_dhit),
                .d_fire      (bus_fire),
                .d_fill      (d_plain),
                .d_wstrb     (dbus_req_wstrb),
                .d_wdata     (dbus_req_wdata),
                .d_m_valid   (dl_rsp_valid),
                .d_m_err     (dl_rsp_err),
                .d_m_rdata   (dl_rsp_rdata),
                .d_rsp_valid (da_rsp_valid),
                .d_rsp_err   (da_rsp_err),
                .d_rsp_rdata (da_rsp_rdata),
                .x_en        (mp_snoop_valid),
                .x_word      (mp_snoop_word)
            );
            assign ibus_req_valid = iq_valid && !l2_ihit;
            assign iq_ready       = l2_ihit || ibus_req_ready;
            assign dbus_req_valid = dq_valid && !l2_dhit;
            assign dq_ready       = l2_dhit || dbus_req_ready;
        end else begin : no_l2
            assign ibus_req_valid = iq_valid;
            assign iq_ready       = ibus_req_ready;
            assign dbus_req_valid = dq_valid;
            assign dq_ready       = dbus_req_ready;
            assign ia_rsp_valid   = il_rsp_valid;
            assign ia_rsp_err     = il_rsp_err;
            assign ia_rsp_rdata   = il_rsp_rdata;
            assign da_rsp_valid   = dl_rsp_valid;
            assign da_rsp_err     = dl_rsp_err;
            assign da_rsp_rdata   = dl_rsp_rdata;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_l2 = &{1'b0, i_plain, d_plain, 1'b0};
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    // =================================================================
    // Retirement: the head of the reorder buffer
    // =================================================================
    wire          h_v     = !rob_empty;
    wire [31:0]   h_pc    = r_pc[head];
    wire [31:0]   h_insn  = r_insn[head];
    wire [31:0]   h_imm   = r_imm[head];
    wire [2:0]    h_f3    = r_f3[head];
    wire [31:0]   h_a     = prf[r_ps1[head]];
    wire [31:0]   h_b     = prf[r_ps2[head]];
    wire          h_is_c  = (RVC != 0) && h_insn[1:0] != 2'b11;
    wire [31:0]   h_pc4   = h_pc + (h_is_c ? 32'd2 : 32'd4);

    wire          irq_pending, irq_any;
    wire [3:0]    irq_code;

    // ---- memory operations done at retirement: stores, LR, SC, AMOs and
    // the loads that could not be done before. One or two bus requests
    // (two words, or an AMO's read and write), as in the pipeline's EX.
    localparam [1:0] HS_IDLE = 2'd0,    // about to make the first request
                     HS_W1   = 2'd1,    // waiting for its answer
                     HS_GAP  = 2'd2,    // about to make the second
                     HS_W2   = 2'd3;
    reg  [1:0]  hs;
    reg  [31:0] first_rdata;
    reg  [29:0] first_pword, req_pword;
    reg         walk_pf, walk_af;
    reg         resv_valid;
    reg  [29:0] resv_word;
    reg  [29:0] resv_pword;             // the physical word, for the other cores' stores

    wire        h_store  = r_store[head] || r_sc[head];
    wire        h_loadop = r_load[head] || r_lr[head];
    wire        h_memop  = h_v && !r_trap[head] &&
                           ((r_store[head] && !r_sc[head] && r_cap[head]) || r_sc[head] || r_lr[head] || r_amo[head] ||
                            (r_load[head] && !r_lr[head] && r_slow[head]));
    wire        h_second = hs == HS_GAP || hs == HS_W2;
    // A store that was captured with everything known (one word,
    // translated, permitted) is written from what was kept: it needs
    // neither the TLB nor PMP again. Nothing that could change either
    // retires between its capture and its write without dropping it.
    wire        h_known  = r_store[head] && !r_sc[head] && r_cap[head] && r_sknown[head];
    wire        h_asking = h_memop && !h_known && (hs == HS_IDLE || hs == HS_GAP);   // uses the TLB and PMP ports now
    wire [31:0] h_addr   = h_a + h_imm;
    wire [1:0]  h_off    = h_addr[1:0];
    wire [3:0]  h_mask   = (h_f3[1:0] == 2'b00) ? 4'b0001 : (h_f3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [7:0]  h_lanes8 = {4'b0000, h_mask} << h_off;
    wire [63:0] h_wdata8 = {32'd0, h_b} << {h_off, 3'b000};
    wire        h_split  = ((h_loadop || h_store) && !r_amo[head] && h_lanes8[7:4] != 4'b0000) || r_amo[head];
    wire [29:0] h_word   = h_addr[31:2] + {29'd0, h_second && !r_amo[head]};
    wire        h_a_mis  = (r_lr[head] || r_sc[head] || r_amo[head]) && h_addr[1:0] != 2'b00;
    wire        h_sc_fail = r_sc[head] && !(resv_valid && resv_word == h_addr[31:2]);
    wire        amo_lt   = (h_insn[30] ? 1'b0 : (first_rdata[31] ^ h_b[31])) ? first_rdata[31] : (first_rdata < h_b);
    reg  [31:0] amo_wdata;
    always @* begin
        case (h_insn[31:27])
            5'b00001: amo_wdata = h_b;
            5'b00000: amo_wdata = first_rdata + h_b;
            5'b00100: amo_wdata = first_rdata ^ h_b;
            5'b01100: amo_wdata = first_rdata & h_b;
            5'b01000: amo_wdata = first_rdata | h_b;
            default:  amo_wdata = (amo_lt ^ h_insn[29]) ? first_rdata : h_b;
        endcase
    end

    // Translation and protection of a data address: one TLB port and one
    // PMP port, the retiring instruction's when it asks, otherwise the
    // speculative side's (below).
    wire [1:0]  dpriv    = (priv == PRV_M && st_mprv) ? st_mpp : priv;
    wire        d_xlate  = S && satp_mode && dpriv != PRV_M;
    wire [29:0] s_word;                 // the speculative side's word
    wire        s_write;
    wire [29:0] x_word   = h_asking ? h_word : s_word;
    wire        x_write  = h_asking ? (h_store || r_amo[head]) : s_write;
    assign      d_vpn    = x_word[29:10];
    wire        d_perm_ok = (x_write ? d_pte[2] : (d_pte[1] || (st_mxr && d_pte[3]))) &&
                            (d_pte[4] ? (dpriv == PRV_U || st_sum) : dpriv == PRV_S) &&
                            d_pte[6] && (!x_write || d_pte[7]);
    wire [29:0] d_pword  = d_xlate ? {d_ppn[19:0], x_word[9:0]} : x_word;
    wire        d_good   = !d_xlate || (d_hit && d_perm_ok && d_ppn[21:20] == 2'b00);

    wire        h_cand   = h_asking && !h_sc_fail && !h_a_mis;
    wire        h_miss   = d_xlate && h_cand && !d_hit && !walk_pf && !walk_af;
    assign      d_walk   = h_miss;
    wire        h_wfault = mmu_fault && mmu_fault_data && h_miss && mmu_fault_vpn == d_vpn;
    wire        h_page_fault = d_xlate && h_cand && ((d_hit && !d_perm_ok) || walk_pf);
    wire        h_xlate_af   = d_xlate && h_cand && (walk_af || (d_hit && d_perm_ok && d_ppn[21:20] != 2'b00));
    wire        h_pmp_fault  = h_cand && pmp_d_deny && (!d_xlate || (d_hit && d_perm_ok));
    wire [31:0] h_fault_addr = h_second ? {h_word, 2'b00} : h_addr;
    // The access traps before it reaches the bus.
    wire        h_mem_exc = h_asking && (h_a_mis || h_page_fault || h_xlate_af || h_pmp_fault);
    wire [3:0]  h_mem_cause = h_a_mis ? (h_loadop ? CAUSE_LOAD_MISALIGNED : CAUSE_STORE_MISALIGNED) :
                              h_page_fault ? (h_loadop ? CAUSE_LOAD_PAGE : CAUSE_STORE_PAGE) :
                                             (h_loadop ? CAUSE_LOAD_ACCESS : CAUSE_STORE_ACCESS);
    wire [31:0] h_mem_tval  = h_a_mis ? h_addr : h_fault_addr;
    // The answer to its request is an error.
    wire        h_bus_err = h_memop && hd_rsp && da_rsp_err;
    wire [31:0] h_bus_err_addr = (hs == HS_W2 && !r_amo[head]) ? {h_addr[31:2] + 30'd1, 2'b00} : h_addr;

    // An interrupt is taken on whatever is at the head, before it does
    // anything: not once it has put a request on the bus.
    wire        irq_now  = h_v && irq_pending && hs == HS_IDLE && !(held && held_who == B_HEAD);

    wire        h_amo_write = r_amo[head] && h_second;
    // Three ways to the bus from here: the general one (a_req), a known
    // store at the head (k_req), and a known store that will be at the
    // head in the next cycle, because what is there now retires in this
    // one (p_req): its write goes out a cycle early, so that stores one
    // after another retire one a cycle. It cannot be interrupted any more
    // then, so it is not sent ahead while an interrupt is waiting.
    wire        c_ok;
    // LR, SC and the AMOs make their requests with the bus lock held
    // (rtl_mp/mp_bus.v): no other core's write is accepted between an
    // AMO's read and its write, between SC's look at the reservation and
    // its write, or between LR's read and the reservation it makes when
    // it retires. The lock is asked for as long as such an instruction
    // is at the head.
    wire        h_atomic = h_v && !r_trap[head] && (r_lr[head] || r_sc[head] || r_amo[head]);
    assign      mp_lock_req = h_atomic;
    wire        a_req    = h_cand && !irq_now && !h_mem_exc && !h_miss && !mmu_busy &&
                           (!h_atomic || mp_lock_grant);
    wire        dc_line_here;         // the cache has words of the line the head's store writes
    wire        dc_nx_here;           // ... and of the line the store behind what retires now writes
    // A known store whose line the data cache has words of goes into the
    // store buffer and retires at once. (The line being there says that
    // the address is memory that has answered before: a write to it will
    // not be refused later, when there is no instruction left to trap.)
    wire        h_sb_elig = (SB != 0) && h_memop && h_known && hs == HS_IDLE && !irq_now &&
                            !(held && held_who == B_HEAD) && dc_line_here;
    wire        h_sb_go  = h_sb_elig && sb_n != SBN[SBB:0];
    // A store whose line is on its way waits for the first word of it:
    // then it can go into the store buffer. (The wait ends: every read
    // of a refill is answered.)
    wire        h_rf_wait = (SB != 0) && h_memop && h_known && `RF_HAS(r_pword[head][29:3]);
    wire        k_req    = h_memop && h_known && hs == HS_IDLE && !irq_now && !h_sb_elig && !h_rf_wait;
    // (The entry that will be at the head: behind everything that
    // retires in this cycle, x_n of them besides the head itself.)
    reg  [3:0]  x_n;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [RB+3:0] x_n_w  = {{RB{1'b0}}, x_n};           // as wide as a count of entries, and wider
    /* verilator lint_on UNUSEDSIGNAL */
    wire [RB-1:0] nx     = head + {{(RB-1){1'b0}}, 1'b1} + x_n_w[RB-1:0];
    wire        n_known  = count > x_n_w[RB:0] + {{RB{1'b0}}, 1'b1} && !r_trap[nx] && r_store[nx] && !r_sc[nx] &&
                           r_cap[nx] && r_sknown[nx];
    // (Not past stores that are still in the store buffer, or go in now;
    // and not a store that can go into the buffer itself in the next
    // cycle and retire there and then.)
    reg         x_st;                 // a store behind the head retires into the store buffer now
    // ---- a second store a cycle (docs/OOO.md, "A second store a cycle")
    // The first store behind the head among the entries that could
    // retire with it, found from what the entries are alone (before it
    // is known how far the group goes): the one store besides the head
    // that may go into the store buffer in this cycle.
    reg           xs_v, xs_v_t;
    reg  [RB-1:0] xs_idx, xs_idx_t;
    integer       xs;
    always @* begin
        xs_v_t = 1'b0; xs_idx_t = head;
        for (xs = RW - 1; xs >= 1; xs = xs - 1)
            if (r_store[head + xs[RB-1:0]]) begin
                xs_v_t   = 1'b1;
                xs_idx_t = head + xs[RB-1:0];
            end
        xs_v   = (ST2 != 0) && (SB != 0) && xs_v_t;
        xs_idx = xs_idx_t;
    end
    wire          dc_xs_here;           // the cache has words of that store's line
    // It is known (one word, translated, permitted), and the buffer has
    // room for it behind the head's own store, if the head is one.
    wire [SBB+1:0] sb_n_h = {1'b0, sb_n} + {{(SBB+1){1'b0}}, h_sb_go};
    // Not while a refill has a read to put on the bus and the buffer
    // holds a store already: the buffer's writes go first on the bus,
    // and one more of them now is one more cycle before that read (with
    // a memory that answers late, `memcpy` was up to 4.5% slower without
    // this: docs/OOO.md).
    wire          xs_hold = rf_req && sb_n_h != {(SBB+2){1'b0}};
    wire          xs_ok  = !r_trap[xs_idx] && !r_sc[xs_idx] && r_cap[xs_idx] && r_sknown[xs_idx] &&
                           dc_xs_here && sb_n_h < SBN[SBB+1:0] && !xs_hold;
    wire          sb_push2 = x_st;
    wire        p_req    = c_ok && !flush && n_known && !irq_pending && !sb_req && !h_sb_go && !x_st &&
                           !((SB != 0) && (dc_nx_here || `RF_HAS(r_pword[nx][29:3])));
    wire [3:0]  a_wstrb  = h_amo_write ? 4'b1111 :
                           !h_store    ? 4'b0000 :
                           h_second    ? h_lanes8[7:4] : h_lanes8[3:0];
    assign hd_req       = a_req || k_req || p_req;
    assign hd_req_addr  = p_req ? {r_pword[nx], 2'b00} : k_req ? {r_pword[head], 2'b00} : {d_pword, 2'b00};
    assign hd_req_wstrb = p_req ? r_lanes[nx] : k_req ? r_lanes[head] : a_wstrb;
    assign hd_req_wdata = p_req ? r_mdata[nx] : k_req ? r_mdata[head] :
                          (a_wstrb == 4'b0000) ? 32'd0 :
                          r_amo[head] ? amo_wdata :
                          h_second    ? h_wdata8[63:32] : h_wdata8[31:0];

    // The access is complete with this answer (or without one: a failing SC).
    wire        h_last_rsp = h_memop && hd_rsp && !da_rsp_err && (hs == HS_W2 || (hs == HS_W1 && !h_split));
    wire        h_first_rsp = h_memop && hd_rsp && !da_rsp_err && hs == HS_W1 && h_split;
    wire        h_sc_skip  = h_asking && hs == HS_IDLE && r_sc[head] && h_sc_fail && !h_a_mis;
    wire [31:0] load_lo  = (hs == HS_W2) ? first_rdata : da_rsp_rdata;
    wire [23:0] load_hi  = (hs == HS_W2) ? da_rsp_rdata[23:0] : 24'd0;
    reg  [31:0] h_load_raw;
    always @* begin
        case (h_off)
            2'd0:    h_load_raw = load_lo;
            2'd1:    h_load_raw = {load_hi[7:0],  load_lo[31:8]};
            2'd2:    h_load_raw = {load_hi[15:0], load_lo[31:16]};
            default: h_load_raw = {load_hi[23:0], load_lo[31:24]};
        endcase
    end
    function [3:0] lanes_of;
        input [1:0] f;
        lanes_of = (f == 2'b00) ? 4'b0001 : (f == 2'b01) ? 4'b0011 : 4'b1111;
    endfunction
    function [31:0] bytes_of;
        input [3:0] m;
        bytes_of = {{8{m[3]}}, {8{m[2]}}, {8{m[1]}}, {8{m[0]}}};
    endfunction
    function [31:0] extend;
        input [2:0]  f3;
        input [31:0] raw;
        begin
            case (f3)
                3'b000:  extend = {{24{raw[7]}},  raw[7:0]};
                3'b001:  extend = {{16{raw[15]}}, raw[15:0]};
                3'b100:  extend = {24'd0, raw[7:0]};
                3'b101:  extend = {16'd0, raw[15:0]};
                default: extend = raw;
            endcase
        end
    endfunction
    wire [31:0] h_load_val = extend(h_f3, h_load_raw);
    wire [31:0] h_bmask    = {{8{h_mask[3]}}, {8{h_mask[2]}}, {8{h_mask[1]}}, {8{h_mask[0]}}};

    // ---- CSR instructions
    wire [31:0] csr_rdata_m, pmp_rdata, trap_vector, mepc, sepc;
    wire        csr_is_pmp = h_insn[31:22] == 10'b0011_1010_00 || h_insn[31:24] == 8'h3b;
    wire [31:0] csr_rdata  = csr_is_pmp ? pmp_rdata : csr_rdata_m;
    wire [31:0] csr_operand = r_csri[head] ? {27'd0, h_insn[19:15]} : h_a;
    wire [31:0] csr_wdata  = (h_f3[1:0] == 2'b01) ? csr_operand :
                             (h_f3[1:0] == 2'b10) ? (csr_rdata |  csr_operand) :
                                                    (csr_rdata & ~csr_operand);

    // ---- what happens to the head in this cycle
    wire h_simple = h_v && !r_trap[head] && (r_csr[head] || r_mret[head] || r_sret[head] || r_sfence[head] ||
                                             r_fencei[head] || r_wfi[head] || r_fence[head]);
    wire h_plain  = h_v && !r_trap[head] && !h_simple && r_done[head] &&
                    !(r_store[head] || r_sc[head] || r_lr[head] || r_amo[head]) && !(r_load[head] && r_slow[head]);
    // It retires as a trap ...
    wire c_irq    = irq_now;
    wire c_trap   = c_irq || (h_v && hs == HS_IDLE && r_trap[head]) || (h_plain && r_exc[head]) ||
                    h_mem_exc || h_bus_err;
    // ... or as itself.
    // (FENCE.I waits for the store buffer: what is fetched after it must
    // find every store before it in memory.)
    // (So does FENCE: what another core loads after it must be what
    // the stores before it wrote.)
    wire h_simple_go = h_simple && !((r_fencei[head] || r_fence[head]) && !sb_quiet);
    assign c_ok   = !c_trap && (h_simple_go || (h_plain && !r_exc[head]) || h_last_rsp || h_sc_skip || h_sb_go);
    assign sb_push = c_ok && h_sb_go;
    wire commit   = c_trap || c_ok;

    wire do_csr    = c_ok && r_csr[head];
    wire do_mret   = c_ok && r_mret[head];
    wire do_sret   = c_ok && r_sret[head];
    wire do_sfence = c_ok && r_sfence[head];
    wire do_fencei = c_ok && r_fencei[head];
    wire csr_wen   = do_csr && r_csrw[head];
    wire c_misp    = c_ok && h_plain && r_misp[head];
    // A load that was made too early and has been made again now: what
    // is behind it may have used the wrong value.
    wire c_replay  = c_ok && r_replay[head];
    assign flush   = c_trap || do_csr || do_mret || do_sret || do_sfence || do_fencei || c_misp || c_replay;
    assign f_flush    = flush || early;
    assign f_flush_pc = flush ? flush_pc : a_npc;

    wire [3:0]  c_cause = c_irq                 ? irq_code :
                          r_trap[head]          ? r_cause[head] :
                          h_mem_exc             ? h_mem_cause :
                          h_bus_err             ? ((h_loadop && !r_amo[head]) ? CAUSE_LOAD_ACCESS : CAUSE_STORE_ACCESS) :
                                                  r_ecause[head];
    wire [31:0] c_tval  = c_irq                 ? 32'd0 :
                          r_trap[head]          ? ((r_cause[head] == CAUSE_FETCH_ACCESS || r_cause[head] == CAUSE_FETCH_PAGE) ?
                                                       h_pc + {30'd0, r_err2[head], 1'b0} :
                                                   r_cause[head] == CAUSE_ILLEGAL ? h_insn : 32'd0) :
                          h_mem_exc             ? h_mem_tval :
                          h_bus_err             ? h_bus_err_addr :
                                                  r_etval[head];
    wire [31:0] c_npc   = c_trap  ? trap_vector :
                          do_sret ? sepc :
                          do_mret ? mepc :
                          (h_plain) ? r_npc[head] : h_pc4;
    assign flush_pc = c_npc;

    // The value written to rd.
    wire        h_from_fsm = h_last_rsp || h_sc_skip;
    wire [31:0] h_fsm_val  = r_sc[head] ? {31'd0, h_sc_fail} : h_load_val;
    wire        h_fsm_wr   = h_from_fsm && r_rdw[head];
    assign w_hd   = c_ok && (h_fsm_wr || (do_csr && r_rdw[head]));
    assign w_hd_p = r_preg[head];
    assign w_hd_v = do_csr ? csr_rdata : h_fsm_val;
    wire [31:0] c_rd_val = w_hd ? w_hd_v : prf[r_preg[head]];

    assign mmu_flush = do_sfence || (csr_wen && h_insn[31:20] == 12'h180);
    // Whatever decides whether or how an address can be fetched has
    // changed, or the instructions themselves may have (FENCE.I): the
    // instruction cache starts again.
    assign ic_clear  = mmu_flush || do_fencei || (csr_wen && csr_is_pmp);

    // =================================================================
    // Execute: loads, speculatively; stores, captured
    // =================================================================
    wire [RB-1:0] m_rob   = q_rob[sel_mem[QB-1:0]];
    wire          m_is_ld = q_k[sel_mem[QB-1:0]] == K_LOAD;
    wire [31:0]   m_a     = prf[q_p1[sel_mem[QB-1:0]]];
    wire [31:0]   m_b     = prf[q_p2[sel_mem[QB-1:0]]];
    wire [31:0]   m_addr  = m_a + r_imm[m_rob];
    wire [2:0]    m_f3    = r_f3[m_rob];
    wire [3:0]    m_mask  = (m_f3[1:0] == 2'b00) ? 4'b0001 : (m_f3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [7:0]    m_lanes8 = {4'b0000, m_mask} << m_addr[1:0];
    wire [31:0]   m_wdata8 = m_b << {m_addr[1:0], 3'b000};  // (one word: a store over two is not captured)
    wire          m_one   = m_lanes8[7:4] == 4'b0000;
    assign        s_word  = m_addr[31:2];
    assign        s_write = !m_is_ld;
    // The ports are this side's when the retiring instruction is not asking.
    wire          m_turn  = sel_mem_v && !h_asking;
    wire          m_inspec = ({d_pword, 2'b00} & SPEC_MASK) == SPEC_BASE;
    // The address is one word, translated, permitted and plain memory.
    wire          m_easy  = m_one && d_good && !pmp_d_deny && m_inspec;

    // Older stores still in the buffer, against this load. An AMO or SC
    // counts as a store nobody knows the address of.
    reg           o_unknown, o_hit;
    reg           o_guess, o_guess_t;   // an older store's address is not known: the load may guess
    reg [3:0]     o_lanes;
    reg [31:0]    o_data;
    reg [RB-1:0]  o_idx;
    wire [RB-1:0] m_dist = m_rob - head;
    reg o_unknown_t;
    reg o_hit_t;
    reg [3:0] o_lanes_t;
    reg [31:0] o_data_t;
    always @* begin
        o_unknown_t = 1'b0; o_hit_t = 1'b0; o_lanes_t = 4'd0; o_data_t = 32'd0; o_idx = {RB{1'b0}};
        o_guess_t = 1'b0;
        // (Only a load asks: m_load, below, is all that uses the answer.)
        if (sel_mem_v && m_is_ld)
        for (j = 0; j < NR; j = j + 1) begin
            if (j[RB-1:0] < m_dist) begin
            o_idx = head + j[RB-1:0];
                if (r_store[o_idx] && !r_sc[o_idx] && !r_aknown[o_idx])
                    o_guess_t = 1'b1;
                else if (r_amo[o_idx] || r_sc[o_idx] || (r_store[o_idx] && !r_aok[o_idx]))
                    o_unknown_t = 1'b1;
                else if (r_store[o_idx] && r_pword[o_idx] == d_pword && (r_lanes[o_idx] & m_lanes8[3:0]) != 4'd0) begin
                    // The youngest such store is what the load would see.
                    // If its data is not there yet it covers nothing,
                    // and the load waits.
                    o_hit_t   = 1'b1;
                    o_lanes_t = r_sknown[o_idx] ? r_lanes[o_idx] : 4'd0;
                    o_data_t  = r_mdata[o_idx];
                end
            end
        end
        // Past a store whose address is not known only if that is
        // switched on and this load was not wrong lately.
        o_unknown = o_unknown_t || (o_guess_t && (MDP == 0 || sw_wait));
        o_guess = o_guess_t;
        o_hit = o_hit_t;
        o_lanes = o_lanes_t;
        o_data = o_data_t;
    end
    // Loads that guessed wrong: a bit for each of 2^MDP_BITS places, by
    // the load's address in the program, set when a store turns out to
    // have been the load's, and all cleared every 2^MDP_CLEAR cycles
    // (a load that depended on a store once need not always).
    reg  [(1 << MDP_BITS)-1:0] sw;
    reg  [MDP_CLEAR-1:0]       sw_age;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]   sw_pc   = r_pc[m_rob];
    /* verilator lint_on UNUSEDSIGNAL */
    wire          sw_wait = sw[sw_pc[MDP_BITS:1]];
    wire          o_covers = o_hit && (o_lanes & m_lanes8[3:0]) == m_lanes8[3:0];

    // The data cache: the word, if it is there. Asked only when no older
    // store in the buffer touches the load's bytes; what the buffer's
    // stores have not written yet is not in the cache either.
    wire          dc_hit;
    wire [31:0]   dc_word;
    wire          dc_fill;              // a speculative read's answer: a word of memory
    wire [7:0]    dc_lwv;               // the words the cache has of the load's line
    // A refill's answer, if no write to its word has been seen since the
    // refill began (rf_keep): such an answer may be older than the write.
    wire          rf_fill = rf_rsp && !da_rsp_err && rf_keep[rf_rsp_fb][rf_rsp_off];
    // What the cache is told of as a write (its w_en, below).
    wire          dcw_en;
    wire [29:0]   dcw_word;
    wire [26:0]   pf_line;              // the line the prefetcher would fetch
    wire [26:0]   pf1_line, pf2_line;   // ... for the memory port's access, and for the second load
    wire          pf_here;              // the cache has words of the line ahead of the memory port's access
    wire          pf2_here;             // ... and of the second load's
    wire          pfq_here;             // ... and of a prefetch that is waiting to start
    reg  [29:0]   ld_pword;
    generate
        if (DCACHE != 0) begin : dcache
            ooo_dcache #(.DC_BITS(DC_BITS)) dc (
                .clk     (clk),
                .rst     (rst),
                // A write answered with an error: what memory holds now
                // is not known here.
                .clear   (hd_rsp && da_rsp_err),
                .l_word  (d_pword),
                .l_hit   (dc_hit),
                .l_data  (dc_word),
                .l_wv    (dc_lwv),
                .m_word  (m2_pword),
                .m_hit   (dc2_hit),
                .m_data  (dc2_word),
                .p_lword (r_pword[head][29:3]),
                .p_here  (dc_line_here),
                .q_lword (r_pword[nx][29:3]),
                .q_here  (dc_nx_here),
                .r_lword (pf1_line),
                .r_here  (pf_here),
                .s_lword (pf2_line),
                .s_here  (pf2_here),
                .t_lword (pfq_line),
                .t_here  (pfq_here),
                .u_lword (r_pword[xs_idx][29:3]),
                .u_here  (dc_xs_here),
                // (Also if the load it was read for has been dropped.)
                .f_en    (dc_fill || rf_fill),
                .f_word  (rf_fill ? {rf_line[rf_rsp_fb], rf_rsp_off} : ld_pword),
                .f_data  (da_rsp_rdata),
                // A store's write: as it goes into the store buffer,
                // or else as the bus accepts it (never both in a cycle:
                // what goes into the buffer is the head, and no other
                // write of the head's side is on its way then).
                .w_en    (dcw_en),
                .w_alloc (sb_push || (dbus_req_addr & SPEC_MASK) == SPEC_BASE),
                .w_word  (dcw_word),
                .w_strb  (sb_push ? r_lanes[head] : dbus_req_wstrb),
                .w_data  (sb_push ? r_mdata[head] : dbus_req_wdata),
                // The second store of the cycle, behind the head: the
                // younger of the two.
                .w2_en   (sb_push2),
                .w2_word (r_pword[xs_idx]),
                .w2_strb (r_lanes[xs_idx]),
                .w2_data (r_mdata[xs_idx]),
                // Another core's write: the word here is memory's no more.
                .x_en    (mp_snoop_valid),
                .x_word  (mp_snoop_word)
            );
        end else begin : no_dcache
            assign dc_hit  = 1'b0;
            assign dc_word = 32'd0;
            assign dc_lwv  = 8'd0;
            assign dc2_hit  = 1'b0;
            assign dc2_word = 32'd0;
            assign pf_here = 1'b0;
            assign pf2_here = 1'b0;
            assign pfq_here = 1'b0;
            assign dc_line_here = 1'b0;
            assign dc_nx_here = 1'b0;
            assign dc_xs_here = 1'b0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_dc = &{1'b0, dc_fill, rf_fill, dcw_en, dcw_word, ld_pword, pf_line, pf1_line, pf2_line, 1'b0};
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    assign dcw_en   = sb_push || (bus_fire && dbus_req_wstrb != 4'b0000 && req_who != B_SB);
    assign dcw_word = sb_push ? r_pword[head] : dbus_req_addr[31:2];
    // ... and of as a second write: the second store of the cycle.
    wire          dcw2_en   = sb_push2;
    wire [29:0]   dcw2_word = r_pword[xs_idx];
    // The load's (or the store's) line at the memory port: is it being
    // fetched, and is the word on its way? A load whose word is on its
    // way does not ask for it a second time: it is set aside in the
    // issue queue (q_pk) until something of a refill arrives.
    wire [3:0]    rf_dm    = {rf_line[3] == d_pword[29:3], rf_line[2] == d_pword[29:3],
                              rf_line[1] == d_pword[29:3], rf_line[0] == d_pword[29:3]};
    wire          rf_dhas  = (rf_dm & rf_busy) != 4'd0;
    wire          rf_coming = (rf_dm[0] && rf_keep[0][d_pword[2:0]]) || (rf_dm[1] && rf_keep[1][d_pword[2:0]]) ||
                              (rf_dm[2] && rf_keep[2][d_pword[2:0]]) || (rf_dm[3] && rf_keep[3][d_pword[2:0]]);
    // The words of that line the cache has not, less one written now.
    wire [7:0]    rf_want  = ~dc_lwv &
                             ~((dcw_en && dcw_word[29:3] == d_pword[29:3]) ? (8'd1 << dcw_word[2:0]) : 8'd0) &
                             ~((dcw2_en && dcw2_word[29:3] == d_pword[29:3]) ? (8'd1 << dcw2_word[2:0]) : 8'd0);
    // A refill begins (if a buffer is free and the line is not being
    // fetched already):
    //  - behind a load's own read, for the rest of its line;
    //  - for a load that misses while another load's read is on the bus:
    //    the whole line, its own word first, and the load is set aside;
    //  - for a store whose address is taken and whose line the cache has
    //    nothing of: its own word (the whole line with DC_STFILL == 1),
    //    so that the store finds the line there when it retires and can
    //    go into the store buffer.
    wire          rf_ok    = (DC_REFILL != 0) && (DCACHE != 0) && rf_free && !rf_dhas;
    wire          rf_start_ld, rf_start_all, rf_start_st;
    wire          rf_start = rf_start_ld || rf_start_all || rf_start_st;
    // The prefetcher (docs/OOO.md, "The prefetcher"). A table by the
    // address of the instruction: where its last access was, the step
    // from the one before, and how often that step has repeated. An
    // access that makes the same step again, for the second time at
    // least, has the line 2^DC_PF_SHIFT steps ahead fetched, if that
    // line is in the same page (the address ahead is not translated:
    // its place in the page is put behind this access's physical page),
    // the cache has nothing of it, it is not on its way, and two fill
    // buffers are free (one is left for a load that misses). Its reads
    // are ordinary reads of a refill and come last on the bus.
    localparam PFN = 16;
    reg  [PFN-1:0] pf_v;
    reg  [9:0]    pf_tag    [0:PFN-1];
    reg  [31:0]   pf_last   [0:PFN-1];
    reg  [12:0]   pf_stride [0:PFN-1];
    reg  [1:0]    pf_conf   [0:PFN-1];
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]   pf_pc    = r_pc[m_rob];
    /* verilator lint_on UNUSEDSIGNAL */
    wire [3:0]    pf_i     = pf_pc[4:1];
    wire          pf_hit   = pf_v[pf_i] && pf_tag[pf_i] == pf_pc[14:5];
    wire [31:0]   pf_delta = m_addr - pf_last[pf_i];
    wire          pf_small = pf_delta[31:12] == {20{pf_delta[12]}};
    wire          pf_same  = pf_small && pf_delta[12:0] == pf_stride[pf_i];
    // (An access that waits at the port is seen every cycle: only the
    // first time is its address new. And an access that has been shown
    // once is not shown again, q_ps: younger ones may have been shown
    // since, by the second load's port or while this one was set aside,
    // and it would look like a step backwards.)
    wire          pf_train = (DC_PF != 0) && m_turn && m_easy && (!pf_hit || pf_delta != 32'd0) &&
                             !(LD2 != 0 && q_ps[sel_mem[QB-1:0]]);
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]   pf_ahead = m_addr + ({{19{pf_stride[pf_i][12]}}, pf_stride[pf_i]} << DC_PF_SHIFT);
    /* verilator lint_on UNUSEDSIGNAL */
    // One prefetch a cycle. Who would start one: the memory port's
    // access (pf_ok1), the second load of the cycle (pf_ok2; pf2_*,
    // below), and one that was wanted in an earlier cycle and could not
    // start then (pfq_*: no two buffers free, a refill starting, or the
    // other of the two went first). The kept one goes first, then the
    // memory port's. One that cannot start now is kept if nothing is
    // being kept (the memory port's rather than the second load's, if
    // both are left over): a load and a store that come by together
    // every turn of a loop would otherwise take turns at losing, and
    // with the buffers busy both streams would fall behind. Nothing is
    // kept without the second load (LD2 == 0): the prefetcher is then
    // what it was.
    reg           pfq_v, pfq_all;
    reg  [26:0]   pfq_line;
    reg  [2:0]    pfq_base;
    assign        pf1_line = {d_pword[29:10], pf_ahead[11:5]};
    wire          pf_ok1   = pf_train && pf_hit && pf_same && pf_conf[pf_i] != 2'd0 &&
                             pf_ahead[31:12] == m_addr[31:12] && pf1_line != d_pword[29:3] &&
                             !pf_here && !`RF_HAS(pf1_line);
    wire          pf_ok2;
    wire [2:0]    pf2_base;
    wire          pf_ok3   = pfq_v && !pfq_here && !`RF_HAS(pfq_line);
    wire          pf_use2  = !pf_ok3 && !pf_ok1 && pf_ok2;
    assign        pf_line  = pf_ok3 ? pfq_line : pf_use2 ? pf2_line : pf1_line;
    wire [2:0]    pf_base  = pf_ok3 ? pfq_base : pf_use2 ? pf2_base : pf_ahead[4:2];
    // (Ahead of a load the whole line; ahead of a store one word.)
    wire          pf_all   = pf_ok3 ? pfq_all : (pf_use2 || m_is_ld);
    wire [3:0]    rf_idle2 = rf_idle & (rf_idle - 4'd1);        // two free buffers at least
    wire [7:0]    pf_mask  = (pf_all ? 8'hff : (8'd1 << pf_base)) &
                             ~((dcw_en && dcw_word[29:3] == pf_line) ? (8'd1 << dcw_word[2:0]) : 8'd0) &
                             ~((dcw2_en && dcw2_word[29:3] == pf_line) ? (8'd1 << dcw2_word[2:0]) : 8'd0);
    wire          rf_start_pf = (pf_ok1 || pf_ok2 || pf_ok3) &&
                                (DC_REFILL != 0) && (DCACHE != 0) && rf_idle2 != 4'd0 && !rf_start;
    // What is left over of this cycle's two, and whether it can be kept.
    wire          pf_left1 = pf_ok1 && !(rf_start_pf && !pf_ok3);
    wire          pf_left2 = pf_ok2 && !(rf_start_pf && pf_use2);
    wire          pfq_free = !(pf_ok3 && !rf_start_pf);
    // Something of a refill arrives or is given up: the loads set aside
    // look again.
    wire          rf_wake  = rf_rsp || dcw_en || dcw2_en || (hd_rsp && da_rsp_err);

    // One speculative read on the bus at a time.
    localparam [1:0] LD_IDLE = 2'd0, LD_REQ = 2'd1, LD_WAIT = 2'd2;
    reg  [1:0]    ld_state;
    reg           ld_kill;
    reg  [RB-1:0] ld_rob;
    reg  [1:0]    ld_off;
    reg  [2:0]    ld_f3;
    reg  [31:0]   ld_addr;
    reg           ld_stale;

    wire m_load   = m_turn && m_is_ld;
    wire m_slow   = m_load && !m_easy;                              // to be done at retirement
    wire m_cached = m_load && m_easy && !o_unknown && !o_hit && dc_hit;    // from the cache
    wire m_fwd    = (m_load && m_easy && !o_unknown && o_covers) || m_cached;     // from the store, or the cache
    wire m_bus    = m_load && m_easy && !o_unknown && !o_hit && !dc_hit && ld_state == LD_IDLE && !rf_coming;
    assign sp_req      = m_bus;
    assign sp_req_addr = {d_pword, 2'b00};
    wire m_sent   = m_bus && sp_offer;                              // on the bus, or offered to it
    wire m_miss   = m_load && m_easy && !o_unknown && !o_hit && !dc_hit;
    assign rf_start_ld  = rf_ok && m_sent;
    assign rf_start_all = rf_ok && m_miss && !rf_coming && ld_state != LD_IDLE;
    assign rf_start_st  = rf_ok && (DC_STFILL != 0) && (SB != 0) && m_store && m_easy && dc_lwv == 8'd0;
    // Set aside: its word is on its way, or has just been asked for.
    // For a store, its own word only (DC_STFILL == 2), unless that word
    // is being written in this very cycle and is not wanted: then what
    // is wanted of the line, as with 1.
    wire rf_st_one = (DC_STFILL == 2) && rf_start_st && rf_want[d_pword[2:0]];
    wire m_park   = m_miss && (rf_coming || rf_start_all) && !rf_wake;
    wire m_store  = m_turn && !m_is_ld;                             // its address is taken
    wire m_store_d = m_store && q_r2[sel_mem[QB-1:0]];              // ... and its data with it
    assign go_mem = m_slow || m_fwd || m_sent || m_store_d;
    // The data of a store that gave its address before.
    wire [RB-1:0] sd_rob  = q_rob[sel_sd[QB-1:0]];
    wire [31:0]   sd_data = prf[q_p2[sel_sd[QB-1:0]]] << {r_maddr[sd_rob][1:0], 3'b000};

    function [31:0] lanes_down;
        input [1:0]  off;
        input [31:0] w;
        begin
            case (off)
                2'd0:    lanes_down = w;
                2'd1:    lanes_down = {8'd0,  w[31:8]};
                2'd2:    lanes_down = {16'd0, w[31:16]};
                default: lanes_down = {24'd0, w[31:24]};
            endcase
        end
    endfunction
    wire [31:0] fwd_raw = lanes_down(m_addr[1:0], m_cached ? dc_word : o_data);
    wire [31:0] ld_raw  = lanes_down(ld_off, da_rsp_rdata);
    wire        ld_back = sp_rsp && !ld_kill && !flush;
    // (Not if a store to that word went into the store buffer after the
    // read was sent: the answer is older than what the cache has.)
    assign      dc_fill = sp_rsp && !da_rsp_err && !ld_stale;
    // One result a cycle from this side: an answer from the bus comes
    // first, and a load that could be served from a store waits a cycle.
    wire        m_fwd_go = m_fwd && !ld_back;
    assign w_ld   = (ld_back && !da_rsp_err && r_rdw[ld_rob]) || (m_fwd_go && r_rdw[m_rob]);
    assign w_ld_p = ld_back ? r_preg[ld_rob] : r_preg[m_rob];
    assign w_ld_v = ld_back ? extend(ld_f3, ld_raw) : extend(m_f3, fwd_raw);

    // =================================================================
    // Execute: a second load a cycle (LD2 != 0; docs/OOO.md, "A second
    // load a cycle")
    // =================================================================
    // The oldest ready load the memory port has not taken, answered in
    // this cycle or not at all: from the data cache, or from an older
    // store in the reorder buffer that covers it. It never goes to the
    // bus, starts no refill and is never set aside; a load it cannot
    // answer stays in the queue and comes to the memory port in its turn.
    //
    // Its address is translated by the one TLB port there is: it goes
    // only if that port is showing its page in this cycle (whoever is
    // asking, the memory port's access or the retiring instruction's,
    // asks about the same page; with paging off every address is its
    // own). The permission is worked out for a read, whatever the port's
    // owner is doing. PMP has a second checker, written to alongside the
    // first.
    wire [RB-1:0] m2_rob    = q_rob[sel_m2[QB-1:0]];
    wire [31:0]   m2_addr   = prf[q_p1[sel_m2[QB-1:0]]] + r_imm[m2_rob];
    wire [2:0]    m2_f3     = r_f3[m2_rob];
    wire [3:0]    m2_mask   = (m2_f3[1:0] == 2'b00) ? 4'b0001 : (m2_f3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [7:0]    m2_lanes8 = {4'b0000, m2_mask} << m2_addr[1:0];
    wire          m2_one    = m2_lanes8[7:4] == 4'b0000;
    wire          m2_perm_ok = (d_pte[1] || (st_mxr && d_pte[3])) &&
                               (d_pte[4] ? (dpriv == PRV_U || st_sum) : dpriv == PRV_S) && d_pte[6];
    wire          m2_xok    = !d_xlate || (m2_addr[31:12] == d_vpn && d_hit && m2_perm_ok && d_ppn[21:20] == 2'b00);
    wire [29:0]   m2_pword  = d_xlate ? {d_ppn[19:0], m2_addr[11:2]} : m2_addr[31:2];
    wire          m2_inspec = ({m2_pword, 2'b00} & SPEC_MASK) == SPEC_BASE;
    wire          pmp2_deny;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]   sw2_pc    = r_pc[m2_rob];
    /* verilator lint_on UNUSEDSIGNAL */
    wire          m2_easy   = m2_one && m2_xok && !pmp2_deny && m2_inspec;

    // Older stores still in the buffer, against this load: as for the
    // memory port's load (o_*, above), but for the store whose address
    // the memory port takes in this very cycle. That store's search for
    // younger loads that went ahead of it cannot see this load yet, so
    // this load looks at it: it waits if the store is not one plain word
    // or writes bytes of the load's, and is not held by it otherwise.
    reg           o2_unknown_t, o2_guess_t, o2_hit_t;
    reg [3:0]     o2_lanes_t;
    reg [31:0]    o2_data_t;
    reg           o2_wait, o2_guess, o2_hit;    // (the block's results, assigned once)
    reg [3:0]     o2_lanes;
    reg [31:0]    o2_data;
    reg [RB-1:0]  o2_idx;
    wire [RB-1:0] m2_dist = m2_rob - head;
    integer       j2;
    always @* begin
        o2_unknown_t = 1'b0; o2_hit_t = 1'b0; o2_lanes_t = 4'd0; o2_data_t = 32'd0; o2_idx = {RB{1'b0}};
        o2_guess_t = 1'b0;
        if (sel_m2_v)
        for (j2 = 0; j2 < NR; j2 = j2 + 1) begin
            if (j2[RB-1:0] < m2_dist) begin
                o2_idx = head + j2[RB-1:0];
                if (m_store && o2_idx == m_rob) begin
                    if (!(m_one && d_good && !pmp_d_deny) ||
                        (d_pword == m2_pword && (m_lanes8[3:0] & m2_lanes8[3:0]) != 4'd0))
                        o2_unknown_t = 1'b1;
                end else if (r_store[o2_idx] && !r_sc[o2_idx] && !r_aknown[o2_idx])
                    o2_guess_t = 1'b1;
                else if (r_amo[o2_idx] || r_sc[o2_idx] || (r_store[o2_idx] && !r_aok[o2_idx]))
                    o2_unknown_t = 1'b1;
                else if (r_store[o2_idx] && r_pword[o2_idx] == m2_pword && (r_lanes[o2_idx] & m2_lanes8[3:0]) != 4'd0) begin
                    o2_hit_t   = 1'b1;
                    o2_lanes_t = r_sknown[o2_idx] ? r_lanes[o2_idx] : 4'd0;
                    o2_data_t  = r_mdata[o2_idx];
                end
            end
        end
        o2_wait  = o2_unknown_t;
        o2_guess = o2_guess_t;
        o2_hit   = o2_hit_t;
        o2_lanes = o2_lanes_t;
        o2_data  = o2_data_t;
    end
    wire          o2_unknown = o2_wait || (o2_guess && (MDP == 0 || sw[sw2_pc[MDP_BITS:1]]));
    wire          o2_covers = o2_hit && (o2_lanes & m2_lanes8[3:0]) == m2_lanes8[3:0];
    wire          dc2_hit;
    wire [31:0]   dc2_word;
    wire          m2_cached = sel_m2_v && m2_easy && !o2_unknown && !o2_hit && dc2_hit;
    wire          go_m2     = (sel_m2_v && m2_easy && !o2_unknown && o2_covers) || m2_cached;
    wire [31:0]   m2_raw    = lanes_down(m2_addr[1:0], m2_cached ? dc2_word : o2_data);
    // The prefetcher is shown this load as it is shown the memory port's
    // (or it would never see two steps alike of a load that comes here
    // every other time), and this load may start a prefetch when the
    // memory port's access starts none. If the memory port shows the
    // table the same entry in this cycle (two turns of a loop), that
    // access, the older, is judged, and this one is only where the
    // instruction was last.
    wire [3:0]    pf2_i     = sw2_pc[4:1];
    wire          pf2_hit   = pf_v[pf2_i] && pf_tag[pf2_i] == sw2_pc[14:5];
    wire [31:0]   pf2_delta = m2_addr - pf_last[pf2_i];
    wire          pf2_small = pf2_delta[31:12] == {20{pf2_delta[12]}};
    wire          pf2_same  = pf2_small && pf2_delta[12:0] == pf_stride[pf2_i];
    wire          pf2_both  = pf_train && pf_i == pf2_i;
    wire          pf2_train = (DC_PF != 0) && go_m2;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]   pf2_ahead = m2_addr + ({{19{pf_stride[pf2_i][12]}}, pf_stride[pf2_i]} << DC_PF_SHIFT);
    /* verilator lint_on UNUSEDSIGNAL */
    assign        pf2_line  = {m2_pword[29:10], pf2_ahead[11:5]};
    assign        pf2_base  = pf2_ahead[4:2];
    assign        pf_ok2    = pf2_train && !pf2_both && pf2_hit && pf2_same && pf_conf[pf2_i] != 2'd0 &&
                              pf2_ahead[31:12] == m2_addr[31:12] && pf2_line != m2_pword[29:3] &&
                              !pf2_here && !`RF_HAS(pf2_line);
    assign w_l2   = go_m2 && r_rdw[m2_rob];
    assign w_l2_p = r_preg[m2_rob];
    assign w_l2_v = extend(m2_f3, m2_raw);

    generate
        if (LD2 != 0) begin : ld2_pmp
            /* verilator lint_off PINCONNECTEMPTY */
            rv32_pmp #(.ENTRIES(PMP_ENTRIES)) pmp2 (
                .clk       (clk),
                .rst       (rst),
                .csr_addr  (h_insn[31:20]),
                .csr_rdata (),
                .csr_wen   (csr_wen),
                .csr_wdata (csr_wdata),
                .f_word    (30'd0),
                .f_mmode   (1'b1),
                .f_deny    (),
                .d_word    (m2_pword),
                .d_write   (1'b0),
                .d_mmode   (dpriv == PRV_M),
                .d_deny    (pmp2_deny),
                .w_word    (30'd0),
                .w_deny    ()
            );
            /* verilator lint_on PINCONNECTEMPTY */
        end else begin : no_ld2_pmp
            assign pmp2_deny = 1'b1;
        end
    endgenerate

    // =================================================================
    // CSRs, PMP, MMU
    // =================================================================
    generate
        if (S) begin : paging
            rv32_mmu #(.ENTRIES(TLB_ENTRIES)) mmu (
                .clk        (clk),
                .rst        (rst),
                .flush      (mmu_flush),
                .kill       (flush),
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
                .req_ready  (ptw_fire),
                .rsp_valid  (ptw_rsp),
                .rsp_err    (da_rsp_err),
                .rsp_rdata  (da_rsp_rdata),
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
        .csr_addr  (h_insn[31:20]),
        .csr_rdata (pmp_rdata),
        .csr_wen   (csr_wen),
        .csr_wdata (csr_wdata),
        .f_word    (f_pmp_word),
        .f_mmode   (priv == PRV_M),
        .f_deny    (pmp_f_deny),
        .d_word    (d_pword),
        .d_write   (x_write),
        .d_mmode   (dpriv == PRV_M),
        .d_deny    (pmp_d_deny),
        .w_word    (mmu_pmp_word),
        .w_deny    (pmp_w_deny)
    );

    rv32_csr #(.HAS_PMP(PMP_ENTRIES != 0), .RVC(RVC), .SUPERVISOR(SUPERVISOR), .HARTID(HARTID)) csr (
        .clk          (clk),
        .rst          (rst),
        .chk_addr     (id_dec[31:20]),
        .chk_exists   (id_csr_exists),
        .addr         (h_insn[31:20]),
        .rdata        (csr_rdata_m),
        .wen          (csr_wen),
        .wdata        (csr_wdata),
        .instr_commit (n_ok),
        .trap_take    (c_trap),
        .trap_epc     (h_pc),
        .trap_interrupt (c_irq),
        .trap_code    ({1'b0, c_cause}),
        .trap_tval    (c_tval),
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

    // Training the predictor: with each branch and each indirect jump
    // that is not a return, as it retires.
    // (At most one of them in a cycle: tr_idx, below.)
    reg           tr_used;
    reg  [RB-1:0] tr_idx;
    wire tr_cond = tr_used && r_branch[tr_idx];
    assign bp_u_valid  = c_ok && tr_cond;
    assign bp_u_taken  = r_tk[tr_idx];
    assign bp_u_ind    = c_ok && tr_used && !r_branch[tr_idx];
    assign bp_u_pc     = r_pc[tr_idx];
    assign bp_u_target = r_npc[tr_idx];
    wire [GH-1:0] cghr_next = tr_cond ? {cghr[GH-2:0], r_tk[tr_idx]} : cghr;

    // =================================================================
    // Retiring several (docs/OOO.md): behind the head, up to RW - 1 more
    // entries retire in the same cycle if each is of the simplest kind:
    // executed, nothing left to do, nothing to report. Everything else
    // (stores, loads still to be made, CSR instructions, traps, anything
    // that drops what is behind it) retires as the head, as before.
    // =================================================================
    function plain_at;
        input [RB-1:0] x;
        plain_at = !r_trap[x] && r_done[x] && !r_exc[x] && !r_misp[x] &&
                   !(r_csr[x] || r_mret[x] || r_sret[x] || r_sfence[x] || r_fencei[x] || r_wfi[x] || r_fence[x]) &&
                   !(r_store[x] || r_sc[x] || r_lr[x] || r_amo[x]) && !(r_load[x] && r_slow[x]);
    endfunction
    // The predictor is trained by one instruction a cycle.
    function trains;
        input [RB-1:0] x;
        trains = r_branch[x] || (r_jalr[x] && !r_ret[x]);
    endfunction
    reg           x_st_t;
    reg  [RW-1:0] x_go;                 // bit s: the entry s behind the head retires too (bit 0 is not used)
    reg           x_open, x_fit;
    reg  [RB-1:0] x_idx;
    reg  [RB:0]   x_cnt;
    integer       s;
    reg [RW-1:0] x_go_t;
    reg [3:0] x_n_t;
    reg tr_used_t;
    reg [RB-1:0] tr_idx_t;
    always @* begin
        x_go_t    = {RW{1'b0}};
        x_n_t     = 4'd0;
        x_cnt   = {{RB{1'b0}}, 1'b1};       // with the head
        // Not behind a head that drops everything, and not while an
        // interrupt waits: that is taken on the head, alone.
        x_open  = c_ok && !flush && !irq_pending;
        tr_used_t = h_plain && trains(head);
        tr_idx_t  = head;
        x_idx   = head;
        x_st_t = 1'b0;
        for (s = 1; s < RW; s = s + 1) begin
            x_idx = head + s[RB-1:0];
            x_fit = 1'b0;
            if (x_open && x_cnt < count)
                x_fit = plain_at(x_idx) && !(trains(x_idx) && tr_used_t);
            // One store among them, the first there is (xs_idx), if it
            // can go into the store buffer as a store at the head could
            // (known, its line in the cache) and the buffer has room
            // for it behind the head's.
            if (x_open && x_cnt < count && xs_v && x_idx == xs_idx && xs_ok) begin
                x_fit  = 1'b1;
                x_st_t = 1'b1;
            end
            if (x_fit) begin
                x_go_t[s] = 1'b1;
                x_n_t     = x_n_t + 4'd1;
                x_cnt   = x_cnt + 1'b1;
                if (trains(x_idx)) begin
                    tr_used_t = 1'b1;
                    tr_idx_t  = x_idx;
                end
            end else begin
                x_open = 1'b0;
            end
        end
        x_go = x_go_t;
        x_st = x_st_t;
        x_n = x_n_t;
        tr_used = tr_used_t;
        tr_idx = tr_idx_t;
    end
    wire [3:0]    n_ok   = {3'd0, c_ok} + x_n;          // retire without trapping
    wire [3:0]    n_ret  = {3'd0, commit} + x_n;        // leave the buffer
    /* verilator lint_off UNUSEDSIGNAL */
    wire [RB+3:0] n_ret_w = {{RB{1'b0}}, n_ret};
    /* verilator lint_on UNUSEDSIGNAL */
    wire [RB-1:0] x_last = head + x_n_w[RB-1:0];        // the last of them
    // The retire port's other slots (slot s is the entry s behind the
    // head), read by testbenches as dut.wbx_*.
    // (Nothing in the core reads them, which the lint is told here and
    // not by the sink at the end of the file: 1,200 bits that change in
    // every cycle, gathered into one vector for nothing, were a twelfth
    // of what Icarus Verilog did on this core.)
    /* verilator lint_off UNUSEDSIGNAL */
    reg [RW-1:0]    wbx_valid, wbx_wen, wbx_ld;
    reg [RW-1:0]    wbx_st;             // a store, gone into the store buffer (its data: wbx_rs2v, by wbx_mask)
    reg [29:0]      wbx_st_pword;       // ... and its physical word (one such store a cycle)
    reg [32*RW-1:0] wbx_pc, wbx_insn, wbx_npc, wbx_result, wbx_rs1v, wbx_rs2v, wbx_addr, wbx_rdata;
    reg [5*RW-1:0]  wbx_rd, wbx_rs1, wbx_rs2;
    reg [4*RW-1:0]  wbx_mask;
    /* verilator lint_on UNUSEDSIGNAL */
    reg [PB:0]      fl_n;               // registers freed so far in this cycle

    // =================================================================
    // The retire port, one cycle after retirement (as the pipeline's WB)
    // =================================================================
    reg        wb_valid, wb_trap, wb_irq, wb_csr_wen, wb_ld, wb_st, wb_wen;
    reg [31:0] wb_pc, wb_insn, wb_npc, wb_result, wb_addr, wb_wdata, wb_rdata, wb_tval, wb_csr_wdata;
    reg [31:0] wb_rs1v, wb_rs2v;
    reg [4:0]  wb_rd, wb_rs1, wb_rs2;
    reg [3:0]  wb_mask, wb_cause;
    reg [29:0] wb_pword1, wb_pword2;
    // For testbenches: the load retiring now did not make a bus request of
    // its own at retirement (it was done speculatively).
    reg        wb_spec;
    // ... and: the store retiring now is in the store buffer; its write
    // comes later.
    reg        wb_sb;

    assign rvfi_valid     = wb_valid;
    assign rvfi_trap      = wb_trap;
    assign rvfi_cause     = wb_trap ? {wb_irq, 27'd0, wb_cause} : 32'd0;
    assign rvfi_csr_wen   = wb_csr_wen;
    assign rvfi_csr_addr  = wb_csr_wen ? wb_insn[31:20] : 12'd0;
    assign rvfi_csr_wdata = wb_csr_wen ? wb_csr_wdata : 32'd0;
    assign rvfi_tval      = wb_trap ? wb_tval : 32'd0;
    assign rvfi_insn      = wb_insn;
    assign rvfi_pc_rdata  = wb_pc;
    assign rvfi_pc_wdata  = wb_npc;
    assign rvfi_rs1_addr  = wb_trap ? 5'd0  : wb_rs1;
    assign rvfi_rs2_addr  = wb_trap ? 5'd0  : wb_rs2;
    assign rvfi_rs1_rdata = wb_trap ? 32'd0 : wb_rs1v;
    assign rvfi_rs2_rdata = wb_trap ? 32'd0 : wb_rs2v;
    assign rvfi_rd_addr   = wb_wen ? wb_rd : 5'd0;
    assign rvfi_rd_wdata  = wb_wen ? wb_result : 32'd0;
    assign rvfi_mem_addr  = (wb_ld || wb_st) ? wb_addr : 32'd0;
    assign rvfi_mem_rmask = wb_ld ? wb_mask : 4'd0;
    assign rvfi_mem_wmask = wb_st ? wb_mask : 4'd0;
    assign rvfi_mem_rdata = wb_ld ? wb_rdata : 32'd0;
    assign rvfi_mem_wdata = wb_st ? wb_wdata : 32'd0;
    assign rvfi_mem_pword1 = wb_pword1;
    assign rvfi_mem_pword2 = wb_pword2;

    // A load done speculatively reports what it kept; one done at
    // retirement, a store, an LR, SC or AMO what the pipeline would.
    wire        h_spec_ld = h_plain && r_load[head];
    wire [3:0]  h_spec_mask = (h_f3[1:0] == 2'b00) ? 4'b0001 : (h_f3[1:0] == 2'b01) ? 4'b0011 : 4'b1111;
    wire [31:0] h_spec_bmask = {{8{h_spec_mask[3]}}, {8{h_spec_mask[2]}}, {8{h_spec_mask[1]}}, {8{h_spec_mask[0]}}};

    // =================================================================
    // State
    // =================================================================
    // The issue queue's next contents: what stays, closed up, then the
    // new entry.
    reg [QB:0] n;
    reg       keep;
    // ... and of the loop that undoes renaming.
    reg [PB:0]   undone;
    reg [RB-1:0] u_idx, u_age;
    wire [RB-1:0] head_next = head + {{(RB-1){1'b0}}, 1'b1};

    always @(posedge clk) begin
        // ---------------- physical registers
        if (w_alu) prf[w_alu_p] <= w_alu_v;
        if (w_x[0]) prf[w_x_p[PB-1:0]]    <= w_x_v[31:0];
        if (w_x[1]) prf[w_x_p[2*PB-1:PB]] <= w_x_v[63:32];
        if (w_md)  prf[w_md_p]  <= w_md_v;
        if (w_mp)  prf[w_mp_p]  <= w_mp_v;
        if (w_ld)  prf[w_ld_p]  <= w_ld_v;
        if (w_l2)  prf[w_l2_p]  <= w_l2_v;
        if (w_hd)  prf[w_hd_p]  <= w_hd_v;

        if (rst) begin
            head <= {RB{1'b0}};
            sw     <= {(1 << MDP_BITS){1'b0}};
            sw_age <= {MDP_CLEAR{1'b0}};
            tail <= {RB{1'b0}};
            count <= {(RB+1){1'b0}};
            for (i = 0; i < 32; i = i + 1) begin
                rat[i]  <= i[PB-1:0];
                crat[i] <= i[PB-1:0];
            end
            // (Two halves in one loop, here and for prf below: Verilator
            // unrolls a loop of nonblocking array writes only up to 64
            // turns and refuses it otherwise, which 128 registers met.)
            for (i = 0; i < NP/2; i = i + 1) begin
                // the first NP - 32 slots are what is free
                fl[i]        <= i[PB-1:0] + {{(PB-6){1'b0}}, 6'd32};
                fl[i + NP/2] <= i[PB-1:0] + {{(PB-6){1'b0}}, 6'd32} + {1'b1, {(PB-1){1'b0}}};
            end
            fl_head  <= {(PB+1){1'b0}};
            fl_chead <= {(PB+1){1'b0}};
            fl_tail  <= NP[PB:0] - {{(PB-6){1'b0}}, 7'd32};
            prf_rdy  <= {NP{1'b1}};
            // All of them, not only register 0: a branch may execute on a
            // register nothing has written yet, before the trap that would
            // have written it is taken, and what it then does must not
            // depend on what the simulator puts in an unwritten register.
            for (i = 0; i < NP/2; i = i + 1) begin
                prf[i]        <= 32'd0;
                prf[i + NP/2] <= 32'd0;
            end
            q_v      <= {IQ_SIZE{1'b0}};
            iq_n     <= {(QB+1){1'b0}};
            halt     <= 1'b0;
            ghr      <= {GH{1'b0}};
            cghr     <= {GH{1'b0}};
            ras_sp   <= {RAS_BITS{1'b0}};
            cras_sp  <= {RAS_BITS{1'b0}};
            ras_v    <= {NRAS{1'b0}};
            md_busy  <= 1'b0;
            bus_wait <= 1'b0;
            p_wait   <= 1'b0;
            oq_h     <= 4'd0;
            oq_t     <= 4'd0;
            oq_n     <= 5'd0;
            for (i = 0; i < 4; i = i + 1) begin
                rf_todo[i] <= 8'd0;
                rf_keep[i] <= 8'd0;
                rf_out[i]  <= 4'd0;
            end
            rf_fresh <= 4'd0;
            pf_v     <= {PFN{1'b0}};
            pfq_v    <= 1'b0;
            sb_h     <= {SBB{1'b0}};
            sb_t     <= {SBB{1'b0}};
            sb_n     <= {(SBB+1){1'b0}};
            ld_stale <= 1'b0;
            held     <= 1'b0;
            hs       <= HS_IDLE;
            walk_pf  <= 1'b0;
            walk_af  <= 1'b0;
            resv_valid <= 1'b0;
            ld_state <= LD_IDLE;
            ld_kill  <= 1'b0;
            wb_valid <= 1'b0;
            wbx_valid <= {RW{1'b0}};
        end else begin
            // ---------------- the data bus
            held <= dq_valid && !dq_ready;
            if (dq_valid && !dq_ready && !held) begin
                held_who   <= req_who;
                held_addr  <= dbus_req_addr;
                held_wdata <= dbus_req_wdata;
                held_wstrb <= dbus_req_wstrb;
                held_fb    <= rf_sel;
            end
            if (bus_fire && req_who != B_SB && req_who != B_RF) begin
                bus_wait  <= 1'b1;
                bus_owner <= req_who;
            end else if (rsp_n) begin
                bus_wait  <= 1'b0;
            end
            if (dbus_req_valid && dbus_req_ready)
                p_wait <= 1'b1;
            else if (dbus_rsp_valid)
                p_wait <= 1'b0;
            if (bus_fire) begin
                oq_sb[oq_t]  <= req_who == B_SB || req_who == B_RF;
                oq_rf[oq_t]  <= req_who == B_RF;
                oq_off[oq_t] <= dbus_req_addr[4:2];
                oq_t         <= oq_t + 4'd1;
            end
            // ---------------- the refill of lines
            // (A write to a word of a line, or one that memory refuses,
            // comes last: from then on nothing is known here about what
            // is on its way.)
            if (bus_fire)
                oq_fb[oq_t] <= rf_sel_q;
            for (i = 0; i < 4; i = i + 1) begin
                // (Counted from when it is offered: a buffer whose last
                // read is offered and not yet accepted is not free.)
                rf_out[i] <= rf_out[i] + {3'd0, rf_offer && rf_sel == i[1:0]} - {3'd0, rf_rsp && rf_rsp_fb == i[1:0]};
                if (rf_start && rf_new == i[1:0]) begin
                    rf_line[i]  <= d_pword[29:3];
                    rf_base[i]  <= d_pword[2:0];
                    rf_todo[i]  <= rf_start_ld ? rf_want & ~(8'd1 << d_pword[2:0]) : rf_st_one ? (8'd1 << d_pword[2:0]) : rf_want;
                    rf_keep[i]  <= rf_start_ld ? rf_want & ~(8'd1 << d_pword[2:0]) : rf_st_one ? (8'd1 << d_pword[2:0]) : rf_want;
                    rf_fresh[i] <= 1'b1;
                    rf_st[i]    <= rf_start_st;
                end else if (rf_start_pf && rf_new == i[1:0]) begin
                    // (Nobody waits for any of it. Ahead of a store, one
                    // word is enough: it shows the line is memory, which
                    // is all a store needs to go into the store buffer.)
                    rf_line[i]  <= pf_line;
                    rf_base[i]  <= pf_base;
                    rf_todo[i]  <= pf_mask;
                    rf_keep[i]  <= pf_mask;
                    rf_fresh[i] <= 1'b0;
                    rf_st[i]    <= 1'b1;
                end else begin
                    // (Somebody waits for it now: a load set aside for
                    // one of its words, whose word is then asked for
                    // next, or a store at the head.)
                    if (m_park && rf_dm[i] && rf_st[i]) begin
                        rf_st[i]    <= 1'b0;
                        rf_base[i]  <= d_pword[2:0];
                        rf_fresh[i] <= 1'b1;
                    end
                    if (h_rf_wait && rf_busy[i] && rf_line[i] == r_pword[head][29:3])
                        rf_st[i]    <= 1'b0;
                    if (rf_offer && rf_sel == i[1:0]) begin
                        rf_todo[i][rf_next] <= 1'b0;
                        rf_fresh[i]         <= 1'b0;
                    end
                    if (rf_rsp && rf_rsp_fb == i[1:0])
                        rf_keep[i][rf_rsp_off] <= 1'b0;
                    if (dcw_en && dcw_word[29:3] == rf_line[i]) begin
                        rf_todo[i][dcw_word[2:0]] <= 1'b0;
                        rf_keep[i][dcw_word[2:0]] <= 1'b0;
                    end
                    if (dcw2_en && dcw2_word[29:3] == rf_line[i]) begin
                        rf_todo[i][dcw2_word[2:0]] <= 1'b0;
                        rf_keep[i][dcw2_word[2:0]] <= 1'b0;
                    end
                    if (hd_rsp && da_rsp_err) begin
                        rf_todo[i] <= 8'd0;
                        rf_keep[i] <= 8'd0;
                    end
                    // Another core's write to a word of the line whose
                    // read has been offered to the bus already: the
                    // answer may be older than that write, and is not
                    // kept. (A word still to be asked for is read after
                    // the write.)
                    if (mp_snoop_valid && mp_snoop_word[29:3] == rf_line[i] &&
                        (!rf_todo[i][mp_snoop_word[2:0]] ||
                         (rf_offer && rf_sel == i[1:0] && rf_next == mp_snoop_word[2:0])))
                        rf_keep[i][mp_snoop_word[2:0]] <= 1'b0;
                end
            end
            if (da_rsp_valid)
                oq_h <= oq_h + 4'd1;
            oq_n <= oq_n + {4'd0, bus_fire} - {4'd0, da_rsp_valid};
            // ---------------- the prefetcher's table
            if (pf_train) begin
                pf_last[pf_i] <= m_addr;
                if (!pf_hit) begin
                    pf_v[pf_i]      <= 1'b1;
                    pf_tag[pf_i]    <= pf_pc[14:5];
                    pf_stride[pf_i] <= 13'd0;
                    pf_conf[pf_i]   <= 2'd0;
                end else if (pf_same) begin
                    if (pf_conf[pf_i] != 2'd3)
                        pf_conf[pf_i] <= pf_conf[pf_i] + 2'd1;
                end else begin
                    pf_stride[pf_i] <= pf_small ? pf_delta[12:0] : 13'd0;
                    pf_conf[pf_i]   <= 2'd0;
                end
            end
            if (pfq_free) begin
                pfq_v    <= (LD2 != 0) && (pf_left1 || pf_left2);
                pfq_line <= !pf_left1 ? pf2_line : pf1_line;
                pfq_base <= !pf_left1 ? pf2_base : pf_ahead[4:2];
                pfq_all  <= !pf_left1 || m_is_ld;
            end
            // The second load of the cycle (pf2_*, above).
            if (pf2_train) begin
                if (pf2_both) begin
                    if (pf_pc[14:5] == sw2_pc[14:5])
                        pf_last[pf2_i] <= m2_addr;
                end else begin
                    pf_last[pf2_i] <= m2_addr;
                    if (!pf2_hit) begin
                        pf_v[pf2_i]      <= 1'b1;
                        pf_tag[pf2_i]    <= sw2_pc[14:5];
                        pf_stride[pf2_i] <= 13'd0;
                        pf_conf[pf2_i]   <= 2'd0;
                    end else if (pf2_same) begin
                        if (pf_conf[pf2_i] != 2'd3)
                            pf_conf[pf2_i] <= pf_conf[pf2_i] + 2'd1;
                    end else begin
                        pf_stride[pf2_i] <= pf2_small ? pf2_delta[12:0] : 13'd0;
                        pf_conf[pf2_i]   <= 2'd0;
                    end
                end
            end
            // ---------------- the store buffer
            if (sb_push) begin
                sb_word[sb_t] <= r_pword[head];
                sb_strb[sb_t] <= r_lanes[head];
                sb_data[sb_t] <= r_mdata[head];
            end
            // (The second store of the cycle: behind the head's.)
            if (sb_push2) begin
                sb_word[sb_t2] <= r_pword[xs_idx];
                sb_strb[sb_t2] <= r_lanes[xs_idx];
                sb_data[sb_t2] <= r_mdata[xs_idx];
            end
            sb_t <= sb_t + {{(SBB-1){1'b0}}, sb_push} + {{(SBB-1){1'b0}}, sb_push2};
            if (sb_pop)
                sb_h <= sb_h + {{(SBB-1){1'b0}}, 1'b1};
            sb_n <= sb_n + {{SBB{1'b0}}, sb_push} + {{SBB{1'b0}}, sb_push2} - {{SBB{1'b0}}, sb_pop};
            // A read that is under way is older than a store to its
            // word that goes into the buffer now.
            if ((sb_push && ((ld_state != LD_IDLE && ld_pword == r_pword[head]) ||
                             (m_sent && d_pword == r_pword[head]))) ||
                (sb_push2 && ((ld_state != LD_IDLE && ld_pword == r_pword[xs_idx]) ||
                              (m_sent && d_pword == r_pword[xs_idx]))))
                ld_stale <= 1'b1;

            // ---------------- results
            if (w_alu) prf_rdy[w_alu_p] <= 1'b1;
            // (An entry these two finish may be one that a mispredicted
            // branch drops in this very cycle. Then it is gone, its
            // register is free, and both are set up again when they are
            // next given out: nothing is renamed in such a cycle.)
            if (w_x[0]) prf_rdy[w_x_p[PB-1:0]]    <= 1'b1;
            if (w_x[1]) prf_rdy[w_x_p[2*PB-1:PB]] <= 1'b1;
            if (sel_x_v[0]) r_done[x_rob2[RB-1:0]]    <= 1'b1;
            if (sel_x_v[1]) r_done[x_rob2[2*RB-1:RB]] <= 1'b1;
            if (w_md)  prf_rdy[w_md_p]  <= 1'b1;
            if (w_mp)  prf_rdy[w_mp_p]  <= 1'b1;
            if (w_ld)  prf_rdy[w_ld_p]  <= 1'b1;
            if (w_l2)  prf_rdy[w_l2_p]  <= 1'b1;
            if (w_hd)  prf_rdy[w_hd_p]  <= 1'b1;

            if (go_alu) begin
                r_done[a_rob] <= 1'b1;
                r_npc[a_rob]  <= a_npc;
                // (Acted on at once, if early: then there is nothing left
                // to do when it retires.)
                r_misp[a_rob] <= a_wrong && !early;
                r_tk[a_rob]   <= a_taken;
                if (a_jump_mis) begin
                    r_exc[a_rob]    <= 1'b1;
                    r_ecause[a_rob] <= CAUSE_FETCH_MISALIGNED;
                    r_etval[a_rob]  <= a_target;
                end
            end

            if (go_md && !(early && younger(q_rob[sel_md[QB-1:0]], head, a_age))) begin
                md_busy <= 1'b1;
                md_rob  <= q_rob[sel_md[QB-1:0]];
                md_a    <= prf[q_p1[sel_md[QB-1:0]]];
                md_b    <= prf[q_p2[sel_md[QB-1:0]]];
                md_f3   <= r_f3[q_rob[sel_md[QB-1:0]]];
            end
            if (md_finish) begin
                md_busy <= 1'b0;
                r_done[md_rob] <= 1'b1;
            end
            if (md_cancel)
                md_busy <= 1'b0;
            if (mp_done)
                r_done[mp_rob] <= 1'b1;

            // ---------------- loads and stores out of the issue queue
            sw_age <= sw_age + 1'b1;
            if (sw_age == {MDP_CLEAR{1'b1}})
                sw <= {(1 << MDP_BITS){1'b0}};
            // A store's address is known now. A younger load that was
            // made past it and read its word (or any, if the store is
            // not one plain word: then nothing says which words it
            // writes) has the wrong value and has given it to others:
            // it is made again when it is the head (as a load that
            // could not be made early is), and everything behind it is
            // dropped then (c_replay). Words are compared, not bytes.
            // (Every store comes by here before it is written: its data
            // is only taken, r_cap, with or after its address.)
            if (m_store && MDP != 0) begin
                for (i = 0; i < NR; i = i + 1) begin
                    if ({1'b0, i[RB-1:0] - head} < count && younger(i[RB-1:0], head, m_dist) &&
                        r_load[i] && r_lspec[i] &&
                        (!(m_one && d_good && !pmp_d_deny) || r_pword[i] == d_pword)) begin
                        r_slow[i]   <= 1'b1;
                        r_replay[i] <= 1'b1;
                        sw[mdp_idx(r_pc[i])] <= 1'b1;
                        // (Its read, if it is still on the bus, is not wanted.)
                        if (ld_state != LD_IDLE && !sp_rsp && ld_rob == i[RB-1:0])
                            ld_kill <= 1'b1;
                    end
                end
            end
            if (m_store) begin
                r_aknown[m_rob] <= 1'b1;
                r_aok[m_rob]    <= m_one && d_good && !pmp_d_deny;
                r_maddr[m_rob]  <= m_addr;
                r_pword[m_rob]  <= d_pword;
                r_lanes[m_rob]  <= m_lanes8[3:0];
            end
            if (m_store_d) begin
                r_cap[m_rob]    <= 1'b1;
                r_sknown[m_rob] <= m_one && d_good && !pmp_d_deny;
                r_mdata[m_rob]  <= m_wdata8[31:0];
            end
            if (sel_sd_v) begin
                r_cap[sd_rob]    <= 1'b1;
                r_sknown[sd_rob] <= r_aok[sd_rob];
                r_mdata[sd_rob]  <= sd_data;
            end
            if (m_slow)
                r_slow[m_rob] <= 1'b1;
            if (m_fwd_go) begin
                r_done[m_rob]  <= 1'b1;
                r_maddr[m_rob] <= m_addr;
                r_pword[m_rob] <= d_pword;
                r_mdata[m_rob] <= fwd_raw;
                r_lspec[m_rob] <= o_guess;      // (from a store or the cache)
            end
            if (go_m2) begin
                r_done[m2_rob]  <= 1'b1;
                r_maddr[m2_rob] <= m2_addr;
                r_pword[m2_rob] <= m2_pword;
                r_mdata[m2_rob] <= m2_raw;
                r_lspec[m2_rob] <= o2_guess;
            end
            if (m_sent) begin
                ld_state <= sp_fire ? LD_WAIT : LD_REQ;
                ld_kill  <= 1'b0;
                ld_stale <= (sb_push && d_pword == r_pword[head]) || (sb_push2 && d_pword == r_pword[xs_idx]);
                ld_rob   <= m_rob;
                ld_off   <= m_addr[1:0];
                ld_f3    <= m_f3;
                ld_addr  <= m_addr;
                ld_pword <= d_pword;
                r_maddr[m_rob] <= m_addr;
                r_pword[m_rob] <= d_pword;
                r_lspec[m_rob] <= o_guess;      // (from the bus)
            end
            if (ld_state == LD_REQ && sp_fire)
                ld_state <= LD_WAIT;
            if (sp_rsp) begin
                ld_state <= LD_IDLE;
                if (ld_back) begin
                    r_done[ld_rob]  <= 1'b1;
                    r_mdata[ld_rob] <= ld_raw;
                    if (da_rsp_err) begin
                        r_exc[ld_rob]    <= 1'b1;
                        r_ecause[ld_rob] <= CAUSE_LOAD_ACCESS;
                        r_etval[ld_rob]  <= ld_addr;
                    end
                end
            end
            // ---------------- another core's write (docs/OOO.md, "Several
            // of this core")
            // A load that has its value and has not retired, or whose
            // read is on its way, was given what memory held before that
            // write. If it retired with it, a later load of this core's
            // could be seen to read the word as it was before an earlier
            // one read it. So it is made again when it is the head, by
            // the bus, and what is behind it is dropped (the mechanism of
            // a load that went past a store it should have waited for).
            // Words are compared. A load that retires in this very cycle
            // has read before the write.
            // (After the statements above: of two assignments to
            // ld_stale or ld_kill, this is the one that stays.)
            if (mp_snoop_valid) begin
                if (resv_pword == mp_snoop_word)
                    resv_valid <= 1'b0;
                if ((ld_state != LD_IDLE && ld_pword == mp_snoop_word) || (m_sent && d_pword == mp_snoop_word))
                    ld_stale <= 1'b1;
                for (i = 0; i < NR; i = i + 1) begin
                    if ({1'b0, i[RB-1:0] - head} < count && r_load[i] && !r_lr[i] &&
                        ((r_done[i] && r_pword[i] == mp_snoop_word) ||
                         (ld_state != LD_IDLE && ld_rob == i[RB-1:0] && ld_pword == mp_snoop_word) ||
                         (m_sent && m_rob == i[RB-1:0] && d_pword == mp_snoop_word) ||
                         (m_fwd_go && m_rob == i[RB-1:0] && d_pword == mp_snoop_word) ||
                         (go_m2 && m2_rob == i[RB-1:0] && m2_pword == mp_snoop_word))) begin
                        r_replay[i] <= 1'b1;
                        r_slow[i] <= 1'b1;      // (made at the head, by the bus)
                        if ((ld_state != LD_IDLE && !sp_rsp && ld_rob == i[RB-1:0]) || (m_sent && m_rob == i[RB-1:0]))
                            ld_kill <= 1'b1;
                    end
                end
            end

            // ---------------- the issue queue
            // (n and keep are this loop's own counters, used nowhere else:
            // blocking assignments are what a loop that closes a queue up
            // needs, and nothing outside can see them half-way.)
            /* verilator lint_off BLKSEQ */
            n = {(QB+1){1'b0}};
            for (i = 0; i < IQ_SIZE; i = i + 1) begin
                keep = 1'b0;
                if (q_v[i])
                keep = !(go_alu && sel_alu == i[QB:0]) && !(go_md && sel_md == i[QB:0]) && !(go_mp && sel_mp == i[QB:0]) &&
                       !(sel_x_v[0] && sel_x[QB:0] == i[QB:0]) && !(sel_x_v[1] && sel_x[2*QB+1:QB+1] == i[QB:0]) &&
                       !(go_mem && !(m_fwd && !m_fwd_go) && sel_mem == i[QB:0]) &&
                       !(go_m2 && sel_m2 == i[QB:0]) &&
                       !(sel_sd_v && sel_sd == i[QB:0]) &&
                       !(early && younger(q_rob[i], head, a_age));
                if (keep) begin
                    q_rob[n[QB-1:0]] <= q_rob[i];
                    q_p1[n[QB-1:0]]  <= q_p1[i];
                    q_p2[n[QB-1:0]]  <= q_p2[i];
                    q_k[n[QB-1:0]]   <= q_k[i];
                    q_r1[n[QB-1:0]]  <= q_r1[i] || `WOKEN(q_p1[i]);
                    q_r2[n[QB-1:0]]  <= q_r2[i] || `WOKEN(q_p2[i]);
                    q_v[n[QB-1:0]]   <= 1'b1;
                    q_ad[n[QB-1:0]]  <= q_ad[i] || (m_store && sel_mem == i[QB:0]);
                    q_pk[n[QB-1:0]]  <= (q_pk[i] || (m_park && sel_mem == i[QB:0])) && !rf_wake;
                    q_ps[n[QB-1:0]]  <= q_ps[i] || (pf_train && sel_mem == i[QB:0]);
                    n = n + {{QB{1'b0}}, 1'b1};
                end
            end
            for (i = 0; i < 4; i = i + 1) begin
                if (go[i] && !s_athead[i]) begin
                    q_rob[n[QB-1:0]] <= tail + i[RB-1:0];
                    q_p1[n[QB-1:0]]  <= n_ps1[PB*i +: PB];
                    q_p2[n[QB-1:0]]  <= n_ps2[PB*i +: PB];
                    q_k[n[QB-1:0]]   <= s_md[i] ? K_MD : s_load[i] ? K_LOAD : s_store[i] ? K_STORE : K_ALU;
                    q_r1[n[QB-1:0]]  <= !n_in1[i] && (prf_rdy[n_ps1[PB*i +: PB]] || `WOKEN(n_ps1[PB*i +: PB]));
                    q_r2[n[QB-1:0]]  <= !n_in2[i] && (prf_rdy[n_ps2[PB*i +: PB]] || `WOKEN(n_ps2[PB*i +: PB]));
                    q_v[n[QB-1:0]]   <= 1'b1;
                    q_ad[n[QB-1:0]]  <= 1'b0;
                    q_pk[n[QB-1:0]]  <= 1'b0;
                    q_ps[n[QB-1:0]]  <= 1'b0;
                    n = n + {{QB{1'b0}}, 1'b1};
                end
            end
            /* verilator lint_on BLKSEQ */
            for (i = 0; i < IQ_SIZE; i = i + 1)
                if (i[QB:0] >= n)
                    q_v[i] <= 1'b0;
            iq_n <= n;

            // ---------------- rename and dispatch
            // (What only an instruction at the head can be, only slot 0
            // can be.)
            /* verilator lint_off BLKSEQ */
            for (i = 0; i < 4; i = i + 1) begin
                if (go[i]) begin
                    dt = tail + i[RB-1:0];
                    r_pc[dt]     <= f_pc[32*i +: 32];
                    r_insn[dt]   <= s_insn[32*i +: 32];
                    r_imm[dt]    <= s_imm[32*i +: 32];
                    r_npc[dt]    <= f_pc[32*i +: 32] + (s_c[i] ? 32'd2 : 32'd4);
                    r_rd[dt]     <= s_rd[5*i +: 5];
                    r_rs1[dt]    <= s_s1[5*i +: 5];
                    r_rs2[dt]    <= s_s2[5*i +: 5];
                    r_ps1[dt]    <= n_ps1[PB*i +: PB];
                    r_ps2[dt]    <= n_ps2[PB*i +: PB];
                    r_preg[dt]   <= n_np[PB*i +: PB];
                    r_opreg[dt]  <= n_op[PB*i +: PB];
                    r_f3[dt]     <= s_f3[3*i +: 3];
                    r_cause[dt]  <= (i == 0) ? id_cause : 4'd0;
                    r_rdw[dt]    <= s_dest[i];
                    r_done[dt]   <= 1'b0;
                    // (The group's one branch or jump, slot kc.)
                    r_pnpc[dt]   <= (c_v && kc == i[1:0] && id_pred) ? {id_target[31:1], 1'b0}
                                                                     : f_pc[32*i +: 32] + (s_c[i] ? 32'd2 : 32'd4);
                    r_ghr[dt]    <= ghr;
                    // (kc or, with the branch target buffer, behind it.)
                    r_rsp[dt]    <= (c_v && kc <= i[1:0]) ? ras_sp_after : ras_sp;
                    r_ret[dt]    <= c_v && kc == i[1:0] && id_pop;
                    r_misp[dt]   <= 1'b0;
                    r_trap[dt]   <= (i == 0) && id_trap;
                    r_err2[dt]   <= (i == 0) && id_fetch_err2;
                    r_exc[dt]    <= 1'b0;
                    r_load[dt]   <= s_load[i];
                    r_store[dt]  <= s_store[i];
                    r_lr[dt]     <= (i == 0) && id_is_lr;
                    r_sc[dt]     <= (i == 0) && id_is_sc;
                    r_amo[dt]    <= (i == 0) && id_is_amo;
                    r_csr[dt]    <= (i == 0) && id_is_csr;
                    r_csrw[dt]   <= (i == 0) && id_csr_writes;
                    r_csri[dt]   <= (i == 0) && id_csr_imm;
                    r_mret[dt]   <= (i == 0) && id_is_mret;
                    r_sret[dt]   <= (i == 0) && id_is_sret;
                    r_sfence[dt] <= (i == 0) && id_is_sfence;
                    r_fencei[dt] <= (i == 0) && id_is_fencei;
                    r_fence[dt]  <= (i == 0) && id_is_fence;
                    r_wfi[dt]    <= (i == 0) && id_is_wfi;
                    r_lui[dt]    <= s_lui[i];
                    r_auipc[dt]  <= s_auipc[i];
                    r_jal[dt]    <= (i == 0) ? id_is_jal    : s_jal[i];
                    r_jalr[dt]   <= (i == 0) ? id_is_jalr   : s_jalr[i];
                    r_branch[dt] <= (i == 0) ? id_is_branch : s_branch[i];
                    r_aimm[dt]   <= s_aimm[i];
                    r_aalt[dt]   <= s_aalt[i];
                    r_slow[dt]   <= 1'b0;
                    r_cap[dt]    <= 1'b0;
                    r_sknown[dt] <= 1'b0;
                    r_aknown[dt] <= 1'b0;
                    r_lspec[dt]  <= 1'b0;
                    r_replay[dt] <= 1'b0;
                    r_aok[dt]    <= 1'b0;
                    // (In order: of two that write the same register, the
                    // later one's mapping stays.)
                    if (s_dest[i]) begin
                        rat[s_rd[5*i +: 5]]        <= n_np[PB*i +: PB];
                        prf_rdy[n_np[PB*i +: PB]]  <= 1'b0;
                    end
                end
            end
            /* verilator lint_on BLKSEQ */
            tail    <= tail + {{(RB-3){1'b0}}, nd};
            fl_head <= fl_head + {{(PB-2){1'b0}}, g_dst};
            if (c_v && c_branch)
                ghr <= {ghr[GH-2:0], id_dir};
            // A return and a call in one (rd and rs1 both link registers,
            // and different): the top is replaced.
            if (id_push) begin
                ras[id_pop ? ras_top : ras_sp]   <= c_pc_next;
                ras_v[id_pop ? ras_top : ras_sp] <= 1'b1;
            end
            ras_sp <= ras_sp_after;
            if (go[0] && id_stops)
                halt <= 1'b1;

            // ---------------- the head's memory operation
            if (h_wfault) begin
                walk_pf <= mmu_fault_page;
                walk_af <= !mmu_fault_page;
            end
            if (hd_fire) begin
                req_pword <= dbus_req_addr[31:2];
                hs <= (hs == HS_IDLE) ? HS_W1 : HS_W2;
            end
            if (h_first_rsp) begin
                first_rdata <= da_rsp_rdata;
                first_pword <= req_pword;
                hs <= HS_GAP;
            end

            // ---------------- retirement
            wb_valid <= commit;
            if (commit) begin
                // (A store sent ahead is on the bus already.)
                hs      <= (hd_fire && p_req) ? HS_W1 : HS_IDLE;
                walk_pf <= 1'b0;
                walk_af <= 1'b0;
                head    <= head + n_ret_w[RB-1:0];
                wb_pc   <= h_pc;
                wb_insn <= h_insn;
                wb_npc  <= c_npc;
                wb_trap <= c_trap;
                wb_irq  <= c_irq;
                wb_cause <= c_cause;
                wb_tval <= c_tval;
                wb_rs1  <= r_rs1[head];
                wb_rs2  <= r_rs2[head];
                wb_rs1v <= h_a;
                wb_rs2v <= h_b;
                wb_rd   <= r_rd[head];
                wb_wen  <= c_ok && r_rdw[head];
                wb_result <= c_rd_val;
                wb_csr_wen <= csr_wen;
                wb_csr_wdata <= csr_wdata;
                wb_spec <= c_ok && h_spec_ld;
                wb_sb   <= sb_push;
                if (h_spec_ld) begin
                    wb_ld    <= c_ok;
                    wb_st    <= 1'b0;
                    wb_addr  <= r_maddr[head];
                    wb_mask  <= h_spec_mask;
                    wb_rdata <= r_mdata[head] & h_spec_bmask;
                    wb_wdata <= 32'd0;
                    wb_pword1 <= r_pword[head];
                    wb_pword2 <= r_pword[head];
                end else begin
                    wb_ld    <= c_ok && h_last_rsp && (h_loadop || r_amo[head]);
                    wb_st    <= c_ok && (h_last_rsp || h_sb_go) && (h_store || r_amo[head]);
                    wb_addr  <= h_addr;
                    wb_mask  <= h_mask;
                    wb_rdata <= h_load_raw & h_bmask;
                    wb_wdata <= (r_amo[head] ? amo_wdata : h_b) & h_bmask;
                    // The physical words asked for: as the pipeline reports
                    // them, also for an access that trapped.
                    wb_pword1 <= h_sb_go ? r_pword[head] : h_second ? first_pword : (hs == HS_W1 ? req_pword : d_pword);
                    wb_pword2 <= h_sb_go ? r_pword[head] : (hs == HS_W1 || hs == HS_W2) ? req_pword : d_pword;
                end
                if (c_ok) begin
                    cghr    <= cghr_next;
                    cras_sp <= r_rsp[x_last];
                    if (r_lr[head]) begin
                        resv_valid <= 1'b1;
                        resv_word  <= h_addr[31:2];
                        resv_pword <= req_pword;
                    end else if (r_sc[head]) begin
                        resv_valid <= 1'b0;
                    end
                    // The registers that the retiring instructions'
                    // destinations had before are free again; in order,
                    // so that of two that write the same register the
                    // later one's mapping stays.
                    /* verilator lint_off BLKSEQ */
                    fl_n = {(PB+1){1'b0}};
                    if (r_rdw[head]) begin
                        crat[r_rd[head]] <= r_preg[head];
                        fl[fl_tail[PB-1:0]] <= r_opreg[head];
                        fl_n = fl_n + 1'b1;
                    end
                    for (i = 1; i < RW; i = i + 1) begin
                        if (x_go[i] && r_rdw[head + i[RB-1:0]]) begin
                            crat[r_rd[head + i[RB-1:0]]] <= r_preg[head + i[RB-1:0]];
                            fl[fl_tail[PB-1:0] + fl_n[PB-1:0]] <= r_opreg[head + i[RB-1:0]];
                            fl_n = fl_n + 1'b1;
                        end
                    end
                    /* verilator lint_on BLKSEQ */
                    fl_tail  <= fl_tail + fl_n;
                    fl_chead <= fl_chead + fl_n;
                end
            end
            wbx_valid <= x_go;
            wbx_st_pword <= r_pword[xs_idx];
            for (i = 1; i < RW; i = i + 1) begin
                if (x_go[i]) begin
                    wbx_pc[32*i +: 32]     <= r_pc[head + i[RB-1:0]];
                    wbx_insn[32*i +: 32]   <= r_insn[head + i[RB-1:0]];
                    wbx_npc[32*i +: 32]    <= r_npc[head + i[RB-1:0]];
                    wbx_rs1[5*i +: 5]      <= r_rs1[head + i[RB-1:0]];
                    wbx_rs2[5*i +: 5]      <= r_rs2[head + i[RB-1:0]];
                    wbx_rs1v[32*i +: 32]   <= prf[r_ps1[head + i[RB-1:0]]];
                    wbx_rs2v[32*i +: 32]   <= prf[r_ps2[head + i[RB-1:0]]];
                    wbx_rd[5*i +: 5]       <= r_rd[head + i[RB-1:0]];
                    wbx_wen[i]             <= r_rdw[head + i[RB-1:0]];
                    wbx_result[32*i +: 32] <= prf[r_preg[head + i[RB-1:0]]];
                    // (A load among them was made before, and kept.)
                    wbx_ld[i]              <= r_load[head + i[RB-1:0]];
                    wbx_st[i]              <= r_store[head + i[RB-1:0]];
                    wbx_addr[32*i +: 32]   <= r_maddr[head + i[RB-1:0]];
                    wbx_mask[4*i +: 4]     <= lanes_of(r_f3[head + i[RB-1:0]][1:0]);
                    wbx_rdata[32*i +: 32]  <= r_mdata[head + i[RB-1:0]] & bytes_of(lanes_of(r_f3[head + i[RB-1:0]][1:0]));
                end
            end
            count <= count + {{(RB-2){1'b0}}, nd} - n_ret_w[RB:0];

            // ---------------- dropping what is younger than a mispredicted branch
            if (early) begin
                tail  <= a_rob + {{(RB-1){1'b0}}, 1'b1};
                count <= {1'b0, a_age} + {{RB{1'b0}}, 1'b1} - n_ret_w[RB:0];
                halt  <= 1'b0;
                // The history and the return stack as that instruction
                // left them (what younger ones wrote into the stack stays:
                // a wrong guess later, no more).
                ghr    <= a_branch ? {r_ghr[a_rob][GH-2:0], a_taken} : r_ghr[a_rob];
                ras_sp <= r_rsp[a_rob];
                // Undo the renaming of each entry that goes, the youngest
                // first, so that for a register renamed more than once the
                // oldest of them has the last word.
                /* verilator lint_off BLKSEQ */
                undone = {(PB+1){1'b0}};
                for (i = 0; i < NR; i = i + 1) begin
                    u_idx = tail - {{(RB-1){1'b0}}, 1'b1} - i[RB-1:0];
                    u_age = u_idx - head;
                    if ({1'b0, u_age} < count && u_age > a_age && r_rdw[u_idx]) begin
                        rat[r_rd[u_idx]] <= r_opreg[u_idx];
                        undone = undone + 1'b1;
                    end
                end
                /* verilator lint_on BLKSEQ */
                fl_head <= fl_head - undone;
                if ((ld_state != LD_IDLE && !sp_rsp && younger(ld_rob, head, a_age)) ||
                    (m_sent && younger(m_rob, head, a_age)))
                    ld_kill <= 1'b1;
            end

            // ---------------- dropping everything younger
            if (flush) begin
                tail  <= head_next;
                count <= {(RB+1){1'b0}};
                for (i = 0; i < 32; i = i + 1)
                    rat[i] <= crat[i];
                if (c_ok && r_rdw[head])
                    rat[r_rd[head]] <= r_preg[head];
                fl_head <= fl_chead + {{PB{1'b0}}, c_ok && r_rdw[head]};
                q_v     <= {IQ_SIZE{1'b0}};
                iq_n    <= {(QB+1){1'b0}};
                halt    <= 1'b0;
                ghr     <= c_ok ? cghr_next : cghr;
                ras_sp  <= c_ok ? r_rsp[head] : cras_sp;
                md_busy <= 1'b0;
                // (Also a read that goes out in this very cycle.)
                if ((ld_state != LD_IDLE && !sp_rsp) || m_sent)
                    ld_kill <= 1'b1;
            end
        end
    end
    `undef WOKEN

    // Nothing here reads these (they are for testbenches, or parts of
    // values that are only partly used).
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = &{1'b0, irq_any, dbus_req_spec, dbus_req_sb, wb_spec, wb_sb, x_go[0], sel_x[QB], sel_x[2*QB+1], sel_alu[QB], sel_md[QB], sel_mp[QB], mp_in_rob, sel_mem[QB], sel_m2[QB],
                    a_rs1_imm[0], ptw_fire, ptw_rsp,
                    dispatch, id_pc, if_valid, bp_u_valid, bp_u_taken, bp_u_ind, bp_u_pc, bp_u_target, bp_known, bp_taken, 1'b0};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
