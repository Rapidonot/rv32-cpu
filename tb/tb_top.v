// tb_top.v - simulation top: core + RAM model + retire checking.
//
// Plusargs:
//   +hex=<file>        32-bit little-endian word image loaded at RAM_BASE
//   +tohost=<hexaddr>  address of the `tohost` symbol; a store of 1 means
//                      PASS, any other non-zero value v means FAIL at test
//                      (v >> 1)
//   +max_cycles=<n>    timeout (default 2,000,000)
//   +trace=<file>      retire trace: one line per retired instruction, in the
//                      format documented in scripts/difftest.py. The
//                      reference model (ref/rv32_ref.c) writes the same.
//   +stall=<seed>      non-zero: insert pseudo-random wait states on both
//                      buses (requests not accepted at once, responses
//                      delayed by up to three extra cycles). The retire
//                      trace must not depend on this.
//   +irq=<seed>       non-zero: the interrupt generator raises the software,
//                      timer and external interrupt requests at
//                      pseudo-random times (see "Interrupt sources" below)
//   +irqlog=<file>     log of when interrupt requests were raised by the
//                      generator and when interrupts were taken, counted in
//                      trace lines. The reference model reads it
//                      (+irqlog=) to take the same interrupts at the same
//                      instructions and to check that each one was allowed.
//
// Besides RAM there are a few device registers (word access, any strobes):
//   0x0200_0000  msip      bit 0 = software interrupt request    (CLINT layout)
//   0x0200_4000  mtimecmp  64 bits, low word first; resets to all ones
//   0x0200_bff8  mtime     64 bits, counts clock cycles, writable
//   0x0300_0000  extirq    bit 0 = external interrupt request (test device)
// The timer interrupt request is mtime >= mtimecmp. Every other address
// outside RAM answers with a bus error.
//
// Exactly one line starting with "RESULT " is printed before $finish. The
// result is decided when the store to tohost retires, so everything older
// has been traced and nothing younger counts. Traps do not end the run: they
// appear in the trace and execution continues at mtvec.
`default_nettype none

module tb_top (
    input wire clk,
    input wire rst
);
    parameter [31:0] RAM_BASE  = 32'h8000_0000;
    parameter        RAM_WORDS = 1 << 18;          // 1 MiB
    parameter        MUL_FAST  = 1;                // passed to the core
    parameter        MUL_BITS  = 4;                // passed to the core
    parameter        RVC       = 1;                // passed to the core
    parameter        BPRED     = 1;                // passed to the core
    parameter        SUPERVISOR = 0;               // passed to the core
    parameter        TLB_ENTRIES = 16;             // passed to the core
    // TB_OOO defined (-DTB_OOO, which the Makefile gives with OOO=1; not a
    // parameter, because Verilator looks up the names inside the core even
    // in a generate branch that is not taken, and the pipeline has no such
    // names): the core is the out-of-order one (rtl_ooo/). It reads memory
    // before it knows that the load will retire, so a read on the data bus
    // need not belong to a retiring instruction any more; see "accesses
    // must match retirement" below for what is still required.
    reg [31:0] mem [0:RAM_WORDS-1];

    wire        ibus_req_valid, ibus_req_ready, ibus_rsp_valid, ibus_rsp_err;
    wire [31:0] ibus_req_addr, ibus_rsp_rdata;
    wire        dbus_req_valid, dbus_req_ready, dbus_rsp_valid, dbus_rsp_err;
    wire [31:0] dbus_req_addr, dbus_req_wdata, dbus_rsp_rdata;
    wire [3:0]  dbus_req_wstrb;
    wire        rvfi_valid, rvfi_trap, rvfi_csr_wen;
    wire [31:0] rvfi_cause, rvfi_tval, rvfi_csr_wdata;
    wire [11:0] rvfi_csr_addr;
    wire [31:0] rvfi_insn, rvfi_pc_rdata, rvfi_pc_wdata, rvfi_rd_wdata;
    wire [31:0] rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
    wire [4:0]  rvfi_rd_addr, rvfi_rs1_addr, rvfi_rs2_addr;
    wire [31:0] rvfi_rs1_rdata, rvfi_rs2_rdata;
    wire [3:0]  rvfi_mem_rmask, rvfi_mem_wmask;
    wire        dbus_req_ptw;
    /* verilator lint_off UNUSEDSIGNAL */
    wire        mp_lock_req;        // nothing to ask: there is one core here
    /* verilator lint_on UNUSEDSIGNAL */
    wire [29:0] rvfi_mem_pword1, rvfi_mem_pword2;

    reg         msip, extirq;
    reg [63:0]  mtimecmp, mtime;
    wire        mtip = mtime >= mtimecmp;

    rv32_core #(.RESET_PC(RAM_BASE), .MUL_FAST(MUL_FAST), .MUL_BITS(MUL_BITS), .RVC(RVC), .BPRED(BPRED),
                .SUPERVISOR(SUPERVISOR), .TLB_ENTRIES(TLB_ENTRIES)) dut (
        .clk            (clk),
        .rst            (rst),
        .ibus_req_valid (ibus_req_valid),
        .ibus_req_ready (ibus_req_ready),
        .ibus_req_addr  (ibus_req_addr),
        .ibus_rsp_valid (ibus_rsp_valid),
        .ibus_rsp_err   (ibus_rsp_err),
        .ibus_rsp_rdata (ibus_rsp_rdata),
        .dbus_req_valid (dbus_req_valid),
        .dbus_req_ready (dbus_req_ready),
        .dbus_req_addr  (dbus_req_addr),
        .dbus_req_wdata (dbus_req_wdata),
        .dbus_req_wstrb (dbus_req_wstrb),
        .dbus_rsp_valid (dbus_rsp_valid),
        .dbus_rsp_err   (dbus_rsp_err),
        .dbus_rsp_rdata (dbus_rsp_rdata),
        .dbus_req_ptw   (dbus_req_ptw),
        .mp_lock_req    (mp_lock_req),      // one core: the lock is always its own
        .mp_lock_grant  (1'b1),
        .mp_snoop_valid (1'b0),
        .mp_snoop_word  (30'd0),
        .rvfi_mem_pword1 (rvfi_mem_pword1),
        .rvfi_mem_pword2 (rvfi_mem_pword2),
        .irq_software   (msip),
        .irq_timer      (mtip),
        .irq_external   (extirq),
        .rvfi_valid     (rvfi_valid),
        .rvfi_trap      (rvfi_trap),
        .rvfi_cause     (rvfi_cause),
        .rvfi_tval      (rvfi_tval),
        .rvfi_csr_wen   (rvfi_csr_wen),
        .rvfi_csr_addr  (rvfi_csr_addr),
        .rvfi_csr_wdata (rvfi_csr_wdata),
        .rvfi_insn      (rvfi_insn),
        .rvfi_pc_rdata  (rvfi_pc_rdata),
        .rvfi_pc_wdata  (rvfi_pc_wdata),
        .rvfi_rd_addr   (rvfi_rd_addr),
        .rvfi_rd_wdata  (rvfi_rd_wdata),
        .rvfi_mem_addr  (rvfi_mem_addr),
        .rvfi_mem_rmask (rvfi_mem_rmask),
        .rvfi_mem_wmask (rvfi_mem_wmask),
        .rvfi_mem_rdata (rvfi_mem_rdata),
        .rvfi_mem_wdata (rvfi_mem_wdata),
        .rvfi_rs1_addr  (rvfi_rs1_addr),
        .rvfi_rs2_addr  (rvfi_rs2_addr),
        .rvfi_rs1_rdata (rvfi_rs1_rdata),
        .rvfi_rs2_rdata (rvfi_rs2_rdata)
    );

    // ------------------------------------------------------------ plusargs
    // File names: room for 1023 characters. (They were 128 characters once,
    // and a build directory with a long path made every run fail.)
    reg [8191:0] hex_file;
    reg [31:0]   tohost_addr;
    reg [63:0]   max_cycles;
    reg [63:0]   cycles;
    reg [63:0]   insns;
    reg [63:0]   lines;         // trace lines so far: retired + trapped
    reg [31:0]   irq_seed;
    reg [31:0]   irq_lfsr;
    reg [8191:0] irqlog_file;
    integer      irqlog_fd;
    reg          done;
    reg [8191:0] trace_file;
    integer      trace_fd;
    integer      i;
    reg [31:0]   stall_seed;
    reg [31:0]   lfsr;

    initial begin
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("RESULT ERROR missing +hex=<file>");
            $finish;
        end
        if (!$value$plusargs("tohost=%h", tohost_addr)) tohost_addr = 32'hffff_ffff;
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd2000000;
        if (!$value$plusargs("stall=%d", stall_seed)) stall_seed = 32'd0;
        if (!$value$plusargs("irq=%d", irq_seed)) irq_seed = 32'd0;
        // RAM beyond the image is zero, as in the reference model (Icarus
        // would leave it X, Verilator would zero it anyway).
        for (i = 0; i < RAM_WORDS; i = i + 1)
            mem[i] = 32'd0;
        $readmemh(hex_file, mem);
        cycles = 0;
        insns  = 0;
        lines  = 0;
        done   = 0;
        irqlog_fd = 0;
        if ($value$plusargs("irqlog=%s", irqlog_file)) begin
            irqlog_fd = $fopen(irqlog_file, "w");
            if (irqlog_fd == 0) begin
                $display("RESULT ERROR cannot open interrupt log");
                $finish;
            end
        end
        trace_fd = 0;
        if ($value$plusargs("trace=%s", trace_file)) begin
            trace_fd = $fopen(trace_file, "w");
            if (trace_fd == 0) begin
                $display("RESULT ERROR cannot open trace file");
                $finish;
            end
        end
    end

    // ------------------------------------------------- wait-state generator
    // An explicit LFSR rather than $random, so that Verilator and Icarus
    // insert exactly the same wait states for a given seed.
    wire stall_on = stall_seed != 32'd0;
    always @(posedge clk) begin
        if (rst)
            lfsr <= stall_seed ^ 32'h1234_5678;
        else
            lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]} ^ {31'd0, lfsr == 32'd0};
    end
    wire       i_accept = !stall_on || lfsr[3] || lfsr[9];        // ready 3 cycles in 4
    wire       d_accept = !stall_on || lfsr[5] || lfsr[14];
    wire [1:0] i_extra  = !stall_on ? 2'd0 : (lfsr[17] ? 2'd0 : lfsr[12:11]);
    wire [1:0] d_extra  = !stall_on ? 2'd0 : (lfsr[19] ? 2'd0 : lfsr[24:23]);

    // --------------------------------------------------------- RAM model
    // Each port behaves like a synchronous-read RAM: data is read (and
    // written) in the cycle the request is accepted and presented with
    // rsp_valid one cycle later, or later still when wait states are on.
    // A port accepts a new request only when it has no response left to give.
    wire [31:0] i_off = ibus_req_addr - RAM_BASE;
    wire [31:0] d_off = dbus_req_addr - RAM_BASE;
    wire        i_ok  = i_off < (RAM_WORDS * 4);
    wire        d_ram = d_off < (RAM_WORDS * 4);

    localparam [31:0] MSIP_ADDR = 32'h0200_0000, MTIMECMP_ADDR = 32'h0200_4000,
                      MTIME_ADDR = 32'h0200_bff8, EXTIRQ_ADDR  = 32'h0300_0000;
    wire        d_dev = dbus_req_addr == MSIP_ADDR     || dbus_req_addr == EXTIRQ_ADDR ||
                        dbus_req_addr == MTIMECMP_ADDR || dbus_req_addr == MTIMECMP_ADDR + 32'd4 ||
                        dbus_req_addr == MTIME_ADDR    || dbus_req_addr == MTIME_ADDR + 32'd4;
    wire        d_ok  = d_ram || d_dev;
    reg  [31:0] dev_rdata;
    always @* begin
        case (dbus_req_addr)
            MSIP_ADDR:             dev_rdata = {31'd0, msip};
            EXTIRQ_ADDR:           dev_rdata = {31'd0, extirq};
            MTIMECMP_ADDR:         dev_rdata = mtimecmp[31:0];
            MTIMECMP_ADDR + 32'd4: dev_rdata = mtimecmp[63:32];
            MTIME_ADDR:            dev_rdata = mtime[31:0];
            default:               dev_rdata = mtime[63:32];
        endcase
    end

    reg        i_busy, d_busy;
    reg [1:0]  i_cnt,  d_cnt;
    reg        i_err,  d_err;
    reg [31:0] i_data, d_data;

    // Outside the response cycle rdata and err carry rubbish on purpose: a
    // core that samples them early must not happen to see the right value.
    assign ibus_rsp_valid = i_busy && i_cnt == 2'd0;
    assign ibus_rsp_err   = ibus_rsp_valid ? i_err  : 1'b1;
    assign ibus_rsp_rdata = ibus_rsp_valid ? i_data : 32'hffff_ffff;
    assign ibus_req_ready = i_accept && (!i_busy || ibus_rsp_valid);

    assign dbus_rsp_valid = d_busy && d_cnt == 2'd0;
    assign dbus_rsp_err   = dbus_rsp_valid ? d_err  : 1'b1;
    assign dbus_rsp_rdata = dbus_rsp_valid ? d_data : 32'hbad0_bad0;
    assign dbus_req_ready = d_accept && (!d_busy || dbus_rsp_valid);

    wire i_fire = ibus_req_valid && ibus_req_ready;
    wire d_fire = dbus_req_valid && dbus_req_ready;
    wire [31:0] d_wmask = {{8{dbus_req_wstrb[3]}}, {8{dbus_req_wstrb[2]}},
                           {8{dbus_req_wstrb[1]}}, {8{dbus_req_wstrb[0]}}};

    always @(posedge clk) begin
        if (rst) begin
            i_busy <= 1'b0;
            d_busy <= 1'b0;
        end else begin
            if (i_fire) begin
                i_busy <= 1'b1;
                i_cnt  <= i_extra;
                i_err  <= !i_ok;
                // A failed fetch returns a NOP rather than zero (which would
                // be an illegal instruction anyway): a core that ignored
                // rsp_err must not get away with it.
                i_data <= i_ok ? mem[i_off[19:2]] : 32'h0000_0013;
            end else if (ibus_rsp_valid) begin
                i_busy <= 1'b0;
            end else if (i_busy) begin
                i_cnt  <= i_cnt - 2'd1;
            end

            if (d_fire) begin
                d_busy <= 1'b1;
                d_cnt  <= d_extra;
                d_err  <= !d_ok;
                d_data <= d_ram ? mem[d_off[19:2]] : d_dev ? dev_rdata : 32'hdead_beef;
                if (d_ram && dbus_req_wstrb != 4'd0)
                    mem[d_off[19:2]] <= (mem[d_off[19:2]] & ~d_wmask) | (dbus_req_wdata & d_wmask);
            end else if (dbus_rsp_valid) begin
                d_busy <= 1'b0;
            end else if (d_busy) begin
                d_cnt  <= d_cnt - 2'd1;
            end
        end
    end

    // --------------------------------------------------- interrupt sources
    // The device registers change when the store is accepted on the bus, as
    // in real hardware. With +irq=<seed> a generator also raises requests at
    // pseudo-random times, the way another hart or a device would: it sets
    // msip, sets extirq, or sets mtimecmp to 0 (timer expired), sometimes
    // all three at once. A request stays until the program removes it.
    //
    // The reference model has to know about each such event. It is logged
    // ("R <n> <line>": raised before trace line n) one cycle after it
    // happened, counting the line being written in that cycle: an interrupt
    // retiring just then was decided before the request was visible. The
    // generator pauses while a store to a device register is on its way to
    // retirement, so that "raised" and "cleared by the program" can never
    // reach the reference model in the wrong order.
    wire [31:0] dev_wnew = (dev_rdata & ~d_wmask) | (dbus_req_wdata & d_wmask);
    wire        dev_wr   = d_fire && d_dev && dbus_req_wstrb != 4'd0;
    reg  [2:0]  dev_wr_out;         // device stores accepted but not yet retired
    reg  [2:0]  raised;             // requests raised by the generator last cycle
    wire        irq_on   = irq_seed != 32'd0;
    wire        gen_fire = irq_on && irq_lfsr[5:0] == 6'd0 && dev_wr_out == 3'd0 && !dev_wr;
    wire [2:0]  gen_mask = (irq_lfsr[9:8] == 2'd0) ? 3'b001 :      // software
                           (irq_lfsr[9:8] == 2'd1) ? 3'b010 :      // timer
                           (irq_lfsr[9:8] == 2'd2) ? 3'b100 : 3'b111;

    function is_dev_word;
        input [31:0] a;
        is_dev_word = a == MSIP_ADDR     || a == EXTIRQ_ADDR ||
                      a == MTIMECMP_ADDR || a == MTIMECMP_ADDR + 32'd4 ||
                      a == MTIME_ADDR    || a == MTIME_ADDR + 32'd4;
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            msip       <= 1'b0;
            extirq     <= 1'b0;
            mtimecmp   <= 64'hffff_ffff_ffff_ffff;
            mtime      <= 64'd0;
            irq_lfsr   <= irq_seed ^ 32'h0bad_cafe;
            raised     <= 3'd0;
        end else begin
            irq_lfsr <= {irq_lfsr[30:0], irq_lfsr[31] ^ irq_lfsr[21] ^ irq_lfsr[1] ^ irq_lfsr[0]} ^
                        {31'd0, irq_lfsr == 32'd0};
            mtime    <= mtime + 64'd1;
            if (dev_wr) begin
                case (dbus_req_addr)
                    MSIP_ADDR:             msip            <= dev_wnew[0];
                    EXTIRQ_ADDR:           extirq          <= dev_wnew[0];
                    MTIMECMP_ADDR:         mtimecmp[31:0]  <= dev_wnew;
                    MTIMECMP_ADDR + 32'd4: mtimecmp[63:32] <= dev_wnew;
                    MTIME_ADDR:            mtime[31:0]     <= dev_wnew;
                    default:               mtime[63:32]    <= dev_wnew;
                endcase
            end
            raised <= gen_fire ? gen_mask : 3'd0;
            if (gen_fire) begin
                if (gen_mask[0]) msip     <= 1'b1;
                if (gen_mask[1]) mtimecmp <= 64'd0;
                if (gen_mask[2]) extirq   <= 1'b1;
            end
        end
    end

    // An interrupt may only be taken while its request is there. The request
    // cannot have gone away between the decision and retirement: only a
    // store can remove it, and no store gets past an instruction that traps.
    wire irq_retire  = rvfi_valid && rvfi_trap && rvfi_cause[31];
    // (The requests of the three supervisor interrupts are bits of the
    // core's own mip register, set and cleared by CSR writes.)
    wire irq_line_ok = (rvfi_cause[30:0] == 31'd3  && msip) ||
                       (rvfi_cause[30:0] == 31'd7  && mtip) ||
                       (rvfi_cause[30:0] == 31'd11 && extirq) ||
                       ((SUPERVISOR != 0) && ((rvfi_cause[30:0] == 31'd1 && dut.csr.mip_ssip) ||
                                              (rvfi_cause[30:0] == 31'd5 && dut.csr.mip_stip) ||
                                              (rvfi_cause[30:0] == 31'd9 && dut.csr.mip_seip)));

    // --------------------------------------- accesses must match retirement
    // Every data-bus request the core makes is remembered here and checked
    // off when its instruction retires. This catches side effects from
    // instructions that never retire (wrong path, or trapping).
    // The retire port gives the byte address and a mask of the bytes used;
    // on the bus that is one request, or two when the bytes span two words.
    //
    // The out-of-order core (OOO) marks the reads it makes speculatively
    // (dut.dbus_req_spec) and the loads that retire having been done that
    // way or from an older store's data (dut.wb_spec). Those reads are
    // not queued and those loads take nothing from the queue. What is
    // still required of that core: every write, and every read that is
    // not marked, belongs to a retiring instruction, in order, as above;
    // and a marked read is a read of RAM (it may not touch a device).
    //
    // And it has a store buffer: a store may retire first and be written
    // afterwards (dut.wb_sb marks such a store as it retires, and
    // dut.dbus_req_sb its write). For those the order is turned round,
    // further down: every one of them must be followed by exactly its
    // write, in the order they retired, and until that write has been
    // accepted the core may put nothing else on the data bus.
    wire spec_req, spec_ret, sb_req, sb_ret;
`ifdef TB_OOO
    assign spec_req = dut.dbus_req_spec;
    assign spec_ret = dut.wb_spec;
    assign sb_req   = dut.dbus_req_sb;
    assign sb_ret   = rvfi_valid && dut.wb_sb;
`else
    assign spec_req = 1'b0;
    assign spec_ret = 1'b0;
    assign sb_req   = 1'b0;
    assign sb_ret   = 1'b0;
`endif
    wire spec_bad = d_fire && spec_req && (dbus_req_wstrb != 4'd0 || dbus_req_addr[31:28] != RAM_BASE[31:28]);
    reg [36:0] q [0:7];             // {write, wstrb, addr}
    reg [2:0]  q_wr, q_rd;
    reg        last_refused;        // the newest request in the queue got a bus error
    wire [36:0] q_head  = q[q_rd];
    wire [36:0] q_next  = q[q_rd + 3'd1];
    wire [36:0] q_last  = q[q_wr - 3'd1];
    wire [2:0]  q_count = q_wr - q_rd;
    wire        q_empty = q_wr == q_rd;
    wire        ret_wr  = rvfi_mem_wmask != 4'd0;
    wire        ret_mem = rvfi_valid && !rvfi_trap && (rvfi_mem_rmask != 4'd0 || ret_wr) && !spec_ret && !sb_ret;
    wire [7:0]  ret_lanes = {4'd0, rvfi_mem_rmask | rvfi_mem_wmask} << rvfi_mem_addr[1:0];
    wire        ret_split = ret_lanes[7:4] != 4'd0;
    // The words the requests were for. Without paging: the word of the
    // address and the one after it. With paging (SUPERVISOR) the bus sees
    // physical addresses, the two halves of an access may lie in different
    // pages, and the core reports the physical words it asked for; the
    // address they were translated from is checked against the reference
    // model by the trace, and the data by what the RAM returns.
    wire [31:0] ret_word  = (SUPERVISOR != 0) ? {rvfi_mem_pword1, 2'b00} : {rvfi_mem_addr[31:2], 2'b00};
    wire [31:0] ret_word2 = (SUPERVISOR != 0) ? {rvfi_mem_pword2, 2'b00} : ret_word + 32'd4;
    // An AMO (it both reads and writes, always one aligned word) is a read
    // request followed by a write request for the same word.
    wire        ret_amo = rvfi_mem_rmask != 4'd0 && ret_wr;
    wire        ret_two = ret_split || ret_amo;
    wire        ret_ok  = ret_amo ?
                          (q_count >= 3'd2 && !ret_split &&
                           q_head == {1'b0, 4'd0, ret_word} &&
                           q_next == {1'b1, ret_lanes[3:0], ret_word}) :
                          (q_count >= (ret_split ? 3'd2 : 3'd1) &&
                           q_head == {ret_wr, ret_wr ? ret_lanes[3:0] : 4'd0, ret_word} &&
                           (!ret_split ||
                            q_next == {ret_wr, ret_wr ? ret_lanes[7:4] : 4'd0, ret_word2}));

    // When a trap retires nothing may be left in the queue, except that an
    // access fault has exactly its own (refused) request there.
    // (With paging a page fault in the second half of a split access leaves
    // the first half's request behind in the same way.)
    wire        trap_acc  = rvfi_cause == 32'd5 || rvfi_cause == 32'd7 ||
                            ((SUPERVISOR != 0) && (rvfi_cause == 32'd13 || rvfi_cause == 32'd15));
    wire [2:0]  ret_dev   = (ret_mem && ret_wr && is_dev_word(ret_word) ? 3'd1 : 3'd0) +
                            (ret_mem && ret_wr && ret_split && is_dev_word(ret_word2) ? 3'd1 : 3'd0);
    // (q_wr is sampled before a request accepted in this very cycle is added.)
    // (One request, or two if the second half of a split access failed.)
    // (Or the access was refused by PMP inside the core and never requested:
    // then the queue holds nothing, or the first half of a split access
    // whose second half was refused, and no request has been answered with
    // an error.)
    wire [31:0] tval_word = {rvfi_tval[31:2], 2'b00};
    // With paging the queue holds physical addresses and mtval a virtual
    // one: the request left behind is compared with the physical word the
    // core says it asked for last (the refused one; or the first half), and
    // a first half must be followed by a fault at the start of the next
    // word.
    wire        trap_q_ok = !trap_acc    ? q_empty :
                            (SUPERVISOR != 0) ? (
                            (!q_empty && last_refused) ?
                                           ((q_count == 3'd1 || q_count == 3'd2) && q_last[31:0] == {rvfi_mem_pword2, 2'b00})
                                         : (q_empty || (q_count == 3'd1 && q_last[31:0] == {rvfi_mem_pword1, 2'b00} &&
                                                        rvfi_tval[1:0] == 2'b00))) :
                            (!q_empty && last_refused) ?
                                           ((q_count == 3'd1 || q_count == 3'd2) && q_last[31:0] == tval_word)
                                         : (q_empty || (q_count == 3'd1 && q_last[31:0] + 32'd4 == tval_word));

    always @(posedge clk) begin
        if (rst) begin
            q_wr <= 3'd0;
            q_rd <= 3'd0;
            last_refused <= 1'b0;
            dev_wr_out <= 3'd0;
        end else begin
            if (rvfi_valid && rvfi_trap && trap_acc)
                dev_wr_out <= 3'd0;
            else
                dev_wr_out <= dev_wr_out + {2'd0, dev_wr} - ret_dev;
            // (The page-table walker's reads belong to no instruction.)
            if (d_fire && !dbus_req_ptw && !spec_req && !sb_req) begin
                q[q_wr] <= {dbus_req_wstrb != 4'd0, dbus_req_wstrb, dbus_req_addr};
                q_wr    <= q_wr + 3'd1;
                last_refused <= !d_ok;
            end
            // A retired access leaves the queue; so do the requests of an
            // access that ended in an access fault.
            if (ret_mem)
                q_rd <= q_rd + (ret_two ? 3'd2 : 3'd1);
            else if (rvfi_valid && rvfi_trap && trap_acc)
                q_rd <= q_wr;
        end
    end

    // ------------------------------------ stores written after they retire
    // (The out-of-order core's store buffer, above.) What such a store
    // owes the bus: its word, its lanes, its data in those lanes.
    //
    // Since the second store a cycle (docs/OOO.md) one more such store
    // may retire in the same cycle, behind the first instruction, on
    // dut.wbx_* (xs_ret; xs_owed: what it owes, after the first one's).
    wire        xs_ret, xs_bad;
    wire [67:0] xs_owed;
    reg  [67:0] sq [0:31];
    reg  [4:0]  sq_wr, sq_rd;
    wire        sq_empty = sq_wr == sq_rd;
    wire [31:0] sb_lane_bits = {{8{ret_lanes[3]}}, {8{ret_lanes[2]}}, {8{ret_lanes[1]}}, {8{ret_lanes[0]}}};
    wire [67:0] sb_owed  = {ret_lanes[3:0], ret_word, (rvfi_mem_wdata << {rvfi_mem_addr[1:0], 3'b000}) & sb_lane_bits};
    // (A write may be on the bus in the very cycle its store shows at
    // the retire port, which is a cycle after it retired.)
    wire [67:0] sq_front = !sq_empty ? sq[sq_rd] : sb_ret ? sb_owed : xs_owed;
    wire        sq_any   = !sq_empty || sb_ret || xs_ret;
    wire [31:0] sb_bus_bits = {{8{dbus_req_wstrb[3]}}, {8{dbus_req_wstrb[2]}}, {8{dbus_req_wstrb[1]}}, {8{dbus_req_wstrb[0]}}};
    wire        sb_fire  = d_fire && sb_req;
    // Its write is not the one that is owed next, or none is owed; or it
    // is not a plain store of one word of memory.
    wire        sb_bad   = (sb_fire && (!sq_any || sq_front != {dbus_req_wstrb, dbus_req_addr, dbus_req_wdata & sb_bus_bits})) ||
                           (sb_ret && (rvfi_trap || !ret_wr || rvfi_mem_rmask != 4'd0 || ret_split || is_dev_word(ret_word))) ||
                           xs_bad;
    // Something else is put on the bus while a write is owed. (Not: is
    // accepted. A request that was offered before the store retired, and
    // has not been accepted since, must stay as it is.)
    reg         sq_held;
    wire        sb_passed = dbus_req_valid && !sq_held && !sb_req && sq_any;
    always @(posedge clk) begin
        sq_held <= !rst && dbus_req_valid && !dbus_req_ready;
        if (rst) begin
            sq_wr <= 5'd0;
            sq_rd <= 5'd0;
        end else begin
            // (In the order they retired: the first instruction's, then
            // the one behind it.)
            if (sb_ret)
                sq[sq_wr] <= sb_owed;
            if (xs_ret)
                sq[sq_wr + {4'd0, sb_ret}] <= xs_owed;
            sq_wr <= sq_wr + {4'd0, sb_ret} + {4'd0, xs_ret};
            if (sb_fire)
                sq_rd <= sq_rd + 5'd1;
        end
    end

    // ----------------------------------------- protocol: one outstanding
    // The core must not offer a request while it still waits for a response
    // (docs/ARCHITECTURE.md, rule 3). This RAM model would simply not accept
    // it, but a slave that can queue requests would.
    wire i_overlap = ibus_req_valid && i_busy && !ibus_rsp_valid;
    wire d_overlap = dbus_req_valid && d_busy && !dbus_rsp_valid;

    // -------------------------------------------- the memory model's latency
    // The out-of-order core can be built with a model of a slower memory
    // inside it (rtl_ooo/ooo_memlat.v, parameter MEM_LAT): every answer
    // reaches the core that many cycles after this RAM gave it. Checked
    // here: what the core is given as an answer on each bus (dut.il_rsp_*,
    // dut.dl_rsp_*) is, in every cycle, what this RAM gave that many
    // cycles before. Otherwise every figure measured on such a build
    // would be quoted with a latency it did not have.
    wire early_req;
`ifdef TB_OOO
    reg  [33:0] i_hist [0:63];          // {valid, err, rdata}, i cycles ago at [i-1]
    reg  [33:0] d_hist [0:63];
    integer     hk;
    always @(posedge clk) begin
        for (hk = 63; hk > 0; hk = hk - 1) begin
            i_hist[hk] <= rst ? 34'd0 : i_hist[hk-1];
            d_hist[hk] <= rst ? 34'd0 : d_hist[hk-1];
        end
        i_hist[0] <= rst ? 34'd0 : {ibus_rsp_valid, ibus_rsp_err, ibus_rsp_rdata};
        d_hist[0] <= rst ? 34'd0 : {dbus_rsp_valid, dbus_rsp_err, dbus_rsp_rdata};
    end
    wire [33:0] i_due = (dut.MEM_LAT == 0) ? {ibus_rsp_valid, ibus_rsp_err, ibus_rsp_rdata} : i_hist[(dut.MEM_LAT - 1) & 63];
    wire [33:0] d_due = (dut.MEM_LAT == 0) ? {dbus_rsp_valid, dbus_rsp_err, dbus_rsp_rdata} : d_hist[(dut.MEM_LAT - 1) & 63];
    assign early_req = dut.il_rsp_valid != i_due[33] || dut.dl_rsp_valid != d_due[33] ||
                       (i_due[33] && {dut.il_rsp_err, dut.il_rsp_rdata} != i_due[32:0]) ||
                       (d_due[33] && {dut.dl_rsp_err, dut.dl_rsp_rdata} != d_due[32:0]);
`else
    assign early_req = 1'b0;
`endif

    // ------------------------------------------------ protocol: stability
    // A data-bus request that was offered but not accepted must be offered
    // again, unchanged, in the next cycle (docs/ARCHITECTURE.md, rule 5).
    reg        d_held;
    reg [67:0] d_held_req;
    wire       d_changed = d_held && (!dbus_req_valid ||
                           d_held_req != {dbus_req_wstrb, dbus_req_wdata, dbus_req_addr});
    always @(posedge clk) begin
        d_held     <= !rst && dbus_req_valid && !dbus_req_ready;
        d_held_req <= {dbus_req_wstrb, dbus_req_wdata, dbus_req_addr};
    end

    // ------------------------------------------- operands: what was read
    // The values an instruction reports for its source registers must be
    // the values last retired into those registers. This looks at every
    // instruction from the side the trace does not show: a wrong operand
    // usually shows as a wrong result too, but not always at once (a
    // branch that happens to go the same way, a store whose data is never
    // read back). `shadow` is filled from retired writes only; a register
    // counts once it has been written.
    //
    // The out-of-order core retires several instructions in a cycle: the
    // first on the retire port, the others, which are only ever of the
    // simplest kind (no trap, no bus request at retirement, no CSR), on
    // dut.wbx_* (slot s is the instruction s behind the first). They are
    // taken in order: the trace gets a line for each, and an operand is
    // compared with what the instructions before it in the same cycle
    // wrote, if any did.
`ifdef TB_OOO
`ifndef OOO_RETIRE_W
`define OOO_RETIRE_W 4
`endif
    localparam XW = `OOO_RETIRE_W;
    wire [XW-1:0]    x_valid  = dut.wbx_valid & ~{{(XW-1){1'b0}}, 1'b1};
    wire [XW-1:0]    x_wen    = dut.wbx_wen;
    wire [XW-1:0]    x_ld     = dut.wbx_ld;
    wire [32*XW-1:0] x_pc     = dut.wbx_pc;
    wire [32*XW-1:0] x_insn   = dut.wbx_insn;
    wire [32*XW-1:0] x_npc    = dut.wbx_npc;
    wire [32*XW-1:0] x_result = dut.wbx_result;
    wire [32*XW-1:0] x_rs1v   = dut.wbx_rs1v;
    wire [32*XW-1:0] x_rs2v   = dut.wbx_rs2v;
    wire [32*XW-1:0] x_addr   = dut.wbx_addr;
    wire [32*XW-1:0] x_rdata  = dut.wbx_rdata;
    wire [5*XW-1:0]  x_rd     = dut.wbx_rd;
    wire [5*XW-1:0]  x_rs1    = dut.wbx_rs1;
    wire [5*XW-1:0]  x_rs2    = dut.wbx_rs2;
    wire [4*XW-1:0]  x_mask   = dut.wbx_mask;
    // The store among them, if there is one: its slot, and what the
    // retire port would say of it.
    wire [XW-1:0]    x_st     = dut.wbx_st & x_valid;
    reg  [3:0]       xs_slot;
    reg  [3:0]       xs_count;
    integer          xj;
    always @* begin
        xs_slot = 4'd0; xs_count = 4'd0;
        for (xj = XW - 1; xj >= 1; xj = xj - 1)
            if (x_st[xj]) begin
                xs_slot  = xj[3:0];
                xs_count = xs_count + 4'd1;
            end
    end
    wire [31:0] xs_addr  = x_addr[{xs_slot, 5'd0} +: 32];
    wire [3:0]  xs_mask  = x_mask[{xs_slot, 2'd0} +: 4];
    wire [31:0] xs_wdata = x_rs2v[{xs_slot, 5'd0} +: 32] &
                           {{8{xs_mask[3]}}, {8{xs_mask[2]}}, {8{xs_mask[1]}}, {8{xs_mask[0]}}};
    wire [7:0]  xs_lanes = {4'd0, xs_mask} << xs_addr[1:0];
    wire [31:0] xs_word  = (SUPERVISOR != 0) ? {dut.wbx_st_pword, 2'b00} : {xs_addr[31:2], 2'b00};
    wire [31:0] xs_lane_bits = {{8{xs_lanes[3]}}, {8{xs_lanes[2]}}, {8{xs_lanes[1]}}, {8{xs_lanes[0]}}};
    assign xs_ret   = xs_count != 4'd0;
    assign xs_owed  = {xs_lanes[3:0], xs_word, (xs_wdata << {xs_addr[1:0], 3'b000}) & xs_lane_bits};
    // More than one of them in a cycle, or one that is not a plain
    // store of one word of memory.
    assign xs_bad   = xs_count > 4'd1 || (xs_ret && (xs_lanes[7:4] != 4'd0 || is_dev_word(xs_word)));
    // It is the store that ends the run: nothing behind it is counted
    // or written to the trace (the reference model stops there).
    wire        xs_tohost = xs_ret && xs_addr == tohost_addr && xs_wdata != 32'd0;
`else
    localparam XW = 1;
    wire [XW-1:0]    x_valid  = 1'b0;
    assign xs_ret   = 1'b0;
    assign xs_bad   = 1'b0;
    assign xs_owed  = 68'd0;
    wire        xs_tohost = 1'b0;
    wire [3:0]  xs_slot   = 4'd0;
    wire [31:0] xs_wdata  = 32'd0;
`endif
    // How many of them in this cycle. (Nothing after the store that ends
    // the run: the reference model stops there.)
    reg  [3:0] xn;
    integer    xk;
    always @* begin
        xn = 4'd0;
        for (xk = 1; xk < XW; xk = xk + 1)
            if (x_valid[xk] && !tohost_w && !(xs_tohost && xk > {28'd0, xs_slot}))
                xn = xn + 4'd1;
    end
`ifdef TB_OOO
    // Slots are filled in order behind an instruction that retired
    // without a trap.
    reg        x_order_bad;
    always @* begin
        x_order_bad = 1'b0;
        for (xk = 1; xk < XW; xk = xk + 1)
            if (x_valid[xk] && (xk == 1 ? !(rvfi_valid && !rvfi_trap) : !x_valid[xk - 1]))
                x_order_bad = 1'b1;
    end
    // Their operands.
    reg        x_bad, x_exp_ok;
    reg [31:0] x_bad_pc, x_exp, x_v;
    reg [4:0]  x_r;
    integer    xo, xm;
`endif
    reg [31:0] shadow [1:31];
    reg [31:1] shadow_ok;
    wire rs1_bad = rvfi_valid && !rvfi_trap &&
                   (rvfi_rs1_addr == 5'd0 ? rvfi_rs1_rdata != 32'd0 :
                    (shadow_ok[rvfi_rs1_addr] && rvfi_rs1_rdata != shadow[rvfi_rs1_addr]));
    wire rs2_bad = rvfi_valid && !rvfi_trap &&
                   (rvfi_rs2_addr == 5'd0 ? rvfi_rs2_rdata != 32'd0 :
                    (shadow_ok[rvfi_rs2_addr] && rvfi_rs2_rdata != shadow[rvfi_rs2_addr]));
    always @(posedge clk) begin
        if (rst) begin
            shadow_ok <= 31'd0;
        end else begin
            if (rvfi_valid && rvfi_rd_addr != 5'd0) begin
                shadow[rvfi_rd_addr]    <= rvfi_rd_wdata;
                shadow_ok[rvfi_rd_addr] <= 1'b1;
            end
`ifdef TB_OOO
            // (In order: of two that write the same register, the later.)
            for (xk = 1; xk < XW; xk = xk + 1) begin
                if (x_valid[xk] && x_wen[xk]) begin
                    shadow[x_rd[5*xk +: 5]]    <= x_result[32*xk +: 32];
                    shadow_ok[x_rd[5*xk +: 5]] <= 1'b1;
                end
            end
`endif
        end
    end

    // An instruction that could not be fetched has no instruction word, and
    // an interrupted one has not executed: neither shows one in the trace.
    // (Cause 12: the fetch failed with a page fault.)
    wire [31:0] trace_insn = (rvfi_trap && (rvfi_cause == 32'd1 || rvfi_cause == 32'd12 || rvfi_cause[31])) ? 32'd0 : rvfi_insn;

    // ------------------------------------------------------------- results
    wire tohost_w = rvfi_valid && !rvfi_trap && rvfi_mem_wmask != 4'd0 &&
                    rvfi_mem_addr == tohost_addr && rvfi_mem_wdata != 32'd0;

    always @(posedge clk) begin
        if (!rst && !done) begin
            cycles <= cycles + 1;
            if (irqlog_fd != 0) begin
                if (irq_retire)
                    $fwrite(irqlog_fd, "T %0d\n", lines);
                if (raised[0]) $fwrite(irqlog_fd, "R %0d 0\n", lines + {63'd0, rvfi_valid} + {60'd0, xn});
                if (raised[1]) $fwrite(irqlog_fd, "R %0d 1\n", lines + {63'd0, rvfi_valid} + {60'd0, xn});
                if (raised[2]) $fwrite(irqlog_fd, "R %0d 2\n", lines + {63'd0, rvfi_valid} + {60'd0, xn});
            end
            if (rvfi_valid) begin
                lines <= lines + 1;
                if (!rvfi_trap)
                    insns <= insns + 1;
                if (trace_fd != 0)
                    $fwrite(trace_fd, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x %x %08x %08x %x %03x %08x\n",
                            rvfi_pc_rdata, trace_insn, rvfi_rd_addr, rvfi_rd_wdata,
                            rvfi_mem_addr, rvfi_mem_rmask, rvfi_mem_wmask,
                            rvfi_mem_rdata, rvfi_mem_wdata, rvfi_pc_wdata,
                            rvfi_trap, rvfi_cause, rvfi_tval,
                            rvfi_csr_wen, rvfi_csr_addr, rvfi_csr_wdata);
            end
`ifdef TB_OOO
            if (xn != 4'd0) begin
                lines <= lines + 64'd1 + {60'd0, xn};
                insns <= insns + 64'd1 + {60'd0, xn};
            end
            x_bad    = 1'b0;
            x_bad_pc = 32'd0;
            for (xk = 1; xk < XW; xk = xk + 1) begin
                if (x_valid[xk] && !tohost_w && !(xs_tohost && xk > {28'd0, xs_slot})) begin
                    if (trace_fd != 0)
                        $fwrite(trace_fd, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x %x %08x %08x %x %03x %08x\n",
                                x_pc[32*xk +: 32], x_insn[32*xk +: 32],
                                x_wen[xk] ? x_rd[5*xk +: 5] : 5'd0, x_wen[xk] ? x_result[32*xk +: 32] : 32'd0,
                                (x_ld[xk] || x_st[xk]) ? x_addr[32*xk +: 32] : 32'd0, x_ld[xk] ? x_mask[4*xk +: 4] : 4'd0,
                                x_st[xk] ? x_mask[4*xk +: 4] : 4'd0,
                                x_ld[xk] ? x_rdata[32*xk +: 32] : 32'd0, x_st[xk] ? xs_wdata : 32'd0, x_npc[32*xk +: 32],
                                1'b0, 32'd0, 32'd0, 1'b0, 12'd0, 32'd0);
                    for (xo = 0; xo < 2; xo = xo + 1) begin
                        x_r = (xo == 0) ? x_rs1[5*xk +: 5] : x_rs2[5*xk +: 5];
                        x_v = (xo == 0) ? x_rs1v[32*xk +: 32] : x_rs2v[32*xk +: 32];
                        x_exp_ok = x_r != 5'd0 && shadow_ok[x_r == 5'd0 ? 5'd1 : x_r];
                        x_exp    = shadow[x_r == 5'd0 ? 5'd1 : x_r];
                        if (rvfi_rd_addr != 5'd0 && rvfi_rd_addr == x_r) begin
                            x_exp_ok = 1'b1;
                            x_exp    = rvfi_rd_wdata;
                        end
                        for (xm = 1; xm < xk; xm = xm + 1) begin
                            if (x_wen[xm] && x_rd[5*xm +: 5] == x_r) begin
                                x_exp_ok = 1'b1;
                                x_exp    = x_result[32*xm +: 32];
                            end
                        end
                        if (x_r == 5'd0 ? x_v != 32'd0 : (x_exp_ok && x_v != x_exp)) begin
                            x_bad    = 1'b1;
                            x_bad_pc = x_pc[32*xk +: 32];
                        end
                    end
                end
            end
            if (x_bad) begin
                $display("RESULT ERROR operand reported at retirement is not the value last written to it pc=%08x cycles=%0d (not the first to retire in its cycle)",
                         x_bad_pc, cycles);
                $finish;
            end
            if (x_order_bad) begin
                $display("RESULT ERROR instructions retired in one cycle behind nothing, or behind a trap cycles=%0d", cycles);
                $finish;
            end
`endif

            if (rs1_bad || rs2_bad) begin
                $display("RESULT ERROR operand x%0d reported at retirement is not the value last written to it pc=%08x cycles=%0d",
                         rs1_bad ? rvfi_rs1_addr : rvfi_rs2_addr, rvfi_pc_rdata, cycles);
                $finish;
            end
            if (spec_bad) begin
                done <= 1;
                $display("RESULT ERROR speculative data bus request that is a write or outside RAM addr=%08x cycles=%0d",
                         dbus_req_addr, cycles);
                $finish;
            end else if (i_overlap || d_overlap) begin
                done <= 1;
                $display("RESULT ERROR %0s bus request offered while a response is outstanding cycles=%0d",
                         d_overlap ? "data" : "instruction", cycles);
                $finish;
            end else if (early_req) begin
                done <= 1;
                $display("RESULT ERROR an answer reached the core sooner or later than the memory model's latency says cycles=%0d", cycles);
                $finish;
            end else if (sb_bad) begin
                done <= 1;
                $display("RESULT ERROR a write from the store buffer is not the next retired store's, or a store went there that may not cycles=%0d", cycles);
                $finish;
            end else if (sb_passed) begin
                done <= 1;
                $display("RESULT ERROR data bus request made while a retired store has not been written addr=%08x cycles=%0d",
                         dbus_req_addr, cycles);
                $finish;
            end else if (d_changed) begin
                done <= 1;
                $display("RESULT ERROR data bus request changed before it was accepted cycles=%0d", cycles);
                $finish;
            end else if (ret_mem && !ret_ok) begin
                done <= 1;
                $display("RESULT ERROR retired memory access does not match the bus request pc=%08x cycles=%0d",
                         rvfi_pc_rdata, cycles);
                $finish;
            end else if (irq_retire && !irq_line_ok) begin
                done <= 1;
                $display("RESULT ERROR interrupt %0d taken while its request is not asserted pc=%08x cycles=%0d",
                         rvfi_cause[30:0], rvfi_pc_rdata, cycles);
                $finish;
            end else if (rvfi_valid && rvfi_trap && !trap_q_ok) begin
                done <= 1;
                $display("RESULT ERROR data bus request from an instruction that did not retire pc=%08x cycles=%0d",
                         rvfi_pc_rdata, cycles);
                $finish;
            end else if (tohost_w) begin
                done <= 1;
                if (rvfi_mem_wdata == 32'd1)
                    $display("RESULT PASS cycles=%0d insns=%0d", cycles, insns + 1);
                else
                    $display("RESULT FAIL testnum=%0d cycles=%0d insns=%0d", rvfi_mem_wdata >> 1, cycles, insns + 1);
                $finish;
            end else if (xs_tohost) begin
                // (The store that ends the run retired behind the first
                // instruction of its cycle.)
                done <= 1;
                if (xs_wdata == 32'd1)
                    $display("RESULT PASS cycles=%0d insns=%0d", cycles, insns + 1 + {60'd0, xs_slot});
                else
                    $display("RESULT FAIL testnum=%0d cycles=%0d insns=%0d", xs_wdata >> 1, cycles, insns + 1 + {60'd0, xs_slot});
                $finish;
            end else if (cycles >= max_cycles) begin
                done <= 1;
                $display("RESULT TIMEOUT cycles=%0d insns=%0d", cycles, insns);
                $finish;
            end
        end
    end
endmodule

`default_nettype wire
