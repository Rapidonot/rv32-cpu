// tn9k_blinky.v - a diagnostic design for the Tang Nano 9K with no processor
// and no block RAM in it, for telling apart "the tools, the pins or the board
// are wrong" from "the processor design is wrong" when tn9k_top shows no
// sign of life. Same pins and constraint file as tn9k_top (tn9k.cst).
// 'make blinky' builds build/fpga-blinky/blinky.fs.
//
// What to expect (docs/FPGA.md, "If nothing works"):
//   LED 0    blinks, 1.24 s period (2**25 cycles of 27 MHz)
//   LED 1    lit while the reset button (pin 4) is held
//   LED 2    lit while the user button (pin 3) is held
//   LED 3    changes each time a byte arrives on the UART
//   LED 4,5  dark
//   UART     sends the letter U about six times a second, 115200 baud 8N1
`default_nettype none

module tn9k_blinky (
    input  wire       clk,          // 27 MHz
    input  wire       btn_rst_n,
    input  wire       btn_user_n,
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire [5:0] led_n
);
    localparam [7:0] BIT = 8'd233;  // clock cycles per bit, minus one

    // Values at configuration, in an initial block and not on the
    // declarations (Verilator 5.054 warns PROCASSINIT about the latter).
    reg [24:0] count;
    reg [2:0]  s1, s2;
    reg        rx_seen;
    reg [11:0] rx_hold;
    reg [9:0]  shift;
    reg [3:0]  left;
    reg [7:0]  baud;
    initial begin
        count   = 25'd0;
        s1      = 3'b111;
        s2      = 3'b111;
        rx_seen = 1'b0;
        rx_hold = 12'd0;
        shift   = 10'h3ff;
        left    = 4'd0;
        baud    = 8'd0;
    end

    always @(posedge clk)
        count <= count + 25'd1;

    // Buttons and the receive line through two flip-flops each.
    always @(posedge clk) begin
        s1 <= {uart_rx, btn_user_n, btn_rst_n};
        s2 <= s1;
    end

    // A byte arriving: the line goes low for its start bit. Further edges
    // are ignored for ten bit times, the length of a byte.
    always @(posedge clk) begin
        if (rx_hold != 12'd0) begin
            rx_hold <= rx_hold - 12'd1;
        end else if (!s2[2]) begin
            rx_seen <= !rx_seen;
            rx_hold <= 12'd2339;
        end
    end

    // Transmitter: start bit, 0x55 ("U") low bit first, stop bit; sent
    // whenever the low 22 bits of the counter are zero (every 0.155 s).
    always @(posedge clk) begin
        if (left != 4'd0) begin
            if (baud == 8'd0) begin
                baud  <= BIT;
                shift <= {1'b1, shift[9:1]};
                left  <= left - 4'd1;
            end else begin
                baud <= baud - 8'd1;
            end
        end else if (count[21:0] == 22'd0) begin
            shift <= {1'b1, 8'h55, 1'b0};
            left  <= 4'd10;
            baud  <= BIT;
        end
    end
    assign uart_tx = (left != 4'd0) ? shift[0] : 1'b1;

    wire [5:0] led = {2'b00, rx_seen, !s2[1], !s2[0], count[24]};
    assign led_n = ~led;
endmodule

`default_nettype wire
