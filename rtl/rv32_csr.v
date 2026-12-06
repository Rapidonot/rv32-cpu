// rv32_csr.v - machine-mode control and status registers.
//
// All CSR state changes happen when an instruction commits (leaves the MEM
// stage of rv32_core): an explicit CSR write, a trap being taken, or MRET.
// Instructions therefore see the CSRs strictly in program order.
//
// Implemented (machine mode only; there is no user mode yet):
//   mstatus (MIE, MPIE; MPP reads 3), mstatush (0), misa (RV32IMA[C], read-only),
//   mie, mip (MEIP/MTIP/MSIP follow the three interrupt inputs, read-only),
//   mtvec (direct and vectored), mscratch,
//   mepc, mcause, mtval, mcycle[h], minstret[h] and their read-only shadows
//   cycle[h], instret[h], mvendorid/marchid/mimpid/mhartid/mconfigptr (0),
//   tselect/tdata1/tdata2 (read 0: no debug triggers).
// The PMP CSRs are in rv32_pmp.v; this module only says that they exist.
// Anything else does not exist and is an illegal instruction.
`default_nettype none

module rv32_csr #(
    parameter HAS_PMP = 1,      // pmpcfg0-3 and pmpaddr0-15 exist (they live in rv32_pmp.v)
    parameter RVC = 1           // the C extension: misa.C, and mepc may be 2 mod 4
) (
    input  wire        clk,
    input  wire        rst,

    // Does a CSR exist? Used by decode, purely combinational.
    input  wire [11:0] chk_addr,
    output reg         chk_exists,

    // Access by the CSR instruction that is committing.
    input  wire [11:0] addr,
    output reg  [31:0] rdata,
    input  wire        wen,
    input  wire [31:0] wdata,

    // An instruction commits without trapping (counts in minstret).
    input  wire        instr_commit,

    // A trap is taken: record it and disable interrupts.
    input  wire        trap_take,
    input  wire [31:0] trap_epc,
    input  wire        trap_interrupt,  // mcause[31]
    input  wire [4:0]  trap_code,       // mcause[4:0]
    input  wire [31:0] trap_tval,

    // MRET commits.
    input  wire        mret_take,

    // Interrupt requests (levels) and what the core should do about them.
    input  wire        irq_software,
    input  wire        irq_timer,
    input  wire        irq_external,
    output wire        irq_pending,     // an interrupt is pending and enabled, and mstatus.MIE is set
    output wire        irq_any,         // an interrupt is pending and enabled in mie
    output wire [3:0]  irq_code,        // its mcause code; 0 when irq_any is 0

    output wire [31:0] trap_vector,     // where the trap described by trap_* must go
    output wire [31:0] mepc_out
);
    localparam [11:0] MSTATUS   = 12'h300, MISA      = 12'h301, MIE       = 12'h304,
                      MTVEC     = 12'h305, MSTATUSH  = 12'h310, MSCRATCH  = 12'h340,
                      MEPC      = 12'h341, MCAUSE    = 12'h342, MTVAL     = 12'h343,
                      MIP       = 12'h344, TSELECT   = 12'h7a0, TDATA1    = 12'h7a1,
                      TDATA2    = 12'h7a2, MCYCLE    = 12'hb00, MINSTRET  = 12'hb02,
                      MCYCLEH   = 12'hb80, MINSTRETH = 12'hb82, CYCLE     = 12'hc00,
                      INSTRET   = 12'hc02, CYCLEH    = 12'hc80, INSTRETH  = 12'hc82,
                      MVENDORID = 12'hf11, MARCHID   = 12'hf12, MIMPID    = 12'hf13,
                      MHARTID   = 12'hf14, MCONFIGPTR = 12'hf15;

    localparam [31:0] MISA_VALUE = (RVC != 0) ? 32'h4000_1105    // RV32IMAC
                                              : 32'h4000_1101;   // RV32IMA

    reg        mstatus_mie, mstatus_mpie;
    reg        mie_meie, mie_mtie, mie_msie;
    reg [31:0] mtvec, mscratch, mepc, mtval;
    reg        mcause_int;
    reg [4:0]  mcause_code;
    reg [63:0] mcycle, minstret;

    // Pending and enabled, in the order the privileged spec ranks them:
    // external, then software, then timer.
    wire take_ext  = irq_external && mie_meie;
    wire take_soft = irq_software && mie_msie;
    wire take_tmr  = irq_timer    && mie_mtie;
    assign irq_any     = take_ext || take_soft || take_tmr;
    assign irq_pending = mstatus_mie && irq_any;
    assign irq_code    = take_ext  ? 4'd11 :
                         take_soft ? 4'd3  :
                         take_tmr  ? 4'd7  : 4'd0;

    // Exceptions always enter at the mtvec base, whatever its mode. In
    // vectored mode (mtvec[0]) an interrupt enters at base + 4 * cause.
    wire [31:0] mtvec_base = {mtvec[31:2], 2'b00};
    assign trap_vector = (trap_interrupt && mtvec[0]) ? mtvec_base + {25'd0, trap_code, 2'b00}
                                                      : mtvec_base;
    assign mepc_out  = mepc;

    always @* begin
        case (chk_addr)
            MSTATUS, MISA, MIE, MTVEC, MSTATUSH, MSCRATCH, MEPC, MCAUSE, MTVAL, MIP,
            TSELECT, TDATA1, TDATA2, MCYCLE, MINSTRET, MCYCLEH, MINSTRETH,
            CYCLE, INSTRET, CYCLEH, INSTRETH,
            MVENDORID, MARCHID, MIMPID, MHARTID, MCONFIGPTR: chk_exists = 1'b1;
            // pmpcfg0-3 and pmpaddr0-15
            12'h3a0, 12'h3a1, 12'h3a2, 12'h3a3,
            12'h3b0, 12'h3b1, 12'h3b2, 12'h3b3, 12'h3b4, 12'h3b5, 12'h3b6, 12'h3b7,
            12'h3b8, 12'h3b9, 12'h3ba, 12'h3bb, 12'h3bc, 12'h3bd, 12'h3be, 12'h3bf:
                                                             chk_exists = HAS_PMP != 0;
            default:                                         chk_exists = 1'b0;
        endcase
    end

    always @* begin
        case (addr)
            MSTATUS:           rdata = {19'd0, 2'b11, 3'd0, mstatus_mpie, 3'd0, mstatus_mie, 3'd0};
            MISA:              rdata = MISA_VALUE;
            MIE:               rdata = {20'd0, mie_meie, 3'd0, mie_mtie, 3'd0, mie_msie, 3'd0};
            MTVEC:             rdata = mtvec;
            MSCRATCH:          rdata = mscratch;
            MEPC:              rdata = mepc;
            MCAUSE:            rdata = {mcause_int, 26'd0, mcause_code};
            MTVAL:             rdata = mtval;
            MIP:               rdata = {20'd0, irq_external, 3'd0, irq_timer, 3'd0, irq_software, 3'd0};
            MCYCLE, CYCLE:     rdata = mcycle[31:0];
            MCYCLEH, CYCLEH:   rdata = mcycle[63:32];
            MINSTRET, INSTRET: rdata = minstret[31:0];
            MINSTRETH, INSTRETH: rdata = minstret[63:32];
            default:           rdata = 32'd0;   // mstatush, ids, triggers
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            mstatus_mie  <= 1'b0;
            mstatus_mpie <= 1'b0;
            mie_meie     <= 1'b0;
            mie_mtie     <= 1'b0;
            mie_msie     <= 1'b0;
            mtvec        <= 32'd0;
            mscratch     <= 32'd0;
            mepc         <= 32'd0;
            mtval        <= 32'd0;
            mcause_int   <= 1'b0;
            mcause_code  <= 5'd0;
            mcycle       <= 64'd0;
            minstret     <= 64'd0;
        end else begin
            mcycle <= mcycle + 64'd1;
            if (instr_commit)
                minstret <= minstret + 64'd1;

            // Explicit writes. A write to a counter replaces this cycle's
            // increment, so the next instruction reads exactly the value
            // written (the assignments below come last and win).
            if (wen) begin
                case (addr)
                    MSTATUS: begin
                        mstatus_mie  <= wdata[3];
                        mstatus_mpie <= wdata[7];
                    end
                    MIE: begin
                        mie_meie <= wdata[11];
                        mie_mtie <= wdata[7];
                        mie_msie <= wdata[3];
                    end
                    MTVEC:     mtvec    <= {wdata[31:2], 1'b0, wdata[0]};  // modes 0 and 1 only
                    MSCRATCH:  mscratch <= wdata;
                    // Bit 1 exists only when instructions can start there.
                    MEPC:      mepc     <= {wdata[31:2], (RVC != 0) && wdata[1], 1'b0};
                    MCAUSE: begin
                        mcause_int  <= wdata[31];
                        mcause_code <= wdata[4:0];
                    end
                    MTVAL:     mtval    <= wdata;
                    MCYCLE:    mcycle[31:0]    <= wdata;
                    MCYCLEH:   mcycle[63:32]   <= wdata;
                    MINSTRET:  minstret <= {minstret[63:32], wdata};
                    MINSTRETH: minstret <= {wdata, minstret[31:0]};
                    default: ;  // misa, mstatush, mip, triggers: writes ignored
                endcase
            end

            if (trap_take) begin
                mepc         <= trap_epc;
                mcause_int   <= trap_interrupt;
                mcause_code  <= trap_code;
                mtval        <= trap_tval;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
            end else if (mret_take) begin
                mstatus_mie  <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
