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
//
// Exactly one line starting with "RESULT " is printed before $finish. All
// results are decided when an instruction retires, so everything older has
// been traced and nothing younger counts.
`default_nettype none

module tb_top (
    input wire clk,
    input wire rst
);
    parameter [31:0] RAM_BASE  = 32'h8000_0000;
    parameter        RAM_WORDS = 1 << 18;          // 1 MiB

    reg [31:0] mem [0:RAM_WORDS-1];

    wire        ibus_req_valid, ibus_req_ready, ibus_rsp_valid, ibus_rsp_err;
    wire [31:0] ibus_req_addr, ibus_rsp_rdata;
    wire        dbus_req_valid, dbus_req_ready, dbus_rsp_valid, dbus_rsp_err;
    wire [31:0] dbus_req_addr, dbus_req_wdata, dbus_rsp_rdata;
    wire [3:0]  dbus_req_wstrb;
    wire        trap;

    wire        rvfi_valid, rvfi_trap;
    wire [3:0]  rvfi_cause;
    wire [31:0] rvfi_tval;
    wire [31:0] rvfi_insn, rvfi_pc_rdata, rvfi_pc_wdata, rvfi_rd_wdata;
    wire [31:0] rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
    wire [4:0]  rvfi_rd_addr;
    wire [3:0]  rvfi_mem_rmask, rvfi_mem_wmask;

    rv32_core #(.RESET_PC(RAM_BASE)) dut (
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
        .trap           (trap),
        .rvfi_valid     (rvfi_valid),
        .rvfi_trap      (rvfi_trap),
        .rvfi_cause     (rvfi_cause),
        .rvfi_tval      (rvfi_tval),
        .rvfi_insn      (rvfi_insn),
        .rvfi_pc_rdata  (rvfi_pc_rdata),
        .rvfi_pc_wdata  (rvfi_pc_wdata),
        .rvfi_rd_addr   (rvfi_rd_addr),
        .rvfi_rd_wdata  (rvfi_rd_wdata),
        .rvfi_mem_addr  (rvfi_mem_addr),
        .rvfi_mem_rmask (rvfi_mem_rmask),
        .rvfi_mem_wmask (rvfi_mem_wmask),
        .rvfi_mem_rdata (rvfi_mem_rdata),
        .rvfi_mem_wdata (rvfi_mem_wdata)
    );

    // ------------------------------------------------------------ plusargs
    reg [1023:0] hex_file;
    reg [31:0]   tohost_addr;
    reg [63:0]   max_cycles;
    reg [63:0]   cycles;
    reg [63:0]   insns;
    reg          done;
    reg [1023:0] trace_file;
    integer      trace_fd;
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
        $readmemh(hex_file, mem);
        cycles = 0;
        insns  = 0;
        done   = 0;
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
    wire        d_ok  = d_off < (RAM_WORDS * 4);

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
                d_data <= d_ok ? mem[d_off[19:2]] : 32'hdead_beef;
                if (d_ok && dbus_req_wstrb != 4'd0)
                    mem[d_off[19:2]] <= (mem[d_off[19:2]] & ~d_wmask) | (dbus_req_wdata & d_wmask);
            end else if (dbus_rsp_valid) begin
                d_busy <= 1'b0;
            end else if (d_busy) begin
                d_cnt  <= d_cnt - 2'd1;
            end
        end
    end

    // --------------------------------------- accesses must match retirement
    // Every data-bus request the core makes is remembered here and checked
    // off when its instruction retires. This catches side effects from
    // instructions that never retire (wrong path, or trapping).
    reg [36:0] q [0:7];             // {write, wstrb, addr}
    reg [2:0]  q_wr, q_rd;
    wire [36:0] q_head = q[q_rd];
    wire        q_empty = q_wr == q_rd;
    wire        ret_mem = rvfi_valid && !rvfi_trap && (rvfi_mem_rmask != 4'd0 || rvfi_mem_wmask != 4'd0);
    wire        ret_ok  = !q_empty && q_head[31:0] == rvfi_mem_addr &&
                          q_head[35:32] == rvfi_mem_wmask &&
                          q_head[36] == (rvfi_mem_wmask != 4'd0);

    // When a trap retires nothing may be left in the queue, except that an
    // access fault has exactly its own (refused) request there.
    wire        trap_acc  = rvfi_cause == 4'd5 || rvfi_cause == 4'd7;
    wire        trap_q_ok = trap_acc ? (q_wr == q_rd + 3'd1 && q_head[31:0] == {rvfi_tval[31:2], 2'b00})
                                     : q_empty;

    always @(posedge clk) begin
        if (rst) begin
            q_wr <= 3'd0;
            q_rd <= 3'd0;
        end else begin
            if (d_fire) begin
                q[q_wr] <= {dbus_req_wstrb != 4'd0, dbus_req_wstrb, dbus_req_addr};
                q_wr    <= q_wr + 3'd1;
            end
            if (ret_mem)
                q_rd <= q_rd + 3'd1;
        end
    end

    // ----------------------------------------- protocol: one outstanding
    // The core must not offer a request while it still waits for a response
    // (docs/ARCHITECTURE.md, rule 3). This RAM model would simply not accept
    // it, but a slave that can queue requests would.
    wire i_overlap = ibus_req_valid && i_busy && !ibus_rsp_valid;
    wire d_overlap = dbus_req_valid && d_busy && !dbus_rsp_valid;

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

    // ------------------------------------------------------------- results
    wire tohost_w = rvfi_valid && !rvfi_trap && rvfi_mem_wmask != 4'd0 &&
                    rvfi_mem_addr == tohost_addr && rvfi_mem_wdata != 32'd0;

    always @(posedge clk) begin
        if (!rst && !done) begin
            cycles <= cycles + 1;
            if (rvfi_valid && !rvfi_trap) begin
                insns <= insns + 1;
                if (trace_fd != 0)
                    $fwrite(trace_fd, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x\n",
                            rvfi_pc_rdata, rvfi_insn, rvfi_rd_addr, rvfi_rd_wdata,
                            rvfi_mem_addr, rvfi_mem_rmask, rvfi_mem_wmask,
                            rvfi_mem_rdata, rvfi_mem_wdata, rvfi_pc_wdata);
            end

            if (i_overlap || d_overlap) begin
                done <= 1;
                $display("RESULT ERROR %0s bus request offered while a response is outstanding cycles=%0d",
                         d_overlap ? "data" : "instruction", cycles);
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
            end else if (rvfi_valid && rvfi_trap) begin
                done <= 1;
                // Bus errors are reported separately from other traps until
                // M3 gives the core real trap handling.
                if (rvfi_cause == 4'd1)
                    $display("RESULT BUSERR fetch pc=%08x cycles=%0d insns=%0d", rvfi_pc_rdata, cycles, insns);
                else if (rvfi_cause == 4'd5 || rvfi_cause == 4'd7)
                    $display("RESULT BUSERR data addr=%08x pc=%08x cycles=%0d insns=%0d",
                             rvfi_tval, rvfi_pc_rdata, cycles, insns);
                else
                    $display("RESULT TRAP pc=%08x instr=%08x cycles=%0d insns=%0d",
                             rvfi_pc_rdata, rvfi_insn, cycles, insns);
                $finish;
            end else if (trap) begin
                done <= 1;
                $display("RESULT ERROR core halted without reporting a trap cycles=%0d", cycles);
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
