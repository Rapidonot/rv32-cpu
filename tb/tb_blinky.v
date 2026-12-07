// tb_blinky.v - checks fpga/tangnano9k/tn9k_blinky.v: the letter U arrives
// on the UART at 234 clock cycles per bit, LED 0 toggles every 2**24
// cycles, LEDs 1 and 2 follow the buttons, LED 3 changes once per byte
// sent to it. Prints RESULT PASS or RESULT FAIL. Icarus only (it has its own
// clock).
`timescale 1ns/1ps
`default_nettype none

module tb_blinky;
    reg clk = 0;
    always #5 clk = ~clk;

    reg        btn_rst_n = 1, btn_user_n = 1, uart_rx = 1;
    wire       uart_tx;
    wire [5:0] led_n;
    wire [5:0] led = ~led_n;

    tn9k_blinky dut (.clk(clk), .btn_rst_n(btn_rst_n), .btn_user_n(btn_user_n),
                     .uart_tx(uart_tx), .uart_rx(uart_rx), .led_n(led_n));

    integer errors = 0, i, k, bytes = 0;
    reg [7:0] got;
    reg       led3;

    task check(input cond, input [8*40-1:0] what);
        if (!cond) begin
            errors = errors + 1;
            $display("wrong: %0s", what);
        end
    endtask

    // The far end of the serial line: sample each bit in its middle.
    always begin
        @(negedge uart_tx);
        repeat (117) @(posedge clk);
        check(uart_tx === 1'b0, "start bit");
        for (k = 0; k < 8; k = k + 1) begin
            repeat (234) @(posedge clk);
            got[k] = uart_tx;
        end
        repeat (234) @(posedge clk);
        check(uart_tx === 1'b1, "stop bit");
        check(got === 8'h55, "the byte is U");
        bytes = bytes + 1;
    end

    // The bit time exactly: U alternates, so its start bit ends in an edge.
    integer fell;
    always @(negedge uart_tx) fell = $time;
    always @(posedge uart_tx)
        check(($time - fell) == 2340, "a bit lasts 234 clock cycles");

    task send(input [7:0] b);
        begin
            uart_rx = 0;
            repeat (234) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                uart_rx = b[i];
                repeat (234) @(posedge clk);
            end
            uart_rx = 1;
            repeat (234) @(posedge clk);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk);
        check(led[5:1] === 5'b00000, "LEDs 1 to 5 dark at first");
        btn_rst_n = 0;
        repeat (10) @(posedge clk);
        check(led[2:1] === 2'b01, "LED 1 follows the reset button");
        btn_rst_n = 1; btn_user_n = 0;
        repeat (10) @(posedge clk);
        check(led[2:1] === 2'b10, "LED 2 follows the user button");
        btn_user_n = 1;
        led3 = led[3];
        send(8'h00);                    // many low bits, still one byte
        check(led[3] === !led3, "LED 3 changes once for a byte");
        send(8'ha5);
        check(led[3] === led3, "LED 3 changes back for the next");
        // LED 0: bit 24 of a counter that started at zero.
        check(led[0] === 1'b0, "LED 0 dark at first");
        wait (led[0] === 1'b1);
        check($time / 10 > 16777000 && $time / 10 < 16777400, "LED 0 lights after 2**24 cycles");
        check(bytes == 4, "four bytes sent in 2**24 cycles");
        if (errors == 0) $display("RESULT PASS blinky: UART, buttons and LEDs behave as documented");
        else             $display("RESULT FAIL blinky: %0d checks failed", errors);
        $finish;
    end
endmodule

`default_nettype wire
