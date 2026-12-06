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
// Plusargs: +hex=<file> (32-bit words, loaded at 0x8000_0000),
//           +max_cycles=<n> (default 5,000,000)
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

    wire       uart_tx;
    wire [5:0] leds;

    rv32_soc #(
        .RAM_WORDS   (RAM_WORDS),
        .RAM_AW      (RAM_AW),
        .UART_DIV    (UART_DIV),
        .PMP_ENTRIES (PMP_ENTRIES),
        .MUL_FAST    (MUL_FAST)
    ) soc (
        .clk      (clk),
        .rst      (rst),
        .uart_tx  (uart_tx),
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
    end

    // ------------------------------------------------------ UART receiver
    // Start bit seen: wait one and a half bit times to the middle of data
    // bit 0, then sample every bit time; the tenth bit must be the stop bit.
    localparam [15:0] BIT = UART_DIV + 16'd1;
    reg        rx_busy;
    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;
    reg [7:0]  rx_sh;

    always @(posedge clk) begin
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
