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
// newline, with pauses of 300 clock cycles between characters. A line that
// starts with '!' is sent without pauses (the '!' itself is not sent), to
// show what happens when the program does not keep up. The character after
// a '~' is sent with a low stop bit, a framing error (the '~' is not sent).
//
// Plusargs: +hex=<file> (32-bit words, loaded at 0x8000_0000),
//           +max_cycles=<n> (default 5,000,000), +uart_in=<text>,
//           +profile=<file> (see "Profile" below)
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

    wire       uart_tx;
    reg        uart_rx;             // the line into the SoC, driven below
    wire [5:0] leds;

    rv32_soc #(
        .RAM_WORDS   (RAM_WORDS),
        .RAM_AW      (RAM_AW),
        .UART_DIV    (UART_DIV),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST),
        .MUL_BITS    (MUL_BITS),
        .RVC         (RVC),
        .BPRED       (BPRED)
    ) soc (
        .clk      (clk),
        .rst      (rst),
        .uart_tx  (uart_tx),
        .uart_rx  (uart_rx),
        .gpio_out (leds),
        .gpio_in  (2'b10)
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
            soc.ram.lane0[i] = image[i][7:0];
            soc.ram.lane1[i] = image[i][15:8];
            soc.ram.lane2[i] = image[i][23:16];
            soc.ram.lane3[i] = image[i][31:24];
        end
        cycles = 0;
        done   = 0;
        typed  = 0;
        in_len = 0;
        if ($value$plusargs("uart_in=%s", typed)) begin
            for (i = 0; i < 256; i = i + 1)
                if (typed[8*i +: 8] != 8'd0)
                    in_len = i + 1;
        end
        in_pos = 0;
    end

    // ------------------------------------------------- typing to the SoC
    reg [8*256-1:0] typed;          // +uart_in, right-aligned as Verilog strings are
    integer         in_len, in_pos; // characters in all, characters used
    reg             prompt;         // the monitor below saw '>' in this cycle
    reg             line_open;      // a line is being sent
    reg             burst;          // ... without pauses
    reg             bad_stop;       // the next character gets a low stop bit
    reg  [9:0]      tx_sh;          // stop bit, data, start bit; LSB first
    reg  [3:0]      tx_left;
    reg  [15:0]     tx_cnt, pause;
    reg  [7:0]      ch;

    always @(posedge clk) begin
        if (rst) begin
            uart_rx   <= 1'b1;
            line_open <= 1'b0;
            burst     <= 1'b0;
            bad_stop  <= 1'b0;
            tx_left   <= 4'd0;
            pause     <= 16'd0;
        end else begin
            if (prompt && in_pos < in_len)
                line_open <= 1'b1;
            if (tx_left != 4'd0) begin
                if (tx_cnt == 16'd0) begin
                    tx_cnt  <= BIT - 16'd1;
                    tx_sh   <= {1'b1, tx_sh[9:1]};
                    uart_rx <= tx_sh[1];
                    tx_left <= tx_left - 4'd1;
                    if (tx_left == 4'd1) begin
                        uart_rx <= 1'b1;
                        pause   <= burst ? 16'd0 : 16'd300;
                    end
                end else begin
                    tx_cnt <= tx_cnt - 16'd1;
                end
            end else if (pause != 16'd0) begin
                pause <= pause - 16'd1;
            end else if (line_open) begin
                ch = (in_pos < in_len) ? typed[8*(in_len-1-in_pos) +: 8] : "|";
                in_pos = in_pos + 1;
                if (ch == "!") begin
                    burst <= 1'b1;                  // not sent; the next cycle sends on
                end else if (ch == "~") begin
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
    always @(posedge clk) begin
        if (!rst && prof_fd != 0 && soc.core.wb_valid) begin
            $fwrite(prof_fd, "%08x %08x %0d %0d\n", soc.core.wb_pc, soc.core.wb_insn,
                    cycles - prof_last, soc.core.wb_trap);
            prof_last <= cycles;
        end
    end

    always @(posedge clk) begin
        prompt <= 1'b0;
        if (rst) begin
            rx_busy <= 1'b0;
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
                    $finish;
                end else if (rx_sh == 8'h04) begin
                    done <= 1;
                    $display("RESULT EXIT leds=%02x cycles=%0d", leds, cycles);
                    $finish;
                end else begin
                    $write("%c", rx_sh);
                    if (rx_sh == ">")
                        prompt <= 1'b1;
                end
            end
            if (cycles >= max_cycles) begin
                done <= 1;
                $display("\nRESULT TIMEOUT cycles=%0d", cycles);
                $finish;
            end
        end
    end
endmodule

`default_nettype wire
