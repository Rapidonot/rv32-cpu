// soc_uart.v - UART, 8 data bits, no parity, one stop bit.
//
// Registers (word offsets from the UART base):
//   0x0  TXDATA  write: send the low byte, if the transmitter is free
//                (a write while it is busy is ignored)
//                read:  bit 31 = busy
//   0x4  RXDATA  read:  bit 31 = empty (no byte waiting), bit 30 = overrun
//                (at least one byte was lost since the last read), bits 7:0
//                = the byte. Reading takes the byte and clears overrun.
//   0x8  DIV     clock cycles per bit, minus one; resets to DIV_RESET
//   0xc  CTRL    bit 0: request an interrupt while a received byte waits
//
// The receiver holds one byte. A byte that arrives while another is still
// waiting is dropped and sets overrun. A byte without a stop bit is dropped.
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
    output wire        tx,
    input  wire        rx,          // from outside: synchronised here
    output wire        irq
);
    reg [15:0] div;
    reg [15:0] baud_cnt;
    reg [9:0]  shift;               // stop bit, 8 data bits, start bit; sent LSB first
    reg [3:0]  bits_left;
    wire       busy = bits_left != 4'd0;

    assign tx = busy ? shift[0] : 1'b1;

    // Receiver state that the register read below shows (declared here:
    // Icarus Verilog 13 refuses a name used before its declaration).
    reg [7:0]  rx_byte;
    reg        rx_full, rx_overrun, rx_irq_en;

    always @* begin
        case (addr)
            2'd0:    rdata = {busy, 31'd0};
            2'd1:    rdata = {!rx_full, rx_overrun, 22'd0, rx_byte};
            2'd2:    rdata = {16'd0, div};
            default: rdata = {31'd0, rx_irq_en};
        endcase
    end

    // ------------------------------------------------------------ receiver
    // The line idles high. A start bit is accepted if the line is still low
    // half a bit later; from there one sample per bit time lands in the
    // middle of each data bit and of the stop bit.
    reg        rx_s1, rx_s2;        // synchroniser
    reg        rx_active;
    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;              // 0: start, 1-8: data, 9: stop
    reg [7:0]  rx_shift;
    wire       rx_read = sel && addr == 2'd1 && wstrb == 2'd0;

    assign irq = rx_full && rx_irq_en;

    always @(posedge clk) begin
        rx_s1 <= rx;
        rx_s2 <= rx_s1;
        if (rst) begin
            rx_active  <= 1'b0;
            rx_full    <= 1'b0;
            rx_overrun <= 1'b0;
            rx_irq_en  <= 1'b0;
            // Software reads this register before any byte has arrived (to
            // see "empty"), so the data bits must not be undefined.
            rx_byte    <= 8'd0;
        end else begin
            if (rx_read) begin
                rx_full    <= 1'b0;
                rx_overrun <= 1'b0;
            end
            if (sel && addr == 2'd3 && wstrb[0])
                rx_irq_en <= wdata[0];

            if (!rx_active) begin
                if (!rx_s2) begin
                    rx_active <= 1'b1;
                    rx_bit    <= 4'd0;
                    rx_cnt    <= {1'b0, div[15:1]};     // half a bit
                end
            end else if (rx_cnt != 16'd0) begin
                rx_cnt <= rx_cnt - 16'd1;
            end else begin
                rx_cnt <= div;
                rx_bit <= rx_bit + 4'd1;
                if (rx_bit == 4'd0) begin
                    if (rx_s2)                          // not a start bit after all
                        rx_active <= 1'b0;
                end else if (rx_bit != 4'd9) begin
                    rx_shift <= {rx_s2, rx_shift[7:1]};
                end else begin
                    rx_active <= 1'b0;
                    if (rx_s2) begin                    // a proper stop bit
                        // (A read in this same cycle has just emptied the
                        // buffer; the new byte wins.)
                        if (rx_full && !rx_read) begin
                            rx_overrun <= 1'b1;
                        end else begin
                            rx_byte <= rx_shift;
                            rx_full <= 1'b1;
                        end
                    end
                end
            end
        end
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
