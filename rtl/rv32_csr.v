// rv32_csr.v - control and status registers, and the privilege mode.
//
// All CSR state changes happen when an instruction commits (leaves the MEM
// stage of rv32_core): an explicit CSR write, a trap being taken, MRET or
// SRET. Instructions therefore see the CSRs strictly in program order.
//
// With SUPERVISOR = 0 there is machine mode only:
//   mstatus (MIE, MPIE; MPP reads 3), mstatush (0), misa (RV32IMA[C], read-only),
//   mie, mip (MEIP/MTIP/MSIP follow the three interrupt inputs, read-only),
//   mtvec (direct and vectored), mscratch,
//   mepc, mcause, mtval, mcycle[h], minstret[h] and their read-only shadows
//   cycle[h], instret[h], mvendorid/marchid/mimpid/mhartid/mconfigptr (0),
//   tselect/tdata1/tdata2 (read 0: no debug triggers).
// The PMP CSRs are in rv32_pmp.v; this module only says that they exist.
// Anything else does not exist and is an illegal instruction.
//
// With SUPERVISOR = 1 there are supervisor and user modes as well:
//   the current mode (`priv`), mstatus.SIE/SPIE/SPP/MPP/MPRV/SUM/MXR/TVM/TW/TSR,
//   medeleg, mideleg, mcounteren; the supervisor interrupts SEIP/STIP/SSIP as
//   writable bits of mip, with their enables in mie; sstatus, sie, sip (views
//   of the machine registers), stvec, scounteren, sscratch, sepc, scause,
//   stval and satp (Sv32: MODE and PPN; no address-space identifiers).
//   A CSR may be accessed only from a mode at least as privileged as bits
//   9:8 of its address say; cycle and instret need the counter-enable bits
//   below machine mode; satp traps in supervisor mode when mstatus.TVM is set.
// A trap from S or U mode whose cause is set in medeleg (mideleg for an
// interrupt) is taken in supervisor mode: sepc/scause/stval, to stvec.
`default_nettype none

module rv32_csr #(
    parameter HAS_PMP = 1,      // pmpcfg0-3 and pmpaddr0-15 exist (they live in rv32_pmp.v)
    parameter RVC = 1,          // the C extension: misa.C, and mepc may be 2 mod 4
    parameter SUPERVISOR = 0,   // supervisor and user modes
    parameter [31:0] HARTID = 32'd0     // what mhartid reads
) (
    input  wire        clk,
    input  wire        rst,

    // Does a CSR exist, and may the current mode access it? Used by decode,
    // purely combinational.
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

    // MRET commits. SRET commits.
    input  wire        mret_take,
    input  wire        sret_take,

    // Interrupt requests (levels) and what the core should do about them.
    input  wire        irq_software,
    input  wire        irq_timer,
    input  wire        irq_external,
    output wire        irq_pending,     // an interrupt is pending and enabled, and mstatus.MIE is set
    output wire        irq_any,         // an interrupt is pending and enabled in mie
    output wire [3:0]  irq_code,        // its mcause code; 0 when irq_any is 0

    output wire [31:0] trap_vector,     // where the trap described by trap_* must go
    output wire [31:0] mepc_out,
    output wire [31:0] sepc_out,

    // The privilege mode (3 = M, 1 = S, 0 = U) and the mstatus and satp
    // fields the core acts on. All constant without SUPERVISOR.
    output wire [1:0]  priv,
    output wire [1:0]  st_mpp,
    output wire        st_mprv,
    output wire        st_sum,
    output wire        st_mxr,
    output wire        st_tvm,
    output wire        st_tw,
    output wire        st_tsr,
    output wire        satp_mode,       // 1: Sv32 translation below machine mode
    output wire [21:0] satp_ppn
);
    localparam S = SUPERVISOR != 0;

    localparam [11:0] MSTATUS   = 12'h300, MISA      = 12'h301, MIE       = 12'h304,
                      MTVEC     = 12'h305, MSTATUSH  = 12'h310, MSCRATCH  = 12'h340,
                      MEPC      = 12'h341, MCAUSE    = 12'h342, MTVAL     = 12'h343,
                      MIP       = 12'h344, TSELECT   = 12'h7a0, TDATA1    = 12'h7a1,
                      TDATA2    = 12'h7a2, MCYCLE    = 12'hb00, MINSTRET  = 12'hb02,
                      MCYCLEH   = 12'hb80, MINSTRETH = 12'hb82, CYCLE     = 12'hc00,
                      INSTRET   = 12'hc02, CYCLEH    = 12'hc80, INSTRETH  = 12'hc82,
                      MVENDORID = 12'hf11, MARCHID   = 12'hf12, MIMPID    = 12'hf13,
                      MHARTID   = 12'hf14, MCONFIGPTR = 12'hf15;
    localparam [11:0] SSTATUS   = 12'h100, SIE       = 12'h104, STVEC     = 12'h105,
                      SCOUNTEREN = 12'h106, SSCRATCH = 12'h140, SEPC      = 12'h141,
                      SCAUSE    = 12'h142, STVAL     = 12'h143, SIP       = 12'h144,
                      SATP      = 12'h180, MEDELEG   = 12'h302, MIDELEG   = 12'h303,
                      MCOUNTEREN = 12'h306;
    localparam [1:0]  PRV_U = 2'b00, PRV_S = 2'b01, PRV_M = 2'b11;

    localparam [31:0] MISA_VALUE = (RVC != 0) ? 32'h4000_1105    // RV32IMAC
                                              : 32'h4000_1101;   // RV32IMA

    reg        mstatus_mie, mstatus_mpie;
    reg        mie_meie, mie_mtie, mie_msie;
    reg [31:0] mtvec, mscratch, mepc, mtval;
    reg        mcause_int;
    reg [4:0]  mcause_code;
    reg [63:0] mcycle, minstret;

    // Supervisor and user modes. Without SUPERVISOR none of these registers
    // is ever written: they keep their reset values and synthesis removes
    // them.
    reg [1:0]  priv_r, mstatus_mpp;
    reg        mstatus_sie, mstatus_spie, mstatus_spp;
    reg        mstatus_mprv, mstatus_sum, mstatus_mxr, mstatus_tvm, mstatus_tw, mstatus_tsr;
    reg        mie_seie, mie_stie, mie_ssie;
    reg        mip_seip, mip_stip, mip_ssip;
    reg        mideleg_se, mideleg_st, mideleg_ss;
    reg [15:0] medeleg;
    reg [2:0]  mcounteren, scounteren;
    reg [31:0] stvec, sscratch, sepc, stval;
    reg        scause_int;
    reg [4:0]  scause_code;
    reg        satp_mode_r;
    reg [21:0] satp_ppn_r;

    assign priv      = S ? priv_r : PRV_M;
    assign st_mpp    = mstatus_mpp;
    assign st_mprv   = mstatus_mprv;
    assign st_sum    = mstatus_sum;
    assign st_mxr    = mstatus_mxr;
    assign st_tvm    = mstatus_tvm;
    assign st_tw     = mstatus_tw;
    assign st_tsr    = mstatus_tsr;
    assign satp_mode = satp_mode_r;
    assign satp_ppn  = satp_ppn_r;

    // Pending and enabled, in the order the privileged spec ranks them:
    // external, then software, then timer.
    wire take_ext  = irq_external && mie_meie;
    wire take_soft = irq_software && mie_msie;
    wire take_tmr  = irq_timer    && mie_mtie;
    // The supervisor interrupts, in their order: external, software, timer.
    // One that is not delegated in mideleg is a machine interrupt like the
    // three above, only of lower priority; a delegated one is taken in
    // supervisor mode, and only from S (with mstatus.SIE) or U mode.
    wire sup_ext   = mip_seip && mie_seie;
    wire sup_soft  = mip_ssip && mie_ssie;
    wire sup_tmr   = mip_stip && mie_stie;
    wire m_any     = take_ext || take_soft || take_tmr ||
                     (sup_ext && !mideleg_se) || (sup_soft && !mideleg_ss) || (sup_tmr && !mideleg_st);
    wire s_ext     = sup_ext && mideleg_se, s_soft = sup_soft && mideleg_ss, s_tmr = sup_tmr && mideleg_st;
    wire s_any     = (s_ext || s_soft || s_tmr) &&
                     (priv == PRV_U || (priv == PRV_S && mstatus_sie));
    // Machine interrupts are always enabled below machine mode.
    wire m_enabled = mstatus_mie || priv != PRV_M;
    assign irq_any     = m_any || s_any;
    assign irq_pending = (m_enabled && m_any) || s_any;
    wire [3:0] m_code  = take_ext  ? 4'd11 :
                         take_soft ? 4'd3  :
                         take_tmr  ? 4'd7  :
                         sup_ext  && !mideleg_se ? 4'd9 :
                         sup_soft && !mideleg_ss ? 4'd1 :
                         sup_tmr  && !mideleg_st ? 4'd5 : 4'd0;
    wire [3:0] s_code  = s_ext ? 4'd9 : s_soft ? 4'd1 : 4'd5;
    assign irq_code    = ((m_enabled && m_any) || !s_any) ? m_code : s_code;

    // Where the trap described by trap_* is taken: in supervisor mode if it
    // comes from S or U mode and its cause is delegated.
    wire        deleg_bit = trap_interrupt ? ((trap_code == 5'd9 && mideleg_se) ||
                                              (trap_code == 5'd1 && mideleg_ss) ||
                                              (trap_code == 5'd5 && mideleg_st))
                                           : (!trap_code[4] && medeleg[trap_code[3:0]]);
    wire        trap_to_s = S && priv != PRV_M && deleg_bit;

    // Exceptions always enter at the mtvec base, whatever its mode. In
    // vectored mode (mtvec[0]) an interrupt enters at base + 4 * cause.
    // (stvec likewise.)
    // (Bit 1 of a trap vector register is always zero.)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] xtvec      = trap_to_s ? stvec : mtvec;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [31:0] mtvec_base = {xtvec[31:2], 2'b00};
    assign trap_vector = (trap_interrupt && xtvec[0]) ? mtvec_base + {25'd0, trap_code, 2'b00}
                                                      : mtvec_base;
    assign mepc_out  = mepc;
    assign sepc_out  = sepc;

    // May the current mode access the CSR at chk_addr? Bits 9:8 of the
    // address give the lowest mode that may. cycle and instret (bits 0 and 2
    // of the counter-enable registers) are for machine mode only unless
    // mcounteren allows supervisor mode, and scounteren user mode as well.
    wire chk_ctr_bit = chk_addr[1] ? (mcounteren[2] && (priv == PRV_S || scounteren[2]))
                                   : (mcounteren[0] && (priv == PRV_S || scounteren[0]));
    wire chk_ctr_ok  = priv == PRV_M || chk_ctr_bit;
    wire chk_priv_ok = !S || priv_r >= chk_addr[9:8];
    reg  chk_found;

    always @* begin
        chk_exists = chk_found && chk_priv_ok;
    end
    always @* begin
        case (chk_addr)
            MSTATUS, MISA, MIE, MTVEC, MSTATUSH, MSCRATCH, MEPC, MCAUSE, MTVAL, MIP,
            TSELECT, TDATA1, TDATA2, MCYCLE, MINSTRET, MCYCLEH, MINSTRETH,
            MVENDORID, MARCHID, MIMPID, MHARTID, MCONFIGPTR: chk_found = 1'b1;
            CYCLE, INSTRET, CYCLEH, INSTRETH:                chk_found = chk_ctr_ok;
            SSTATUS, SIE, STVEC, SCOUNTEREN, SSCRATCH, SEPC, SCAUSE, STVAL, SIP,
            MEDELEG, MIDELEG, MCOUNTEREN:                    chk_found = S;
            SATP:                                            chk_found = S && !(priv == PRV_S && mstatus_tvm);
            // pmpcfg0-3 and pmpaddr0-15
            12'h3a0, 12'h3a1, 12'h3a2, 12'h3a3,
            12'h3b0, 12'h3b1, 12'h3b2, 12'h3b3, 12'h3b4, 12'h3b5, 12'h3b6, 12'h3b7,
            12'h3b8, 12'h3b9, 12'h3ba, 12'h3bb, 12'h3bc, 12'h3bd, 12'h3be, 12'h3bf:
                                                             chk_found = HAS_PMP != 0;
            default:                                         chk_found = 1'b0;
        endcase
    end

    // The registers as they read with SUPERVISOR, in the manual's layout.
    wire [31:0] mstatus_all = {9'd0, mstatus_tsr, mstatus_tw, mstatus_tvm, mstatus_mxr, mstatus_sum,
                               mstatus_mprv, 4'd0, mstatus_mpp, 2'd0, mstatus_spp, mstatus_mpie,
                               1'b0, mstatus_spie, 1'b0, mstatus_mie, 1'b0, mstatus_sie, 1'b0};
    localparam [31:0] SSTATUS_MASK = 32'h000c_0122;     // MXR, SUM, SPP, SPIE, SIE
    wire [31:0] mie_all     = {20'd0, mie_meie, 1'b0, mie_seie, 1'b0, mie_mtie, 1'b0, mie_stie, 1'b0,
                               mie_msie, 1'b0, mie_ssie, 1'b0};
    wire [31:0] mip_all     = {20'd0, irq_external, 1'b0, mip_seip, 1'b0, irq_timer, 1'b0, mip_stip, 1'b0,
                               irq_software, 1'b0, mip_ssip, 1'b0};
    wire [31:0] mideleg_all = {22'd0, mideleg_se, 3'd0, mideleg_st, 3'd0, mideleg_ss, 1'b0};
    // medeleg: every exception this core raises except ECALL from M mode.
    localparam [15:0] MEDELEG_MASK = 16'hb3ff;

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
            MHARTID:           rdata = HARTID;
            default:           rdata = 32'd0;   // mstatush, the other ids, triggers
        endcase
        if (S) begin
            case (addr)
                MSTATUS:    rdata = mstatus_all;
                MISA:       rdata = MISA_VALUE | 32'h0014_0000;     // S and U
                SSTATUS:    rdata = mstatus_all & SSTATUS_MASK;
                MIE:        rdata = mie_all;
                SIE:        rdata = mie_all & mideleg_all;
                MIP:        rdata = mip_all;
                SIP:        rdata = mip_all & mideleg_all;
                MEDELEG:    rdata = {16'd0, medeleg};
                MIDELEG:    rdata = mideleg_all;
                MCOUNTEREN: rdata = {29'd0, mcounteren};
                SCOUNTEREN: rdata = {29'd0, scounteren};
                STVEC:      rdata = stvec;
                SSCRATCH:   rdata = sscratch;
                SEPC:       rdata = sepc;
                SCAUSE:     rdata = {scause_int, 26'd0, scause_code};
                STVAL:      rdata = stval;
                SATP:       rdata = {satp_mode_r, 9'd0, satp_ppn_r};
                default: ;
            endcase
        end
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
            priv_r       <= PRV_M;
            mstatus_mpp  <= 2'b00;
            mstatus_sie  <= 1'b0;
            mstatus_spie <= 1'b0;
            mstatus_spp  <= 1'b0;
            mstatus_mprv <= 1'b0;
            mstatus_sum  <= 1'b0;
            mstatus_mxr  <= 1'b0;
            mstatus_tvm  <= 1'b0;
            mstatus_tw   <= 1'b0;
            mstatus_tsr  <= 1'b0;
            mie_seie     <= 1'b0;
            mie_stie     <= 1'b0;
            mie_ssie     <= 1'b0;
            mip_seip     <= 1'b0;
            mip_stip     <= 1'b0;
            mip_ssip     <= 1'b0;
            mideleg_se   <= 1'b0;
            mideleg_st   <= 1'b0;
            mideleg_ss   <= 1'b0;
            medeleg      <= 16'd0;
            mcounteren   <= 3'd0;
            scounteren   <= 3'd0;
            stvec        <= 32'd0;
            sscratch     <= 32'd0;
            sepc         <= 32'd0;
            stval        <= 32'd0;
            scause_int   <= 1'b0;
            scause_code  <= 5'd0;
            satp_mode_r  <= 1'b0;
            satp_ppn_r   <= 22'd0;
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
            if (wen && S) begin
                case (addr)
                    MSTATUS: begin
                        mstatus_sie  <= wdata[1];
                        mstatus_spie <= wdata[5];
                        mstatus_spp  <= wdata[8];
                        // MPP holds U, S or M: a write of 2 leaves it.
                        if (wdata[12:11] != 2'b10)
                            mstatus_mpp <= wdata[12:11];
                        mstatus_mprv <= wdata[17];
                        mstatus_sum  <= wdata[18];
                        mstatus_mxr  <= wdata[19];
                        mstatus_tvm  <= wdata[20];
                        mstatus_tw   <= wdata[21];
                        mstatus_tsr  <= wdata[22];
                    end
                    SSTATUS: begin
                        mstatus_sie  <= wdata[1];
                        mstatus_spie <= wdata[5];
                        mstatus_spp  <= wdata[8];
                        mstatus_sum  <= wdata[18];
                        mstatus_mxr  <= wdata[19];
                    end
                    MIE: begin
                        mie_seie <= wdata[9];
                        mie_stie <= wdata[5];
                        mie_ssie <= wdata[1];
                    end
                    // sie and sip show, and change, only what is delegated.
                    SIE: begin
                        if (mideleg_se) mie_seie <= wdata[9];
                        if (mideleg_st) mie_stie <= wdata[5];
                        if (mideleg_ss) mie_ssie <= wdata[1];
                    end
                    MIP: begin
                        mip_seip <= wdata[9];
                        mip_stip <= wdata[5];
                        mip_ssip <= wdata[1];
                    end
                    SIP: begin
                        if (mideleg_ss) mip_ssip <= wdata[1];
                    end
                    MEDELEG:    medeleg <= wdata[15:0] & MEDELEG_MASK;
                    MIDELEG: begin
                        mideleg_se <= wdata[9];
                        mideleg_st <= wdata[5];
                        mideleg_ss <= wdata[1];
                    end
                    MCOUNTEREN: mcounteren <= wdata[2:0];
                    SCOUNTEREN: scounteren <= wdata[2:0];
                    STVEC:      stvec    <= {wdata[31:2], 1'b0, wdata[0]};
                    SSCRATCH:   sscratch <= wdata;
                    SEPC:       sepc     <= {wdata[31:2], (RVC != 0) && wdata[1], 1'b0};
                    SCAUSE: begin
                        scause_int  <= wdata[31];
                        scause_code <= wdata[4:0];
                    end
                    STVAL:      stval    <= wdata;
                    SATP: begin
                        satp_mode_r <= wdata[31];
                        satp_ppn_r  <= wdata[21:0];
                    end
                    default: ;
                endcase
            end

            if (trap_take && trap_to_s) begin
                sepc         <= trap_epc;
                scause_int   <= trap_interrupt;
                scause_code  <= trap_code;
                stval        <= trap_tval;
                mstatus_spie <= mstatus_sie;
                mstatus_sie  <= 1'b0;
                mstatus_spp  <= priv_r[0];
                priv_r       <= PRV_S;
            end else
            if (trap_take) begin
                mepc         <= trap_epc;
                mcause_int   <= trap_interrupt;
                mcause_code  <= trap_code;
                mtval        <= trap_tval;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
                if (S) begin
                    mstatus_mpp <= priv_r;
                    priv_r      <= PRV_M;
                end
            end else if (mret_take) begin
                mstatus_mie  <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
                if (S) begin
                    // Back to the mode in MPP, which becomes U. Leaving
                    // machine mode clears MPRV.
                    priv_r      <= mstatus_mpp;
                    mstatus_mpp <= PRV_U;
                    if (mstatus_mpp != PRV_M)
                        mstatus_mprv <= 1'b0;
                end
            end else if (sret_take && S) begin
                mstatus_sie  <= mstatus_spie;
                mstatus_spie <= 1'b1;
                priv_r       <= {1'b0, mstatus_spp};
                mstatus_spp  <= 1'b0;
                mstatus_mprv <= 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
