// tb_soc.v - simulation top for the whole SoC (soc/rv32_soc.v).
//
// It behaves like the outside world: it loads a program into RAM, holds the
// two buttons at 2'b10, and receives the UART line the way a terminal would,
// bit by bit at the configured rate. Every byte received is written to
// standard output. The byte 0x04 (EOT), which libc's exit() sends last, ends
// the run with
//     RESULT EXIT leds=<hex> cycles=<n>
// A wrong stop bit ends it with RESULT ERROR, the cycle limit with RESULT
// TIMEOUT.
//
// It can also type: +uart_in=<text> is what a user at the terminal would
// enter, lines separated by '|'. Each time the program sends the prompt
// character '>', the next line is sent to the SoC's receiver, followed by a
// newline, with pauses of 300 clock cycles between characters
// (+uart_pause=<n> for another pause: the UART here is ten times faster
// than the board's, so that a typed character arrives every 340 cycles; a
// system that needs most of that to take one character has no room for
// anything else, and 2300 types at the rate of 115,200 baud on the 27 MHz
// board, a character every 2,340 cycles). A line that
// starts with '!' is sent without pauses (the '!' itself is not sent), to
// show what happens when the program does not keep up. The character after
// a '~' is sent with a low stop bit, a framing error (the '~' is not sent).
//
// +uart_idle=<n> is another way of typing, for sessions with a shell and an
// editor, where '>' is something a user types and programs print: a line is
// typed when the last character the program sent was one of the characters
// of +uart_prompt=<chars> (default ">") or the bell (0x07, which a
// full-screen program sends for a key it has no use for: a session can
// end what it types with such a key and so learn that all of it has been
// dealt with), followed by nothing but spaces,
// and it has sent nothing for n clock cycles. So a prompt character in the
// middle of output, or in the echo of what is being typed, starts nothing.
// In this mode '^' and the character after it are sent as one control
// character ("^C" is 0x03, "^[" escape; "^?" 0x7f, the delete key; "^^" is a '^' and "^|" a '|'), and a line that ends
// in "^." gets no newline. A line that starts with "^~" is typed after n
// silent cycles whether there was a prompt or not: for typing at a program
// that asks for nothing. Silence is all there is to say that such a program
// is ready, so +uart_idle_unasked=<m> can ask for more of it before these
// lines. '!' and '~' are ordinary characters then.
//
// And it watches the video output as a monitor would (tb/video_capture.v):
// with +frames=<prefix>, each time the program sends a form feed (0x0c, "this
// picture is complete") the next whole frame on the video signals is written
// to <prefix>NNNN.txt. The SoC here always has the video device, and the GPU
// (gpu/rtl/gpu.v: this testbench is compiled with SOC_GPU defined); parameter
// VMODE picks its mode: 0 is the board's (160 x 120 pixels shown four times
// enlarged in 720x480p), 1 a tiny one (20 x 8 pixels doubled, in 48 x 20)
// that keeps a frame short for the slower simulator. scripts/video.py knows
// both.
//
// And it is the disk, if +disk=<file> is given (32-bit hex words, the
// disk's contents; the disk has DISK_WORDS words): a memory behind the
// SoC's disk_* ports. When the run ends, however it ends, +disk_out=<file>
// gets the contents as they are then. +disk_cut=<n> is a power loss: the
// run ends, with RESULT TIMEOUT, in the cycle after the n-th write to the
// disk; with +disk_cut_block=<b> only writes to the disk's 1 KiB block b
// are counted (ref/rv32_ref.c has the same four options).
//
// Plusargs: +hex=<file> (32-bit words, loaded at 0x8000_0000),
//           +max_cycles=<n> (default 5,000,000), +uart_in=<text>,
//           +profile=<file> (see "Profile" below), +frames=<prefix>
//
// The UART runs at 4 clock cycles per bit here (UART_DIV = 3) to keep
// simulations short; the program does not know and must not care.
`default_nettype none

module tb_soc (
    input wire clk,
    input wire rst
);
    parameter        RAM_WORDS   = 16384;   // 64 KiB
    parameter        RAM_AW      = 14;
    parameter [15:0] UART_DIV    = 16'd3;
    parameter        PMP_ENTRIES = 0;
    parameter        MUL_FAST    = 0;
    parameter        MUL_BITS    = 4;
    parameter        RVC         = 1;
    parameter        BPRED       = 1;
    parameter        SUPERVISOR  = 0;       // 1, with more RAM and PMP: the SoC the operating system runs on
    parameter        DISK_WORDS  = 524288;  // 2 MiB
    parameter        DISK_AW     = 19;
    parameter        VMODE       = 0;

    wire       uart_tx;
    reg        uart_rx;             // the line into the SoC, driven below
    wire [5:0] leds;

    // The video output, and `picture`: set by the UART receiver below for
    // one cycle when a form feed arrives.
    wire [7:0] vid_r, vid_g, vid_b;
    wire       vid_hsync, vid_vsync, vid_de;
    reg        picture;
    wire       vid_busy;
    reg        exiting;         // exit() was seen; a frame is still being recorded

    rv32_soc #(
        .RAM_WORDS   (RAM_WORDS),
        .RAM_AW      (RAM_AW),
        .UART_DIV    (UART_DIV),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED),
        .SUPERVISOR  (SUPERVISOR),
        .DISK        (1),
        .VIDEO       (1),
        .FB_W        (VMODE == 0 ? 160 : 20),
        .FB_H        (VMODE == 0 ? 120 : 8),
        .FB_AW       (VMODE == 0 ? 15  : 8),
        .FB_SCALE    (VMODE == 0 ? 4   : 2),
        .H_ACTIVE    (VMODE == 0 ? 720 : 48),
        .H_FP        (VMODE == 0 ? 16  : 3),
        .H_SYNC      (VMODE == 0 ? 62  : 5),
        .H_BP        (VMODE == 0 ? 60  : 4),
        .V_ACTIVE    (VMODE == 0 ? 480 : 20),
        .V_FP        (VMODE == 0 ? 9   : 2),
        .V_SYNC      (VMODE == 0 ? 6   : 2),
        .V_BP        (VMODE == 0 ? 30  : 3)
    ) soc (
        .clk       (clk),
        .rst       (rst),
        .uart_tx   (uart_tx),
        .uart_rx   (uart_rx),
        .gpio_out  (leds),
        .gpio_in   (2'b10),
        .vid_r     (vid_r),
        .vid_g     (vid_g),
        .vid_b     (vid_b),
        .vid_hsync (vid_hsync),
        .vid_vsync (vid_vsync),
        .vid_de    (vid_de),
        .disk_en    (disk_en),
        .disk_addr  (disk_addr),
        .disk_wstrb (disk_wstrb),
        .disk_wdata (disk_wdata),
        .disk_rdata (disk_rdata),
        .disk_bytes (disk_there ? DISK_WORDS * 4 : 32'd0)
    );

    // ------------------------------------------------------------ the disk
    wire        disk_en;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [23:0] disk_addr;          // the SoC refuses addresses beyond disk_bytes
    /* verilator lint_on UNUSEDSIGNAL */
    wire [3:0]  disk_wstrb;
    wire [31:0] disk_wdata;
    reg  [31:0] disk_rdata;
    reg  [31:0] disk [0:DISK_WORDS-1];
    reg         disk_there;
    reg  [8191:0] disk_file, disk_out_file;
    reg         disk_out_there;
    reg  [63:0] disk_writes, disk_cut;
    integer     disk_cut_block;     // -1: every block counts
    reg         cut_pending;
    wire [DISK_AW-1:0] disk_word = disk_addr[DISK_AW-1:0];

    initial begin
        disk_there = 0;
        disk_writes = 0;
        cut_pending = 0;
        if ($value$plusargs("disk=%s", disk_file)) begin
            $readmemh(disk_file, disk);
            disk_there = 1;
        end
        disk_out_there = $value$plusargs("disk_out=%s", disk_out_file) != 0;
        if (!$value$plusargs("disk_cut=%d", disk_cut)) disk_cut = 64'd0;
        if (!$value$plusargs("disk_cut_block=%d", disk_cut_block)) disk_cut_block = -1;
    end

`ifdef SOC_GPU
    // +gpu_bus=1: the GPU's reads of texture words, counted over the run
    // and printed in a line after RESULT (scripts/gpu_bench.py; GPU v2's
    // texture cache is judged by them). texels: textured pixels whose
    // texel was got; requests: those answered by the memory; waited: the
    // cycles such a request stood before its answer. S_TRI_TEX is state 9
    // in gpu.v and in gpu2.v.
    integer    gpu_bus;
    reg [63:0] gb_texels, gb_req, gb_wait, gb_busy;
    initial begin
        gb_texels = 64'd0; gb_req = 64'd0; gb_wait = 64'd0; gb_busy = 64'd0;
        if (!$value$plusargs("gpu_bus=%d", gpu_bus)) gpu_bus = 0;
    end
    always @(posedge clk) begin
        // The clock cycles in which the GPU is at work on a list (its busy
        // bit), whichever GPU it is: scripts/racer_bench.py takes the
        // GPU's share of a picture from it.
        if (!rst && soc.gpu.busy) gb_busy <= gb_busy + 64'd1;
`ifndef GPU_MC      // several cores (gpu/rtl/gpu_mc.v): not counted
        if (!rst && soc.gpu.state == 4'd9) begin
            if (soc.gpu.m_ok)                  gb_texels <= gb_texels + 64'd1;
            if (soc.g_valid && soc.g_ready)    gb_req    <= gb_req + 64'd1;
            if (soc.g_valid && !soc.g_ready)   gb_wait   <= gb_wait + 64'd1;
        end
`endif
    end
`endif

    // End the run: the disk is written out first.
    task finish_run;
        begin
`ifdef SOC_GPU
            if (gpu_bus != 0)
                $display("GPU BUS texels=%0d requests=%0d waited=%0d", gb_texels, gb_req, gb_wait);
            if (gpu_bus != 0)
                $display("GPU BUSY cycles=%0d", gb_busy);
`endif
            if (disk_there && disk_out_there) $writememh(disk_out_file, disk);
            $finish;
        end
    endtask

    always @(posedge clk) begin
        disk_rdata <= disk[disk_word];
        if (!cut_pending && disk_en && disk_wstrb != 4'd0) begin
            if (disk_wstrb[0]) disk[disk_word][7:0]   <= disk_wdata[7:0];
            if (disk_wstrb[1]) disk[disk_word][15:8]  <= disk_wdata[15:8];
            if (disk_wstrb[2]) disk[disk_word][23:16] <= disk_wdata[23:16];
            if (disk_wstrb[3]) disk[disk_word][31:24] <= disk_wdata[31:24];
            if (disk_cut_block < 0 || {8'd0, disk_addr[23:8]} == disk_cut_block[23:0]) begin
                disk_writes <= disk_writes + 64'd1;
                if (disk_cut != 64'd0 && disk_writes + 64'd1 >= disk_cut) cut_pending <= 1'b1;
            end
        end
    end

    video_capture monitor (
        .clk   (clk),
        .rst   (rst),
        .arm   (picture),
        .de    (vid_de),
        .hsync (vid_hsync),
        .vsync (vid_vsync),
        .r     (vid_r),
        .g     (vid_g),
        .b     (vid_b),
        .busy  (vid_busy)
    );

    reg [8191:0] hex_file;
    reg [31:0]   image [0:RAM_WORDS-1];
    reg [63:0]   max_cycles, cycles;
    reg          done;
    integer      i;

    initial begin
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("RESULT ERROR missing +hex=<file>");
            $finish;
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd5000000;
        for (i = 0; i < RAM_WORDS; i = i + 1)
            image[i] = 32'd0;
        $readmemh(hex_file, image);
        for (i = 0; i < RAM_WORDS; i = i + 1) begin
            soc.g_ram.ram.lane0[i] = image[i][7:0];
            soc.g_ram.ram.lane1[i] = image[i][15:8];
            soc.g_ram.ram.lane2[i] = image[i][23:16];
            soc.g_ram.ram.lane3[i] = image[i][31:24];
        end
        cycles = 0;
        done   = 0;
        exiting = 0;
        typed  = 0;
        in_len = 0;
        if ($value$plusargs("uart_in=%s", typed)) begin
            for (i = 0; i < 4096; i = i + 1)
                if (typed[8*i +: 8] != 8'd0)
                    in_len = i + 1;
        end
        in_pos = 0;
        if (!$value$plusargs("uart_idle=%d", idle_n)) idle_n = 0;
        if (!$value$plusargs("uart_idle_unasked=%d", idle_unasked)) idle_unasked = idle_n;
        if (!$value$plusargs("uart_pause=%d", pause_n)) pause_n = 300;
        prompts = ">";
        if ($value$plusargs("uart_prompt=%s", prompts)) begin end
    end

    // ------------------------------------------------- typing to the SoC
    reg [8*4096-1:0] typed;         // +uart_in, right-aligned as Verilog strings are
    integer         in_len, in_pos; // characters in all, characters used
    reg             prompt;         // the monitor below saw '>' in this cycle
    reg             line_open;      // a line is being sent
    reg             burst;          // ... without pauses
    reg             bad_stop;       // the next character gets a low stop bit
    reg  [9:0]      tx_sh;          // stop bit, data, start bit; LSB first
    reg  [3:0]      tx_left;
    reg  [15:0]     tx_cnt, pause;
    reg  [7:0]      ch;
    integer         idle_n;         // +uart_idle, 0: lines are typed at once on '>'
    integer         idle_unasked;   // +uart_idle_unasked
    integer         pause_n;        // +uart_pause: clock cycles between typed characters
    reg  [8*8-1:0]  prompts;        // +uart_prompt
    reg             armed;          // a prompt was the last thing sent
    reg             sent_other;     // the monitor saw a character that is neither prompt nor space
    reg             sent_any;       // the monitor saw a character
    integer         silent;         // cycles since the last character
    reg             no_newline;     // the line ended in "^."
    reg             unasked;          // the next line starts with "^~": it needs no prompt
    integer         k;

    always @(posedge clk) begin
        if (rst) begin
            silent <= 0;
        end else begin
            if (sent_any) silent <= 0;
            else silent <= silent + 1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            uart_rx   <= 1'b1;
            line_open <= 1'b0;
            burst     <= 1'b0;
            bad_stop  <= 1'b0;
            tx_left   <= 4'd0;
            pause     <= 16'd0;
            armed     <= 1'b0;
        end else begin
            if (prompt) armed <= 1'b1;
            else if (sent_other) armed <= 1'b0;
            unasked = idle_n != 0 && in_pos + 1 < in_len && typed[8*(in_len-1-in_pos) +: 8] == "^" &&
                    typed[8*(in_len-2-in_pos) +: 8] == "~";
            if (idle_n == 0 ? prompt : (!prompt && !sent_any && !line_open &&
                                           (unasked ? silent >= idle_unasked : (armed && silent >= idle_n))))
                if (in_pos < in_len) begin
                    line_open <= 1'b1;
                    armed     <= 1'b0;              // the next line needs a prompt of its own
                    if (unasked) in_pos = in_pos + 2;
                end
            if (tx_left != 4'd0) begin
                if (tx_cnt == 16'd0) begin
                    tx_cnt  <= BIT - 16'd1;
                    tx_sh   <= {1'b1, tx_sh[9:1]};
                    uart_rx <= tx_sh[1];
                    tx_left <= tx_left - 4'd1;
                    if (tx_left == 4'd1) begin
                        uart_rx <= 1'b1;
                        pause   <= burst ? 16'd0 : pause_n[15:0];
                    end
                end else begin
                    tx_cnt <= tx_cnt - 16'd1;
                end
            end else if (pause != 16'd0) begin
                pause <= pause - 16'd1;
            end else if (line_open) begin
                ch = (in_pos < in_len) ? typed[8*(in_len-1-in_pos) +: 8] : "|";
                in_pos = in_pos + 1;
                no_newline = 1'b0;
                if (idle_n != 0 && ch == "^" && in_pos < in_len) begin
                    ch = typed[8*(in_len-1-in_pos) +: 8];
                    in_pos = in_pos + 1;
                    if (ch == ".") begin            // the line ends here, without a newline
                        no_newline = 1'b1;
                        if (in_pos < in_len && typed[8*(in_len-1-in_pos) +: 8] == "|")
                            in_pos = in_pos + 1;
                    end else if (ch == "?")
                        ch = 8'h7f;
                    else if (ch != "^" && ch != "|")
                        ch = ch & 8'h1f;
                    // an escaped character is never taken for '|', '!' or '~'
                    if (!no_newline) begin
                        tx_sh    <= {1'b1, ch, 1'b0};
                        uart_rx  <= 1'b0;
                        tx_left  <= 4'd10;
                        tx_cnt   <= BIT - 16'd1;
                    end else begin
                        line_open <= 1'b0;
                    end
                end else if (idle_n == 0 && ch == "!") begin
                    burst <= 1'b1;                  // not sent; the next cycle sends on
                end else if (idle_n == 0 && ch == "~") begin
                    bad_stop <= 1'b1;
                end else begin
                    if (ch == "|") begin            // end of the line
                        ch = 8'h0a;
                        line_open <= 1'b0;
                        burst     <= 1'b0;
                    end
                    tx_sh    <= {!bad_stop, ch, 1'b0};
                    bad_stop <= 1'b0;
                    uart_rx  <= 1'b0;               // start bit
                    tx_left <= 4'd10;
                    tx_cnt  <= BIT - 16'd1;
                end
            end
        end
    end

    // ------------------------------------------------------ UART receiver
    // Start bit seen: wait one and a half bit times to the middle of data
    // bit 0, then sample every bit time; the tenth bit must be the stop bit.
    localparam [15:0] BIT = UART_DIV + 16'd1;
    reg        rx_busy;
    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;
    reg [7:0]  rx_sh;
    reg        is_prompt;

    // Profile (+profile=<file>): one line per retired instruction,
    // "pc insn cycles-since-the-previous-one trapped". scripts/profile.py
    // turns that into where the cycles went.
    reg [8191:0] prof_file;
    integer      prof_fd;
    reg [63:0]   prof_last;
    initial begin
        prof_fd   = 0;
        prof_last = 0;
        if ($value$plusargs("profile=%s", prof_file))
            prof_fd = $fopen(prof_file, "w");
    end
`ifdef SOC_MP
    wire [32*`SOC_MP-1:0] hart_pc;
    integer hk;
    genvar  hg;
    generate
        for (hg = 0; hg < `SOC_MP; hg = hg + 1) begin : g_hart_pc
  `ifdef MP_BIG
            // Two kinds of core (rtl_mp/mp_cores.v), each in a block of its own.
            if (hg < `MP_BIG) begin : big
                assign hart_pc[32*hg +: 32] = soc.cores.hart[hg].big.core.wb_pc;
            end else begin : little
                assign hart_pc[32*hg +: 32] = soc.cores.hart[hg].little.core.wb_pc;
            end
  `else
            assign hart_pc[32*hg +: 32] = soc.cores.hart[hg].core.wb_pc;
  `endif
        end
    endgenerate
`endif
    // (With several cores the profile is hart 0's.)
`ifdef MP_BIG
 `define TB_SOC_CORE soc.cores.hart[0].big.core
`elsif SOC_MP
 `define TB_SOC_CORE soc.cores.hart[0].core
`else
 `define TB_SOC_CORE soc.core
`endif
    always @(posedge clk) begin
        if (!rst && prof_fd != 0 && `TB_SOC_CORE.wb_valid) begin
            $fwrite(prof_fd, "%08x %08x %0d %0d\n", `TB_SOC_CORE.wb_pc, `TB_SOC_CORE.wb_insn,
                    cycles - prof_last, `TB_SOC_CORE.wb_trap);
            prof_last <= cycles;
        end
    end

    always @(posedge clk) begin
        prompt  <= 1'b0;
        picture <= 1'b0;
        sent_any   <= 1'b0;
        sent_other <= 1'b0;
        if (rst) begin
            rx_busy <= 1'b0;
        end else if (exiting) begin
            if (!vid_busy)
                finish_run;
        end else if (!done && cut_pending) begin
            done <= 1;
            $display("\nRESULT TIMEOUT power cut after %0d disk writes, cycles=%0d", disk_writes, cycles);
            finish_run;
        end else if (!done) begin
            cycles <= cycles + 1;
            if (!rx_busy) begin
                if (!uart_tx) begin
                    rx_busy <= 1'b1;
                    rx_cnt  <= BIT + (BIT >> 1) - 16'd1;
                    rx_bit  <= 4'd0;
                end
            end else if (rx_cnt != 16'd0) begin
                rx_cnt <= rx_cnt - 16'd1;
            end else if (rx_bit != 4'd8) begin
                rx_sh  <= {uart_tx, rx_sh[7:1]};
                rx_bit <= rx_bit + 4'd1;
                rx_cnt <= BIT - 16'd1;
            end else begin
                rx_busy <= 1'b0;
                if (!uart_tx) begin
                    done <= 1;
                    $display("\nRESULT ERROR UART framing: no stop bit, cycles=%0d", cycles);
                    finish_run;
                end else if (rx_sh == 8'h04) begin
                    // The end, at this cycle count; but a frame the program
                    // asked to be recorded is recorded to its end first.
                    done <= 1;
                    if (disk_there)
                        $display("RESULT EXIT leds=%02x disk_writes=%0d cycles=%0d", leds, disk_writes, cycles);
                    else
                        $display("RESULT EXIT leds=%02x cycles=%0d", leds, cycles);
                    if (vid_busy)
                        exiting <= 1'b1;
                    else
                        finish_run;
                end else begin
                    $write("%c", rx_sh);
                    sent_any <= 1'b1;
                    is_prompt = (idle_n == 0) ? (rx_sh == ">") : (rx_sh == 8'h07);
                    if (idle_n != 0)
                        for (k = 0; k < 8; k = k + 1)
                            if (rx_sh != 8'd0 && prompts[8*k +: 8] == rx_sh)
                                is_prompt = 1'b1;
                    if (is_prompt)
                        prompt <= 1'b1;
                    else if (rx_sh != " ")
                        sent_other <= 1'b1;
                    if (rx_sh == 8'h0c)
                        picture <= 1'b1;
                end
            end
            if (cycles >= max_cycles) begin
                done <= 1;
                $display("\nRESULT TIMEOUT cycles=%0d", cycles);
`ifdef SOC_MP
                // Where each hart was: the first thing asked after a
                // run of several cores that did not end.
                for (hk = 0; hk < `SOC_MP; hk = hk + 1)
                    $display("  hart %0d: last instruction at %08x", hk, hart_pc[32*hk +: 32]);
`endif
                finish_run;
            end
        end
    end
    // Where the out-of-order core's cycles go (make ooo-where): counters
    // that read the core and drive nothing. Never defined in the gate.
`ifdef OOO_WHERE
`include "ooo_where.vh"
`endif
    // What the shared bus of several cores carries (tb/mp_where.vh):
    // counters that read the bus and drive nothing. Never defined in the
    // gate.
`ifdef MP_WHERE
 `ifdef SOC_MP
`include "mp_where.vh"
 `endif
`endif
endmodule

`default_nettype wire
