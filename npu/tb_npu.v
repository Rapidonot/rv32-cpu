// tb_npu.v - testbench for the neural engine alone (npu/npu.v).
//
// It is the engine's surroundings: a main memory of 64 KiB at address 0
// (anything above is a bus error) and a processor that does nothing but
// follow a script of register writes and starts. scripts/npu_test.py
// writes the script and the memory, and compares what comes out with its
// reference model.
//
//   +mem=<file>     main memory, hex words
//   +cmds=<file>    the script, hex words, three per step:
//                     1 <reg> <value>   write a register
//                     2 <seed> 0        start (CTRL = 1) and wait until the
//                                       engine is no longer busy; print
//                                       "OP <n> status=<CTRL> busy=<cycles
//                                       busy> creg=<CYCLES> mid=<CTRL in
//                                       the first cycle after the start>".
//                                       With a
//                                       nonzero seed, garbage is written to
//                                       every register but CTRL and CYCLES
//                                       while it runs, and CTRL = 1 again:
//                                       the command must not notice
//                     3 <reg> 0         print "REG <reg> <value>"
//                     0 0 0             end: write the memory to +out
//   +out=<file>     main memory at the end, hex words
//   +stall=<n>      0: the bus grants the engine every request at once;
//                   otherwise it refuses it in pseudo-random cycles (about
//                   half), as a processor using the bus would; n is the seed
`default_nettype none

module tb_npu #(
    parameter N    = 8,
    parameter AW_A = 10,
    parameter AW_W = 11,
    parameter AW_O = 6
) (
    input wire clk,
    input wire rst
);
    localparam MEM_WORDS = 16384;
    localparam CMD_WORDS = 3 * 16384;
    localparam [31:0] TIMEOUT = 32'd2_000_000;

    reg  [31:0] mem  [0:MEM_WORDS-1];
    reg  [31:0] cmds [0:CMD_WORDS-1];

    reg         reg_sel, reg_we;
    reg  [3:0]  reg_addr;
    reg  [31:0] reg_wdata;
    wire [31:0] reg_rdata;
    wire        m_valid, m_we;
    wire [31:0] m_addr, m_wdata;
    reg         m_ready, m_err;
    reg  [31:0] m_rdata;
    wire        busy;

    npu #(.N(N), .AW_A(AW_A), .AW_W(AW_W), .AW_O(AW_O)) dut (
        .clk(clk), .rst(rst),
        .reg_sel(reg_sel), .reg_addr(reg_addr), .reg_we(reg_we),
        .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
        .m_valid(m_valid), .m_addr(m_addr), .m_we(m_we), .m_wdata(m_wdata),
        .m_ready(m_ready), .m_err(m_err), .m_rdata(m_rdata),
        .busy(busy)
    );

    // ---------------------------------------------------------- the bus
    // As soc/rv32_soc.v grants the GPU: in a cycle the processor does not
    // take, to a request not answered in this cycle; the answer comes in
    // the next.
    reg  [31:0] lfsr;
    integer     stall_seed;
    wire        steal = stall_seed != 0 && lfsr[0];
    wire        gnt   = m_valid && !m_ready && !steal;
    wire        in_range = m_addr[31:2] < MEM_WORDS;
    reg  [8*256-1:0] mem_file, cmd_file, out_file;
    integer     i;

    initial begin
        if (!$value$plusargs("mem=%s", mem_file)) begin
            $display("RESULT ERROR missing +mem"); $finish;
        end
        if (!$value$plusargs("cmds=%s", cmd_file)) begin
            $display("RESULT ERROR missing +cmds"); $finish;
        end
        if (!$value$plusargs("out=%s", out_file)) begin
            $display("RESULT ERROR missing +out"); $finish;
        end
        if (!$value$plusargs("stall=%d", stall_seed)) stall_seed = 0;
        $readmemh(mem_file, mem);
        $readmemh(cmd_file, cmds);
        // The engine's memories are not reset; they start at zero here, as
        // in the reference model, so that a case may read what it did not
        // write.
        for (i = 0; i < (1 << AW_A); i = i + 1) dut.amem[i] = {N*8{1'b0}};
        for (i = 0; i < (1 << AW_W); i = i + 1) dut.wmem[i] = {N*8{1'b0}};
        for (i = 0; i < (1 << AW_O); i = i + 1) dut.omem[i] = {N*32{1'b0}};
    end

    always @(posedge clk) begin
        if (rst) begin
            m_ready <= 1'b0;
            m_err   <= 1'b0;
            lfsr    <= stall_seed == 0 ? 32'd1 : stall_seed;
        end else begin
            lfsr    <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            m_ready <= gnt;
            m_err   <= gnt && !in_range;
            m_rdata <= 32'hxxxxxxxx;
            if (gnt && in_range) begin
                if (m_we)
                    mem[m_addr[31:2]] <= m_wdata;
                else
                    m_rdata <= mem[m_addr[31:2]];
            end
        end
    end

    // ---------------------------------------------------- the "processor"
    localparam [2:0] T_FETCH = 3'd0, T_WAIT1 = 3'd1, T_WAIT = 3'd2, T_DONE = 3'd3,
                     T_STAT0 = 3'd4, T_STAT1 = 3'd5;
    reg  [31:0] stat, mid;
    reg  [2:0]  ts;
    integer     pc, ops, busy_n, wait_n, garbage_seed;
    reg  [31:0] glfsr;
    reg  [31:0] c0, c1, c2;
    integer     cycle;

    always @(posedge clk) begin
        reg_sel <= 1'b0;
        reg_we  <= 1'b0;
        if (rst) begin
            ts    <= T_FETCH;
            pc    <= 0;
            ops   <= 0;
            cycle <= 0;
            reg_addr <= 4'd0;
        end else begin
            cycle <= cycle + 1;
            if (cycle > TIMEOUT) begin
                $display("RESULT TIMEOUT pc=%0d", pc);
                $finish;
            end
            c0 = cmds[pc * 3];
            c1 = cmds[pc * 3 + 1];
            c2 = cmds[pc * 3 + 2];
            case (ts)
            T_FETCH: begin
                case (c0)
                    32'd1: begin
                        reg_sel   <= 1'b1;
                        reg_we    <= 1'b1;
                        reg_addr  <= c1[3:0];
                        reg_wdata <= c2;
                        pc        <= pc + 1;
                    end
                    32'd2: begin
                        reg_sel   <= 1'b1;
                        reg_we    <= 1'b1;
                        reg_addr  <= 4'd0;
                        reg_wdata <= 32'd1;
                        garbage_seed = c1;
                        glfsr     <= c1;
                        busy_n    <= 0;
                        wait_n    <= 0;
                        ts        <= T_WAIT1;
                    end
                    32'd3: begin
                        // reg_addr is set now; the value is read next cycle.
                        reg_addr  <= c1[3:0];
                        ts        <= T_DONE;
                    end
                    default: begin
                        $writememh(out_file, mem);
                        $display("RESULT npu ops=%0d cycles=%0d", ops, cycle);
                        $finish;
                    end
                endcase
            end
            T_DONE: begin
                $display("REG %0d %08x", reg_addr, reg_rdata);
                pc <= pc + 1;
                ts <= T_FETCH;
            end
            T_WAIT1: ts <= T_WAIT;     // the start reaches the engine
            T_WAIT: begin
                wait_n <= wait_n + 1;
                if (wait_n == 0)
                    mid <= reg_rdata;       // CTRL in the command's first cycle
                if (busy) begin
                    busy_n <= busy_n + 1;
                    glfsr  <= {glfsr[30:0], glfsr[31] ^ glfsr[21] ^ glfsr[1] ^ glfsr[0]};
                    if (garbage_seed != 0 && (wait_n == 0 || glfsr[1:0] == 2'b00)) begin
                        // A write the running command must not see. A start
                        // only in its first cycle, so that it lands while
                        // the engine is surely still busy (no command is
                        // shorter than two cycles).
                        reg_sel   <= 1'b1;
                        reg_we    <= 1'b1;
                        if (wait_n == 0) begin
                            reg_addr  <= 4'd0;
                            reg_wdata <= 32'd1;
                        end else begin
                            reg_addr  <= glfsr[5:2] == 4'd0 || glfsr[5:2] == 4'd12 ? 4'd1 : glfsr[5:2];
                            reg_wdata <= glfsr ^ 32'h5a5a_1234;
                        end
                    end
                end else begin
                    reg_addr <= 4'd0;
                    ts       <= T_STAT0;
                end
            end
            T_STAT0: begin
                stat     <= reg_rdata;
                reg_addr <= 4'd12;
                ts       <= T_STAT1;
            end
            T_STAT1: begin
                $display("OP %0d status=%08x busy=%0d creg=%0d mid=%08x", ops, stat, busy_n, reg_rdata, mid);
                ops <= ops + 1;
                pc  <= pc + 1;
                ts  <= T_FETCH;
            end
            default: ts <= T_FETCH;
            endcase
        end
    end
endmodule
