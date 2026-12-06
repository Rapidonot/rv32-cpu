// soc_ram.v - main memory: one array per byte lane, two ports, synchronous
// read. Written so that an FPGA tool can infer block RAM: no reset, reads
// registered, each lane a plain 8-bit dual-port memory (the instruction port
// only reads, the data port reads and writes).
`default_nettype none

module soc_ram #(
    parameter WORDS = 4096,         // size in 32-bit words
    parameter AW    = 12            // address bits: WORDS <= 2**AW
) (
    input  wire          clk,
    // Port A: instruction fetch.
    input  wire          a_en,
    input  wire [AW-1:0] a_addr,    // word index
    output reg  [31:0]   a_rdata,
    // Port B: data.
    input  wire          b_en,
    input  wire [AW-1:0] b_addr,
    input  wire [3:0]    b_wstrb,
    input  wire [31:0]   b_wdata,
    output reg  [31:0]   b_rdata
);
    reg [7:0] lane0 [0:WORDS-1];
    reg [7:0] lane1 [0:WORDS-1];
    reg [7:0] lane2 [0:WORDS-1];
    reg [7:0] lane3 [0:WORDS-1];

    always @(posedge clk) begin
        if (a_en)
            a_rdata <= {lane3[a_addr], lane2[a_addr], lane1[a_addr], lane0[a_addr]};
    end

    always @(posedge clk) begin
        if (b_en) begin
            b_rdata <= {lane3[b_addr], lane2[b_addr], lane1[b_addr], lane0[b_addr]};
            if (b_wstrb[0]) lane0[b_addr] <= b_wdata[7:0];
            if (b_wstrb[1]) lane1[b_addr] <= b_wdata[15:8];
            if (b_wstrb[2]) lane2[b_addr] <= b_wdata[23:16];
            if (b_wstrb[3]) lane3[b_addr] <= b_wdata[31:24];
        end
    end
endmodule

`default_nettype wire
