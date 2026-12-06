// tb_top.v - simulation top: core + RAM + test-finish detection.
//
// Plusargs:
//   +hex=<file>        32-bit little-endian word image loaded at RAM_BASE
//   +tohost=<hexaddr>  address of the `tohost` symbol; a write of 1 means PASS,
//                      any other non-zero value v means FAIL at test (v >> 1)
//   +max_cycles=<n>    timeout (default 2,000,000)
//
// Exactly one line starting with "RESULT " is printed before $finish.
`default_nettype none

module tb_top (
    input wire clk,
    input wire rst
);
    parameter [31:0] RAM_BASE  = 32'h8000_0000;
    parameter        RAM_WORDS = 1 << 18;          // 1 MiB

    reg [31:0] mem [0:RAM_WORDS-1];

    wire [31:0] imem_addr, dmem_addr, dmem_wdata, dbg_pc;
    wire [3:0]  dmem_wstrb;
    wire        dmem_ren, trap;

    wire [31:0] imem_off = imem_addr - RAM_BASE;
    wire [31:0] dmem_off = dmem_addr - RAM_BASE;
    wire        imem_ok  = imem_off < (RAM_WORDS * 4);
    wire        dmem_ok  = dmem_off < (RAM_WORDS * 4);

    wire [31:0] imem_rdata = imem_ok ? mem[imem_off[19:2]] : 32'd0;
    wire [31:0] dmem_rdata = dmem_ok ? mem[dmem_off[19:2]] : 32'd0;

    rv32_core #(.RESET_PC(RAM_BASE)) dut (
        .clk        (clk),
        .rst        (rst),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_addr  (dmem_addr),
        .dmem_ren   (dmem_ren),
        .dmem_wdata (dmem_wdata),
        .dmem_wstrb (dmem_wstrb),
        .dmem_rdata (dmem_rdata),
        .trap       (trap),
        .dbg_pc     (dbg_pc)
    );

    reg [1023:0] hex_file;
    reg [31:0]   tohost_addr;
    reg [63:0]   max_cycles;
    reg [63:0]   cycles;
    reg          done;

    initial begin
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("RESULT ERROR missing +hex=<file>");
            $finish;
        end
        if (!$value$plusargs("tohost=%h", tohost_addr)) tohost_addr = 32'hffff_ffff;
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd2000000;
        $readmemh(hex_file, mem);
        cycles = 0;
        done   = 0;
    end

    wire        wr       = |dmem_wstrb;
    wire [31:0] wr_mask  = {{8{dmem_wstrb[3]}}, {8{dmem_wstrb[2]}}, {8{dmem_wstrb[1]}}, {8{dmem_wstrb[0]}}};
    wire        tohost_w = wr && ({dmem_addr[31:2], 2'b00} == tohost_addr);

    always @(posedge clk) begin
        if (wr && dmem_ok)
            mem[dmem_off[19:2]] <= (mem[dmem_off[19:2]] & ~wr_mask) | (dmem_wdata & wr_mask);
    end

    always @(posedge clk) begin
        if (!rst && !done) begin
            cycles <= cycles + 1;
            if (tohost_w && dmem_wdata != 32'd0) begin
                done <= 1;
                if (dmem_wdata == 32'd1)
                    $display("RESULT PASS cycles=%0d", cycles);
                else
                    $display("RESULT FAIL testnum=%0d cycles=%0d", dmem_wdata >> 1, cycles);
                $finish;
            end else if (trap) begin
                done <= 1;
                $display("RESULT TRAP pc=%08x instr=%08x cycles=%0d", dbg_pc, imem_rdata, cycles);
                $finish;
            end else if (!imem_ok) begin
                done <= 1;
                $display("RESULT BUSERR fetch pc=%08x cycles=%0d", dbg_pc, cycles);
                $finish;
            end else if ((wr || dmem_ren) && !dmem_ok) begin
                done <= 1;
                $display("RESULT BUSERR data addr=%08x pc=%08x cycles=%0d", dmem_addr, dbg_pc, cycles);
                $finish;
            end else if (cycles >= max_cycles) begin
                done <= 1;
                $display("RESULT TIMEOUT pc=%08x cycles=%0d", dbg_pc, cycles);
                $finish;
            end
        end
    end
endmodule

`default_nettype wire
