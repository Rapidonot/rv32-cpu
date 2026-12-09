// tb_board.v - simulation top for the board design (fpga/tangnano9k/
// tn9k_top.v), from the outside only: clock, buttons, the two UART lines and
// the LED pins. It is used both with the RTL and with the netlist that
// synthesis produces, so it reaches into nothing.
//
// It plays the computer at the other end of the serial cable. Everything
// the board sends is written to standard output; the byte 0x04, which a
// program's exit() sends last, ends the run with
//     RESULT EXIT leds=<hex> cycles=<n>
// (leds as the SoC drives them: the pins are inverted back). A missing stop
// bit ends it with RESULT ERROR, the cycle limit with RESULT TIMEOUT.
//
// What it sends comes from +script=<file>, 16-bit hex words (written by
// scripts/run_board.py):
//     00xx   send the byte xx
//     8nnn   send nothing for nnn * 1024 clock cycles
//     4000   press the reset button for 1000 clock cycles
//     4001   wait until the board has sent a newline since the last 4001
//            (or since sending started)
// Sending starts when the board has sent its first newline.
//
// Plusargs: +script=<file>, +max_cycles=<n> (default 60,000,000),
//           +user_btn=<0|1> level of the user button pin (default 0, held
//           down: sw/hello then reports the same buttons as on tb_soc.v)
//
// The UART runs at the board's real rate, 234 clock cycles per bit.
//
// With parameter VIDEO = 1 the board is the design with the HDMI output
// (tn9k_video_top.v); tb/tb_vboard.v wraps this module then, supplies the
// clocks and watches the HDMI pins. `picture` changes level each time the
// board sends a form feed, a program's way of saying that its picture is
// complete (tb/tb_soc.v); `hold_finish` keeps the simulation going after the
// program's exit until the frame being recorded is complete.
`default_nettype none

module tb_board (
    input  wire       clk,
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n,
    output reg        picture,
    input  wire       hold_finish   // 1: do not end the simulation yet
);
    parameter [15:0] BIT   = 16'd234;
    parameter        VIDEO = 0;
    // 1, 2, 3: one of the fallback designs of tn9k_fallbacks.v instead
    // (banks, lut, slow); 4: the board demo, tn9k_demo.v.
    parameter        FALLBACK = 0;

    wire       uart_tx;             // from the board
    reg        uart_rx;             // to the board
    reg        btn_rst_n;
    reg        user_btn;
    wire [5:0] led_n;

    generate
        if (VIDEO != 0) begin : g_video
            tn9k_video_top board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n),
                .tmds_clk_p (tmds_clk_p),
                .tmds_clk_n (tmds_clk_n),
                .tmds_d_p   (tmds_d_p),
                .tmds_d_n   (tmds_d_n)
            );
        end else if (FALLBACK == 1) begin : g_banks
            tn9k_banks board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n)
            );
        end else if (FALLBACK == 2) begin : g_lut
            tn9k_lut board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n)
            );
        end else if (FALLBACK == 4) begin : g_demo
            tn9k_demo board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n)
            );
        end else if (FALLBACK == 3) begin : g_slow
            tn9k_slow board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n)
            );
        end else begin : g_plain
            tn9k_top board (
                .clk        (clk),
                .btn_rst_n  (btn_rst_n),
                .btn_user_n (user_btn),
                .uart_tx    (uart_tx),
                .uart_rx    (uart_rx),
                .led_n      (led_n)
            );
        end
        if (VIDEO == 0) begin : g_nohdmi
            assign tmds_clk_p = 1'b0;
            assign tmds_clk_n = 1'b0;
            assign tmds_d_p   = 3'b000;
            assign tmds_d_n   = 3'b000;
        end
    endgenerate

    reg [8191:0] script_file;
    reg [15:0]   script [0:65535];
    reg [63:0]   max_cycles, cycles;
    reg          done;
    integer      i, n_script, pos;
    integer      newlines, newlines_used;

    initial begin
        for (i = 0; i < 65536; i = i + 1)
            script[i] = 16'hffff;       // end of script
        if ($value$plusargs("script=%s", script_file))
            $readmemh(script_file, script);
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd60000000;
        user_btn = 1'b0;
        if ($value$plusargs("user_btn=%d", i)) user_btn = i[0];
        cycles        = 0;
        done          = 0;
        pos           = 0;
        newlines      = 0;
        newlines_used = 1;              // the greeting, which starts the sending
        uart_rx       = 1'b1;
        btn_rst_n     = 1'b1;
        tx_left       = 4'd0;
        wait_cnt      = 32'd0;
        rx_busy       = 1'b0;
        picture       = 1'b0;
        exiting       = 1'b0;
    end

    // ------------------------------------------------ sending to the board
    reg [9:0]  tx_sh;               // stop bit, data, start bit; LSB first
    reg [3:0]  tx_left;
    reg [15:0] tx_cnt;
    reg [31:0] wait_cnt;
    reg [15:0] cmd;

    always @(posedge clk) begin
        if (tx_left != 4'd0) begin
            if (tx_cnt == 16'd0) begin
                tx_cnt  <= BIT - 16'd1;
                tx_sh   <= {1'b1, tx_sh[9:1]};
                uart_rx <= tx_sh[1];
                tx_left <= tx_left - 4'd1;
                if (tx_left == 4'd1)
                    uart_rx <= 1'b1;
            end else begin
                tx_cnt <= tx_cnt - 16'd1;
            end
        end else if (wait_cnt != 32'd0) begin
            wait_cnt <= wait_cnt - 32'd1;
            if (wait_cnt == 32'd1)
                btn_rst_n <= 1'b1;      // the end of a button press
        end else if (newlines != 0) begin
            cmd = script[pos];
            if (cmd[15:8] == 8'h00) begin
                tx_sh   <= {1'b1, cmd[7:0], 1'b0};
                uart_rx <= 1'b0;        // start bit
                tx_left <= 4'd10;
                tx_cnt  <= BIT - 16'd1;
                pos = pos + 1;
            end else if (cmd[15] && cmd != 16'hffff) begin
                wait_cnt <= {7'd0, cmd[14:0], 10'd0};
                pos = pos + 1;
            end else if (cmd == 16'h4000) begin
                btn_rst_n <= 1'b0;
                wait_cnt  <= 32'd1000;
                pos = pos + 1;
            end else if (cmd == 16'h4001) begin
                if (newlines > newlines_used) begin
                    newlines_used = newlines;
                    pos = pos + 1;
                end
            end
        end
    end

    // ------------------------------------------------- receiving from it
    reg        rx_busy;
    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;
    reg [7:0]  rx_sh;
    reg        exiting;

    always @(posedge clk) begin
        if (exiting && !hold_finish)
            $finish;
        if (!done) begin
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
                    $display("RESULT EXIT leds=%02x cycles=%0d", ~led_n, cycles);
                    if (hold_finish)
                        exiting <= 1'b1;
                    else
                        $finish;
                end else begin
                    $write("%c", rx_sh);
                    if (rx_sh == 8'h0a)
                        newlines = newlines + 1;
                    if (rx_sh == 8'h0c)
                        picture <= !picture;
                end
            end
            if (cycles >= max_cycles) begin
                done <= 1;
                $display("\nRESULT TIMEOUT leds=%02x cycles=%0d", ~led_n, cycles);
                $finish;
            end
        end
    end
endmodule

`default_nettype wire
