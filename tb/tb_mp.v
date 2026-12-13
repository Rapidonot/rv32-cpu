// tb_mp.v - simulation top for several cores: NHARTS pipelines
// (rtl/rv32_core.v) behind rtl_mp/mp_bus.v, one RAM, per-hart interrupt
// registers, and a retire trace the reference model can follow
// (docs/MP.md; scripts/run_mp.py).
//
// Plusargs: +hex, +tohost, +max_cycles, +trace as in tb/tb_top.v, and
//   +irqlog=<file>  a line "T <n>" for every interrupt taken: it is trace
//                   line n (counted from 0) of the whole trace
//   +mix=<seed>     non-zero: in every cycle a pseudo-random set of cores
//                   is kept off the data bus, so that the order in which
//                   the cores' accesses are served differs from seed to
//                   seed
//
// Memory: every core has its own instruction port; the data bus is the
// shared one. Both answer in the cycle after the request, always: the
// trace below relies on it. Devices, word access:
//   0x0200_0000 + 4*h   msip of hart h
//   0x0200_4000 + 8*h   mtimecmp of hart h (resets to all ones)
//   0x0200_bff8         mtime, counts clock cycles
//   0x0300_0000 + 4*h   external interrupt request of hart h
// Every other address outside RAM answers with a bus error.
//
// The trace. One line per retired (or trapped) instruction, in the format
// of tb/tb_top.v with the hart's number in front, written in the cycle the
// instruction leaves the core; lines of one cycle are in the order of the
// harts' numbers. The reference model (+harts, +order=<this trace>) makes
// its steps in the order of the lines and must arrive at the same lines.
// That is a fair demand because the order of the lines is the order of the
// accesses: the bus accepts one request a cycle, the answer comes in the
// next, the instruction commits on the answer and retires a cycle later,
// so an access accepted in cycle g is a line of cycle g + 2 whichever core
// made it, and an SC that fails is decided, with the lock held, two cycles
// before its line. What this does not cover: an access that spans two
// words is two requests that another core's access can fall between, and
// the model makes it in one step, so programs here keep shared data
// aligned.
//
// The run ends when a store to tohost retires, on any hart: RESULT PASS,
// or RESULT FAIL testnum=<n>; or with RESULT TIMEOUT.
`default_nettype none

module tb_mp (
    input wire clk,
    input wire rst
);
    parameter        NHARTS    = 2;
    parameter [31:0] RAM_BASE  = 32'h8000_0000;
    parameter        RAM_WORDS = 1 << 18;          // 1 MiB
    reg [31:0] mem [0:RAM_WORDS-1];

    wire [NHARTS-1:0]    c_req_valid, c_req_ready, c_rsp_valid, c_rsp_err;
    wire [32*NHARTS-1:0] c_req_addr, c_req_wdata, c_rsp_rdata;
    wire [4*NHARTS-1:0]  c_req_wstrb;
    wire [NHARTS-1:0]    c_lock_req, c_lock_grant, c_snoop_valid;
    wire [30*NHARTS-1:0] c_snoop_word;

    wire [NHARTS-1:0]    r_valid, r_trap, r_csr_wen;
    wire [32*NHARTS-1:0] r_cause, r_tval, r_csr_wdata, r_insn, r_pc, r_npc, r_rd_wdata;
    wire [32*NHARTS-1:0] r_mem_addr, r_mem_rdata, r_mem_wdata;
    wire [12*NHARTS-1:0] r_csr_addr;
    wire [5*NHARTS-1:0]  r_rd_addr;
    wire [4*NHARTS-1:0]  r_mem_rmask, r_mem_wmask;

    reg  [NHARTS-1:0]    msip, extirq;
    reg  [63:0]          mtimecmp [0:NHARTS-1];
    reg  [63:0]          mtime;
    wire [NHARTS-1:0]    mtip;
    wire [NHARTS-1:0]    d_changed;

    genvar g;
    generate
        for (g = 0; g < NHARTS; g = g + 1) begin : hart
            // The instruction port: an answer in the next cycle, always.
            wire        i_req_valid;
            wire [31:0] i_req_addr;
            reg         i_rsp_valid, i_rsp_err;
            reg  [31:0] i_rsp_rdata;
            wire [31:0] i_off = i_req_addr - RAM_BASE;
            wire        i_ok  = i_off < (RAM_WORDS * 4);
            always @(posedge clk) begin
                i_rsp_valid <= !rst && i_req_valid;
                i_rsp_err   <= !i_ok;
                i_rsp_rdata <= i_ok ? mem[i_off[19:2]] : 32'h0000_0013;
            end
            assign mtip[g] = mtime >= mtimecmp[g];

            // A request that was not accepted must be there, unchanged, in
            // the next cycle (the bus protocol's rule; a core that took a
            // request back would get away with it on this bus).
            reg         d_held;
            reg  [67:0] d_held_req;
            wire [67:0] d_req_now = {c_req_wstrb[4*g +: 4], c_req_wdata[32*g +: 32], c_req_addr[32*g +: 32]};
            assign d_changed[g] = d_held && (!c_req_valid[g] || d_held_req != d_req_now);
            always @(posedge clk) begin
                d_held     <= !rst && c_req_valid[g] && !c_req_ready[g];
                d_held_req <= d_req_now;
            end

            /* verilator lint_off PINCONNECTEMPTY */
            rv32_core #(.RESET_PC(RAM_BASE), .HARTID(g)) core (
                .clk            (clk),
                .rst            (rst),
                .ibus_req_valid (i_req_valid),
                .ibus_req_ready (1'b1),
                .ibus_req_addr  (i_req_addr),
                .ibus_rsp_valid (i_rsp_valid),
                .ibus_rsp_err   (i_rsp_valid ? i_rsp_err : 1'b1),
                .ibus_rsp_rdata (i_rsp_valid ? i_rsp_rdata : 32'hffff_ffff),
                .dbus_req_valid (c_req_valid[g]),
                .dbus_req_ready (c_req_ready[g]),
                .dbus_req_addr  (c_req_addr[32*g +: 32]),
                .dbus_req_wdata (c_req_wdata[32*g +: 32]),
                .dbus_req_wstrb (c_req_wstrb[4*g +: 4]),
                .dbus_rsp_valid (c_rsp_valid[g]),
                .dbus_rsp_err   (c_rsp_err[g]),
                .dbus_rsp_rdata (c_rsp_rdata[32*g +: 32]),
                .dbus_req_ptw   (),
                .mp_lock_req    (c_lock_req[g]),
                .mp_lock_grant  (c_lock_grant[g]),
                .mp_snoop_valid (c_snoop_valid[g]),
                .mp_snoop_word  (c_snoop_word[30*g +: 30]),
                .irq_software   (msip[g]),
                .irq_timer      (mtip[g]),
                .irq_external   (extirq[g]),
                .rvfi_valid     (r_valid[g]),
                .rvfi_trap      (r_trap[g]),
                .rvfi_cause     (r_cause[32*g +: 32]),
                .rvfi_tval      (r_tval[32*g +: 32]),
                .rvfi_csr_wen   (r_csr_wen[g]),
                .rvfi_csr_addr  (r_csr_addr[12*g +: 12]),
                .rvfi_csr_wdata (r_csr_wdata[32*g +: 32]),
                .rvfi_insn      (r_insn[32*g +: 32]),
                .rvfi_pc_rdata  (r_pc[32*g +: 32]),
                .rvfi_pc_wdata  (r_npc[32*g +: 32]),
                .rvfi_rs1_addr  (),
                .rvfi_rs2_addr  (),
                .rvfi_rs1_rdata (),
                .rvfi_rs2_rdata (),
                .rvfi_rd_addr   (r_rd_addr[5*g +: 5]),
                .rvfi_rd_wdata  (r_rd_wdata[32*g +: 32]),
                .rvfi_mem_addr  (r_mem_addr[32*g +: 32]),
                .rvfi_mem_rmask (r_mem_rmask[4*g +: 4]),
                .rvfi_mem_wmask (r_mem_wmask[4*g +: 4]),
                .rvfi_mem_rdata (r_mem_rdata[32*g +: 32]),
                .rvfi_mem_wdata (r_mem_wdata[32*g +: 32]),
                .rvfi_mem_pword1 (),
                .rvfi_mem_pword2 ()
            );
            /* verilator lint_on PINCONNECTEMPTY */
        end
    endgenerate

    // ------------------------------------------------------------ plusargs
    reg [8191:0] hex_file, trace_file, irqlog_file;
    reg [31:0]   tohost_addr, mix_seed, lfsr;
    reg [63:0]   max_cycles, cycles, lines;
    integer      trace_fd, irqlog_fd, i;
    reg          done;

    initial begin
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("RESULT ERROR missing +hex=<file>");
            $finish;
        end
        if (!$value$plusargs("tohost=%h", tohost_addr)) tohost_addr = 32'hffff_ffff;
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd2000000;
        if (!$value$plusargs("mix=%d", mix_seed)) mix_seed = 32'd0;
        for (i = 0; i < RAM_WORDS; i = i + 1)
            mem[i] = 32'd0;
        $readmemh(hex_file, mem);
        cycles = 0;
        lines  = 0;
        done   = 0;
        trace_fd = 0;
        if ($value$plusargs("trace=%s", trace_file)) begin
            trace_fd = $fopen(trace_file, "w");
            if (trace_fd == 0) begin
                $display("RESULT ERROR cannot open trace file");
                $finish;
            end
        end
        irqlog_fd = 0;
        if ($value$plusargs("irqlog=%s", irqlog_file)) begin
            irqlog_fd = $fopen(irqlog_file, "w");
            if (irqlog_fd == 0) begin
                $display("RESULT ERROR cannot open interrupt log");
                $finish;
            end
        end
    end

    // ------------------------------------------------------------ the bus
    // Which cores may be served in this cycle: all of them, or with +mix a
    // pseudo-random set (an explicit LFSR, the same on every simulator).
    always @(posedge clk) begin
        if (rst)
            lfsr <= mix_seed ^ 32'h1234_5678;
        else
            lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]} ^ {31'd0, lfsr == 32'd0};
    end
    wire [7:0]        mix_bits = lfsr[12:5] | lfsr[27:20];      // each core: 3 cycles in 4
    wire [NHARTS-1:0] mask = (mix_seed == 32'd0) ? {NHARTS{1'b1}} : mix_bits[NHARTS-1:0];

    wire        m_req_valid;
    wire [31:0] m_req_addr, m_req_wdata;
    wire [3:0]  m_req_wstrb;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [NHARTS-1:0] m_req_core;   // the trace says whose access it was
    /* verilator lint_on UNUSEDSIGNAL */
    reg         m_rsp_valid, d_err;
    reg  [31:0] d_data;

    mp_bus #(.N(NHARTS)) bus (
        .clk(clk), .rst(rst),
        .c_req_valid(c_req_valid), .c_req_ready(c_req_ready), .c_req_addr(c_req_addr),
        .c_req_wdata(c_req_wdata), .c_req_wstrb(c_req_wstrb),
        .c_rsp_valid(c_rsp_valid), .c_rsp_err(c_rsp_err), .c_rsp_rdata(c_rsp_rdata),
        .c_lock_req(c_lock_req), .c_lock_grant(c_lock_grant),
        .c_snoop_valid(c_snoop_valid), .c_snoop_word(c_snoop_word),
        .mask(mask),
        .m_req_valid(m_req_valid), .m_req_ready(1'b1), .m_req_addr(m_req_addr),
        .m_req_wdata(m_req_wdata), .m_req_wstrb(m_req_wstrb), .m_req_core(m_req_core),
        .m_rsp_valid(m_rsp_valid), .m_rsp_err(m_rsp_valid ? d_err : 1'b1),
        .m_rsp_rdata(m_rsp_valid ? d_data : 32'hbad0_bad0)
    );

    localparam [31:0] MSIP_ADDR = 32'h0200_0000, MTIMECMP_ADDR = 32'h0200_4000,
                      MTIME_ADDR = 32'h0200_bff8, EXTIRQ_ADDR  = 32'h0300_0000;
    wire [31:0] d_off     = m_req_addr - RAM_BASE;
    wire        d_ram     = d_off < (RAM_WORDS * 4);
    wire [31:0] msip_i    = (m_req_addr - MSIP_ADDR) >> 2;
    wire [31:0] cmp_i     = (m_req_addr - MTIMECMP_ADDR) >> 3;
    wire [31:0] ext_i     = (m_req_addr - EXTIRQ_ADDR) >> 2;
    wire        d_msip    = msip_i < NHARTS;
    wire        d_cmp     = cmp_i < NHARTS;
    wire        d_ext     = ext_i < NHARTS;
    wire        d_mtime   = m_req_addr == MTIME_ADDR || m_req_addr == MTIME_ADDR + 32'd4;
    wire        d_ok      = d_ram || d_msip || d_cmp || d_ext || d_mtime;
    wire [63:0] cmp_now   = mtimecmp[d_cmp ? cmp_i[2:0] : 3'd0];
    wire [31:0] dev_rdata = d_msip  ? {31'd0, msip[msip_i[2:0]]} :
                            d_ext   ? {31'd0, extirq[ext_i[2:0]]} :
                            d_cmp   ? (m_req_addr[2] ? cmp_now[63:32] : cmp_now[31:0]) :
                                      (m_req_addr[2] ? mtime[63:32] : mtime[31:0]);
    wire [31:0] d_wmask   = {{8{m_req_wstrb[3]}}, {8{m_req_wstrb[2]}},
                             {8{m_req_wstrb[1]}}, {8{m_req_wstrb[0]}}};
    wire [31:0] dev_wnew  = (dev_rdata & ~d_wmask) | (m_req_wdata & d_wmask);
    wire        d_write   = m_req_valid && m_req_wstrb != 4'd0;

    always @(posedge clk) begin
        if (rst) begin
            m_rsp_valid <= 1'b0;
            msip        <= {NHARTS{1'b0}};
            extirq      <= {NHARTS{1'b0}};
            mtime       <= 64'd0;
            for (i = 0; i < NHARTS; i = i + 1)
                mtimecmp[i] <= 64'hffff_ffff_ffff_ffff;
        end else begin
            m_rsp_valid <= m_req_valid;
            d_err       <= !d_ok;
            d_data      <= d_ram ? mem[d_off[19:2]] : d_ok ? dev_rdata : 32'hdead_beef;
            mtime       <= mtime + 64'd1;
            if (d_write && d_ram)
                mem[d_off[19:2]] <= (mem[d_off[19:2]] & ~d_wmask) | (m_req_wdata & d_wmask);
            if (d_write && d_msip) msip[msip_i[2:0]]  <= dev_wnew[0];
            if (d_write && d_ext)  extirq[ext_i[2:0]] <= dev_wnew[0];
            if (d_write && d_cmp) begin
                if (m_req_addr[2]) mtimecmp[cmp_i[2:0]][63:32] <= dev_wnew;
                else               mtimecmp[cmp_i[2:0]][31:0]  <= dev_wnew;
            end
            if (d_write && d_mtime) begin
                if (m_req_addr[2]) mtime[63:32] <= dev_wnew;
                else               mtime[31:0]  <= dev_wnew;
            end
        end
    end

    // ---------------------------------------------------------- the trace
    integer      h;
    reg [63:0]   n;             // lines written, with those of this cycle so far
    reg          stop;
    reg [31:0]   t_cause, t_insn, t_wdata;
    always @(posedge clk) begin
        if (!rst && !done) begin
            cycles <= cycles + 1;
            n    = lines;
            stop = 1'b0;
            if (d_changed != {NHARTS{1'b0}}) begin
                stop = 1'b1;
                done <= 1'b1;
                $display("RESULT ERROR data bus request changed before it was accepted cycles=%0d", cycles);
                $finish;
            end
            for (h = 0; h < NHARTS; h = h + 1) begin
                if (r_valid[h] && !stop) begin
                    t_cause = r_cause[32*h +: 32];
                    t_insn  = (r_trap[h] && (t_cause == 32'd1 || t_cause == 32'd12 || t_cause[31])) ?
                              32'd0 : r_insn[32*h +: 32];
                    t_wdata = r_mem_wdata[32*h +: 32];
                    if (irqlog_fd != 0 && r_trap[h] && t_cause[31])
                        $fwrite(irqlog_fd, "T %0d\n", n);
                    if (trace_fd != 0)
                        $fwrite(trace_fd, "%0d %08x %08x %02x %08x %08x %x %x %08x %08x %08x %x %08x %08x %x %03x %08x\n",
                                h, r_pc[32*h +: 32], t_insn, r_rd_addr[5*h +: 5], r_rd_wdata[32*h +: 32],
                                r_mem_addr[32*h +: 32], r_mem_rmask[4*h +: 4], r_mem_wmask[4*h +: 4],
                                r_mem_rdata[32*h +: 32], t_wdata, r_npc[32*h +: 32],
                                r_trap[h], t_cause, r_tval[32*h +: 32],
                                r_csr_wen[h], r_csr_addr[12*h +: 12], r_csr_wdata[32*h +: 32]);
                    n = n + 64'd1;
                    if (!r_trap[h] && r_mem_wmask[4*h +: 4] != 4'd0 &&
                        r_mem_addr[32*h +: 32] == tohost_addr && t_wdata != 32'd0) begin
                        stop = 1'b1;
                        done <= 1'b1;
                        if (t_wdata == 32'd1)
                            $display("RESULT PASS cycles=%0d lines=%0d", cycles, n);
                        else
                            $display("RESULT FAIL testnum=%0d cycles=%0d lines=%0d", t_wdata >> 1, cycles, n);
                        $finish;
                    end
                end
            end
            lines <= n;
            if (!stop && cycles >= max_cycles) begin
                done <= 1'b1;
                $display("RESULT TIMEOUT cycles=%0d lines=%0d", cycles, n);
                $finish;
            end
        end
    end
endmodule
