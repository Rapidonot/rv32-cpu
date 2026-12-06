// soc_uart.v - UART transmitter, 8 data bits, no parity, one stop bit.
// (The receiver comes with the bootloader work; nothing here pretends to
// receive.)
//
// Registers (word offsets from the UART base):
//   0x0  TXDATA  write: send the low byte, if the transmitter is free
//                (a write while it is busy is ignored)
//                read:  bit 31 = busy
//   0x8  DIV     clock cycles per bit, minus one; resets to DIV_RESET
`default_nettype none

module soc_uart #(
    parameter [15:0] DIV_RESET = 16'd233    // 27 MHz / 115200 baud - 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sel,         // a register is accessed in this cycle
    input  wire [1:0]  addr,        // register number (byte offset / 4)
    input  wire [1:0]  wstrb,       // byte lanes 1:0 being written
    input  wire [15:0] wdata,
    output reg  [31:0] rdata,       // combinational
    output wire        tx
);
    reg [15:0] div;
    reg [15:0] baud_cnt;
    reg [9:0]  shift;               // stop bit, 8 data bits, start bit; sent LSB first
    reg [3:0]  bits_left;
    wire       busy = bits_left != 4'd0;

    assign tx = busy ? shift[0] : 1'b1;

    always @* begin
        case (addr)
            2'd0:    rdata = {busy, 31'd0};
            2'd2:    rdata = {16'd0, div};
            default: rdata = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            div       <= DIV_RESET;
            bits_left <= 4'd0;
        end else begin
            if (busy) begin
                if (baud_cnt == 16'd0) begin
                    baud_cnt  <= div;
                    shift     <= {1'b1, shift[9:1]};
                    bits_left <= bits_left - 4'd1;
                end else begin
                    baud_cnt  <= baud_cnt - 16'd1;
                end
            end
            if (sel && wstrb[0] && addr == 2'd0 && !busy) begin
                shift     <= {1'b1, wdata[7:0], 1'b0};
                bits_left <= 4'd10;
                baud_cnt  <= div;
            end
            if (sel && addr == 2'd2) begin
                if (wstrb[0]) div[7:0]  <= wdata[7:0];
                if (wstrb[1]) div[15:8] <= wdata[15:8];
            end
        end
    end
endmodule

`default_nettype wire
