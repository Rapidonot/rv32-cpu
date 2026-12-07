// tb_steps.v - testbenches for the bring-up ladder's first three steps
// (january/src/step1_blink.v, step2_uart.v, step3_bram.v), from the pins
// only, so that the same benches run on the RTL and on the netlists that
// synthesis writes (scripts/january.py). Icarus Verilog.
//
// Each bench prints one line "RESULT PASS ..." or "RESULT FAIL ...".
// SLOW is defined for the netlists, whose counters have their real lengths
// (the RTL runs are given short ones through parameters).
`timescale 1ns/1ps
`default_nettype none

// A serial receiver for the benches: bytes from `line` at BIT clock cycles
// per bit, one cycle of `valid` each. Written separately from the designs'
// own UART on purpose.
module tb_serial_in #(parameter BIT = 234) (
    input  wire       clk,
    input  wire       line,
    output reg        valid,
    output reg  [7:0] data,
    output reg        framing_error
);
    integer n;
    reg [7:0] sh;
    initial begin
        valid = 0; data = 0; framing_error = 0; sh = 0;
        forever begin
            @(posedge clk);
            valid <= 0;
            if (line === 1'b0) begin
                repeat (BIT / 2) @(posedge clk);            // middle of the start bit
                for (n = 0; n < 8; n = n + 1) begin
                    repeat (BIT) @(posedge clk);
                    sh[n] = line;
                end
                repeat (BIT) @(posedge clk);
                if (line !== 1'b1) framing_error <= 1;
                data  <= sh;
                valid <= 1;
            end
        end
    end
endmodule

// ---------------------------------------------------------------- step 1
module tb_step1;
    // The netlist's counter has its real length: 16.8 million cycles to
    // the first change, which is as far as that run goes.
`ifdef SLOW
    localparam integer HALF = 1 << 24, LAST = HALF + 1000, WANT = 1;
    step1_blink dut (.clk(clk), .led_n(led_n));
`else
    localparam integer HALF = 1 << 5, LAST = 3 * HALF, WANT = 3;
    step1_blink #(.BITS(6)) dut (.clk(clk), .led_n(led_n));
`endif
    reg clk = 0;
    always #5 clk = ~clk;
    wire [5:0] led_n;
    integer i, bad = 0, changes = 0;
    reg last;
    initial begin
        @(negedge clk);
        last = led_n[0];
        if (led_n[0] !== 1'b1) bad = bad + 1;               // dark at first
        // LED 0 must change exactly at each boundary between half periods.
        for (i = 1; i <= LAST; i = i + 1) begin
            @(negedge clk);
            if (led_n[5:1] !== 5'b11111) bad = bad + 1;
            if (led_n[0] !== last) begin
                changes = changes + 1;
                if ((i + 1) % HALF != 0) bad = bad + 1;         // the counter is at i + 1
                last = led_n[0];
            end
        end
        if (changes == WANT && bad == 0)
            $display("RESULT PASS step1: LED 0 changes every %0d clock cycles (%0d changes seen), the others stay dark",
                     HALF, changes);
        else
            $display("RESULT FAIL step1: %0d changes of LED 0 (expected %0d), %0d wrong samples",
                     changes, WANT, bad);
        $finish;
    end
endmodule

// ---------------------------------------------------------------- step 2
module tb_step2;
    localparam BIT = 234;
`ifdef SLOW
    step2_uart dut (.clk(clk), .uart_rx(to_board), .uart_tx(from_board), .led_n(led_n));
`else
    step2_uart #(.BITS(16)) dut (.clk(clk), .uart_rx(to_board), .uart_tx(from_board), .led_n(led_n));
`endif
    reg clk = 0;
    always #5 clk = ~clk;
    reg  to_board = 1;
    wire from_board;
    wire [5:0] led_n;
    wire       valid, ferr;
    wire [7:0] data;
    tb_serial_in #(.BIT(BIT)) pc (.clk(clk), .line(from_board), .valid(valid), .data(data),
                                  .framing_error(ferr));

    reg [8*64-1:0] got;
    integer        n_got = 0;
    always @(posedge clk)
        if (valid) begin
            got   = {got[8*63-1:0], data};
            n_got = n_got + 1;
        end

    task send(input [7:0] c);
        integer k;
        begin
            to_board = 0;
            repeat (BIT) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin
                to_board = c[k];
                repeat (BIT) @(posedge clk);
            end
            to_board = 1;
            repeat (BIT) @(posedge clk);
        end
    endtask

    integer bad = 0;
    reg     led1;
    initial begin
        got = 0;
        // The banner comes by itself.
        repeat (BIT * 10 * 30) @(posedge clk);
        if (n_got != 28 || got[8*28-1:0] != {"step2 uart: type something", 8'h0d, 8'h0a}) begin
            bad = bad + 1;
            $display("  banner: %0d bytes, %0h", n_got, got);
        end
        // Three bytes, two of them back to back; each must come back and
        // change LED 1.
        led1 = led_n[1];
        send("a");
        repeat (BIT * 12) @(posedge clk);
        if (led_n[1] === led1) begin
            bad = bad + 1;
            $display("  LED 1 did not change with the first byte");
        end
        send("Z"); send(8'h80);
        repeat (BIT * 24) @(posedge clk);
        if (n_got != 31 || got[23:0] != {"a", "Z", 8'h80}) begin
            bad = bad + 1;
            $display("  echo: %0d bytes in all, last three %h", n_got, got[23:0]);
        end
        if (led_n[1] === led1) begin                        // changed three times
            bad = bad + 1;
            $display("  LED 1 is not the opposite of what it was after three bytes");
        end
        if (led_n[5:2] !== 4'b1111) begin
            bad = bad + 1;
            $display("  LEDs 5 to 2 are not dark: %b", led_n[5:2]);
        end
        if (ferr) begin
            bad = bad + 1;
            $display("  a byte from the board had no stop bit");
        end
        if (bad == 0)
            $display("RESULT PASS step2: banner received, three bytes echoed, LED 1 follows");
        else
            $display("RESULT FAIL step2: %0d problems", bad);
        $finish;
    end
endmodule

// ---------------------------------------------------------------- step 3
// Prints the lines the design sends; the runner checks them. +lines=<n>
// (default 1): stop after that many.
module tb_step3;
    localparam BIT = 234;
    parameter [31:0] ROM_SUM = 32'd0;
`ifdef SLOW
    step3_bram dut (.clk(clk), .uart_tx(from_board), .led_n(led_n));
`else
    step3_bram #(.ROM_SUM(ROM_SUM), .PAUSE_BITS(4)) dut (.clk(clk), .uart_tx(from_board), .led_n(led_n));
`endif
    reg clk = 0;
    always #5 clk = ~clk;
    wire from_board;
    wire [5:0] led_n;
    wire       valid, ferr;
    wire [7:0] data;
    tb_serial_in #(.BIT(BIT)) pc (.clk(clk), .line(from_board), .valid(valid), .data(data),
                                  .framing_error(ferr));
    integer lines = 0, want = 1;
    initial begin
        if (!$value$plusargs("lines=%d", want)) want = 1;
        #2000000000 $display("\nRESULT FAIL step3: no complete line in time");
        $finish;
    end
    always @(posedge clk)
        if (valid) begin
            if (data != 8'h0d) $write("%c", data);
            if (data == 8'h0a) begin
                lines = lines + 1;
                if (lines == want) begin
                    // Lit LEDs as a number: bit 5 = something failed.
                    $display("RESULT END step3: leds=%02x framing_error=%0d", ~led_n & 6'h3e, ferr);
                    $finish;
                end
            end
        end
endmodule

`default_nettype wire
