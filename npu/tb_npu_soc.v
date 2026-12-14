// tb_npu_soc.v - testbench for npu/npu_soc.v (the core and the neural
// engine): loads a program into RAM, prints what it sends over the UART,
// and ends at the byte 0x04 (EOT) that libc's exit() sends last.
//
//   +hex=<file>          32-bit words, loaded at 0x8000_0000
//   +max_cycles=<n>      default 50,000,000
//
// Prints "RESULT EXIT cycles=<n>", or "RESULT TIMEOUT".
`default_nettype none

module tb_npu_soc #(
    parameter        RAM_WORDS = 32768,
    parameter        RAM_AW    = 15,
    parameter [15:0] UART_DIV  = 16'd7      // 8 cycles a bit: a quick simulation
) (
    input wire clk,
    input wire rst
);
    localparam [15:0] BIT = UART_DIV + 16'd1;
    wire uart_tx;
    wire npu_busy;

    npu_soc #(.RAM_WORDS(RAM_WORDS), .RAM_AW(RAM_AW), .UART_DIV(UART_DIV)) soc (
        .clk(clk), .rst(rst), .uart_tx(uart_tx), .uart_rx(1'b1), .npu_busy(npu_busy)
    );

    reg [31:0] image [0:RAM_WORDS-1];
    reg [8*512-1:0] hex_file;
    integer i, max_cycles;
    initial begin
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("RESULT ERROR missing +hex=<file>");
            $finish;
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 50_000_000;
        for (i = 0; i < RAM_WORDS; i = i + 1) image[i] = 32'd0;
        $readmemh(hex_file, image);
        for (i = 0; i < RAM_WORDS; i = i + 1) begin
            soc.ram.lane0[i] = image[i][7:0];
            soc.ram.lane1[i] = image[i][15:8];
            soc.ram.lane2[i] = image[i][23:16];
            soc.ram.lane3[i] = image[i][31:24];
        end
    end

    // The UART's receiver.
    integer    cycles;
    reg        rx_busy;
    reg [15:0] rx_cnt;
    reg [3:0]  rx_bit;
    reg [7:0]  rx_sh;
    always @(posedge clk) begin
        if (rst) begin
            cycles  <= 0;
            rx_busy <= 1'b0;
        end else begin
            cycles <= cycles + 1;
            if (cycles >= max_cycles) begin
                $display("\nRESULT TIMEOUT cycles=%0d", cycles);
                $finish;
            end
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
                    $display("\nRESULT ERROR UART framing, cycles=%0d", cycles);
                    $finish;
                end else if (rx_sh == 8'h04) begin
                    $display("RESULT EXIT cycles=%0d", cycles);
                    $finish;
                end else
                    $write("%c", rx_sh);
            end
        end
    end
endmodule

`default_nettype wire
