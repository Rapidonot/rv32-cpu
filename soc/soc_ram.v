// soc_ram.v - main memory: one array per byte lane, two ports, synchronous
// read. Written so that yosys infers Gowin block RAM from it, in a
// configuration that is known to work on the Tang Nano 9K with the open
// tools (docs/FPGA.md, "Block RAM", has the sources for each point):
//
//   - Each lane is its own 8-bit memory with one write enable. The block
//     RAM's byte enables are not used: they are reported broken on this
//     device with the open tools.
//   - Both ports read in every cycle; there is no read enable. Narrow block
//     RAMs are reported not to hold their output while disabled. Whoever
//     uses the read data takes it in the cycle after the request and not
//     later.
//   - The data port either writes a lane or reads it, never both in one
//     cycle (the block RAM's "no change" write mode): a lane that is being
//     written keeps its previous read data.
//   - If the instruction port reads the word that the data port writes in
//     the same cycle, the read data is not defined (no_rw_check: without
//     it yosys would build every lane twice). A program can only notice if
//     it executes an instruction in the cycle in which it stores to it,
//     that is, without the FENCE.I that the architecture requires. In
//     simulation such a read returns the complement of the old data, so
//     that a design that depends on it fails its tests.
`default_nettype none

module soc_ram #(
    parameter WORDS = 4096,         // size in 32-bit words
    parameter AW    = 12            // address bits: WORDS <= 2**AW
) (
    input  wire          clk,
    // Port A: instruction fetch.
    input  wire [AW-1:0] a_addr,    // word index
    output reg  [31:0]   a_rdata,
    // Port B: data.
    input  wire          b_en,      // without it nothing is written
    input  wire [AW-1:0] b_addr,
    input  wire [3:0]    b_wstrb,
    input  wire [31:0]   b_wdata,
    output reg  [31:0]   b_rdata
);
    (* no_rw_check *) reg [7:0] lane0 [0:WORDS-1];
    (* no_rw_check *) reg [7:0] lane1 [0:WORDS-1];
    (* no_rw_check *) reg [7:0] lane2 [0:WORDS-1];
    (* no_rw_check *) reg [7:0] lane3 [0:WORDS-1];

    wire [3:0] b_we = b_en ? b_wstrb : 4'b0000;

    always @(posedge clk) begin
        a_rdata <= {lane3[a_addr], lane2[a_addr], lane1[a_addr], lane0[a_addr]};
`ifndef SYNTHESIS
        // See the header: a read of a lane that is written in this cycle.
        if (a_addr == b_addr) begin
            if (b_we[0]) a_rdata[7:0]   <= ~lane0[a_addr];
            if (b_we[1]) a_rdata[15:8]  <= ~lane1[a_addr];
            if (b_we[2]) a_rdata[23:16] <= ~lane2[a_addr];
            if (b_we[3]) a_rdata[31:24] <= ~lane3[a_addr];
        end
`endif
    end

    always @(posedge clk) begin
        if (b_we[0]) lane0[b_addr] <= b_wdata[7:0];   else b_rdata[7:0]   <= lane0[b_addr];
        if (b_we[1]) lane1[b_addr] <= b_wdata[15:8];  else b_rdata[15:8]  <= lane1[b_addr];
        if (b_we[2]) lane2[b_addr] <= b_wdata[23:16]; else b_rdata[23:16] <= lane2[b_addr];
        if (b_we[3]) lane3[b_addr] <= b_wdata[31:24]; else b_rdata[31:24] <= lane3[b_addr];
    end
endmodule

`default_nettype wire
