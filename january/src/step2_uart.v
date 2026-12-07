// step2_uart.v - ladder step 2: the serial port, both ways.
//
// Until the first byte arrives it sends the line "step2 uart: type
// something" about every 2.5 seconds. Every byte received is sent back
// (so a terminal shows what is typed), and LED 1 changes with each one.
// LED 0 blinks as in step 1.
//
// What it proves beyond step 1: the two UART pins are the right ones and
// the right way round, the USB bridge passes data at 115200 baud, and the
// clock is close enough to 27 MHz for that (a UART tolerates about 2%).
`default_nettype none

module step2_uart #(
    parameter DIV  = 234,           // 27 MHz / 115200
    parameter BITS = 25             // as in step1_blink; the banner repeats every 2**(BITS+1) cycles
) (
    input  wire       clk,
    input  wire       uart_rx,
    output wire       uart_tx,
    output wire [5:0] led_n
);
    reg [BITS:0] count;
    initial count = {(BITS+1){1'b0}};
    always @(posedge clk)
        count <= count + 1'b1;

    wire       rx_valid, tx_busy;
    wire [7:0] rx_data;
    reg        tx_send;
    reg  [7:0] tx_data;

    kit_uart_rx #(.DIV(DIV)) u_rx (.clk(clk), .rx(uart_rx), .valid(rx_valid), .data(rx_data));
    kit_uart_tx #(.DIV(DIV)) u_tx (.clk(clk), .send(tx_send), .data(tx_data), .busy(tx_busy),
                                   .tx(uart_tx));

    // The banner, sent while nothing has been received.
    localparam LEN = 29;
    // Carriage return and line feed as numbers: "\r" in a string is not
    // standard Verilog, and the simulator and the synthesis tool disagree
    // about it (the netlist simulation found that).
    localparam [8*LEN-1:0] TEXT = {"step2 uart: type something", 8'h0d, 8'h0a, " "};

    reg       seen;                 // a byte has been received
    reg       toggled;              // LED 1
    reg [4:0] pos;                  // next banner character; LEN-1: none
    reg       pending;              // a received byte waits to be echoed
    reg [7:0] echo;
    initial begin
        seen = 1'b0; toggled = 1'b0; pos = LEN - 1; pending = 1'b0;
        echo = 8'd0; tx_send = 1'b0; tx_data = 8'd0;
    end

    always @(posedge clk) begin
        tx_send <= 1'b0;
        if (rx_valid) begin
            seen    <= 1'b1;
            toggled <= !toggled;
            pending <= 1'b1;
            echo    <= rx_data;
        end
        if (!seen && count == {(BITS+1){1'b0}})
            pos <= 5'd0;
        if (!tx_busy && !tx_send) begin
            if (pending) begin
                tx_send <= 1'b1;
                tx_data <= echo;
                pending <= 1'b0;
            end else if (pos != LEN - 1) begin
                tx_send <= 1'b1;
                tx_data <= TEXT[8*(LEN-1-pos) +: 8];
                pos     <= pos + 5'd1;
            end
        end
    end

    assign led_n = {4'b1111, !toggled, !count[BITS-1]};
endmodule

`default_nettype wire
