// mp_ram.v - main memory for a SoC with several cores: soc/soc_ram.v with
// N instruction ports instead of one (docs/MP.md).
//
// Every core fetches for itself, so the memory is read at N addresses in
// every cycle, beside the one data port the cores share through mp_bus.v.
// The lanes have the names and the behaviour of soc_ram.v's, so that a
// testbench loads either the same way: synchronous read, the data port
// writes a lane or reads it, and an instruction port that reads a lane in
// the cycle it is written gets the complement of the old data in
// simulation (the core must not depend on it; FENCE.I is what makes a
// store visible to a fetch, and between cores that is software's to
// arrange).
//
// This is a memory for simulation. A block RAM has two ports; on an FPGA
// this would be N copies of the memory written together, which nothing
// here has tried to build.
`default_nettype none

module mp_ram #(
    parameter N     = 2,
    parameter WORDS = 4096,
    parameter AW    = 12
) (
    input  wire            clk,
    input  wire [AW*N-1:0] a_addr,      // core i in bits AW*i +: AW
    output reg  [32*N-1:0] a_rdata,
    input  wire            b_en,
    input  wire [AW-1:0]   b_addr,
    input  wire [3:0]      b_wstrb,
    input  wire [31:0]     b_wdata,
    output reg  [31:0]     b_rdata
);
    reg [7:0] lane0 [0:WORDS-1];
    reg [7:0] lane1 [0:WORDS-1];
    reg [7:0] lane2 [0:WORDS-1];
    reg [7:0] lane3 [0:WORDS-1];

    wire [3:0] b_we = b_en ? b_wstrb : 4'b0000;

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : port
            wire [AW-1:0] addr = a_addr[AW*g +: AW];
            wire          same = addr == b_addr;
            always @(posedge clk) begin
                a_rdata[32*g      +: 8] <= (same && b_we[0]) ? ~lane0[addr] : lane0[addr];
                a_rdata[32*g + 8  +: 8] <= (same && b_we[1]) ? ~lane1[addr] : lane1[addr];
                a_rdata[32*g + 16 +: 8] <= (same && b_we[2]) ? ~lane2[addr] : lane2[addr];
                a_rdata[32*g + 24 +: 8] <= (same && b_we[3]) ? ~lane3[addr] : lane3[addr];
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (b_we[0]) lane0[b_addr] <= b_wdata[7:0];   else b_rdata[7:0]   <= lane0[b_addr];
        if (b_we[1]) lane1[b_addr] <= b_wdata[15:8];  else b_rdata[15:8]  <= lane1[b_addr];
        if (b_we[2]) lane2[b_addr] <= b_wdata[23:16]; else b_rdata[23:16] <= lane2[b_addr];
        if (b_we[3]) lane3[b_addr] <= b_wdata[31:24]; else b_rdata[31:24] <= lane3[b_addr];
    end
endmodule

`default_nettype wire
