// kit_uart.v - the smallest UART that will do, for the bring-up ladder
// (january/START_HERE.md): 8 data bits, no parity, one stop bit, at
// CLK_HZ / BAUD clock cycles per bit. No FIFO, no error flags.
`default_nettype none

module kit_uart_tx #(
    parameter DIV = 234             // clock cycles per bit: 27 MHz / 115200
) (
    input  wire       clk,
    input  wire       send,         // one cycle: send `data` (ignored while busy)
    input  wire [7:0] data,
    output wire       busy,
    output wire       tx
);
    reg [9:0]  shift;               // stop, data, start; LSB first
    reg [3:0]  left;
    reg [15:0] count;
    initial begin
        shift = 10'h3ff;
        left  = 4'd0;
        count = 16'd0;
    end
    assign busy = left != 4'd0;
    assign tx   = shift[0];

    always @(posedge clk) begin
        if (!busy) begin
            if (send) begin
                shift <= {1'b1, data, 1'b0};
                left  <= 4'd10;
                count <= DIV - 1;
            end
        end else if (count != 16'd0) begin
            count <= count - 16'd1;
        end else begin
            shift <= {1'b1, shift[9:1]};
            left  <= left - 4'd1;
            count <= DIV - 1;
        end
    end
endmodule

module kit_uart_rx #(
    parameter DIV = 234
) (
    input  wire       clk,
    input  wire       rx,
    output reg        valid,        // one cycle: `data` is a received byte
    output reg  [7:0] data
);
    reg        s1, s2;              // synchroniser
    reg        active;
    reg [15:0] count;
    reg [3:0]  bit_no;              // 0: start, 1-8: data, 9: stop
    reg [7:0]  shift;
    initial begin
        s1 = 1'b1; s2 = 1'b1; active = 1'b0; valid = 1'b0;
        count = 16'd0; bit_no = 4'd0; shift = 8'd0; data = 8'd0;
    end

    always @(posedge clk) begin
        s1    <= rx;
        s2    <= s1;
        valid <= 1'b0;
        if (!active) begin
            if (!s2) begin                      // start bit: sample its middle
                active <= 1'b1;
                count  <= DIV / 2 - 1;
                bit_no <= 4'd0;
            end
        end else if (count != 16'd0) begin
            count <= count - 16'd1;
        end else begin
            count <= DIV - 1;
            if (bit_no == 4'd0) begin
                if (s2) active <= 1'b0;         // it was a glitch
                else    bit_no <= 4'd1;
            end else if (bit_no != 4'd9) begin
                shift  <= {s2, shift[7:1]};
                bit_no <= bit_no + 4'd1;
            end else begin
                active <= 1'b0;
                if (s2) begin                   // a proper stop bit
                    valid <= 1'b1;
                    data  <= shift;
                end
            end
        end
    end
endmodule

`default_nettype wire
