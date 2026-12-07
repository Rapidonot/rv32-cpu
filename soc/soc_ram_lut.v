// soc_ram_lut.v - main memory, fallback 2: no block RAM at all.
//
// For a board on which block RAM does not work whatever its shape. The
// memory is LUT RAM (written on the clock, read without one) with the
// read data registered, so that it has the timing of soc_ram.v. The FPGA
// has 270 LUT RAM cells of 16 x 4 bits, the processor's registers take 32
// of them, and a memory with two read ports takes two cells per 64 bits:
// 128 words (512 bytes) use 128 cells. That is enough for the bootloader
// to load a program of a few hundred bytes, which is all this is for.
`default_nettype none

module soc_ram_lut #(
    parameter WORDS = 128,          // size in 32-bit words
    parameter AW    = 7             // address bits: WORDS <= 2**AW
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
    (* ram_style = "distributed" *) reg [7:0] lane0 [0:WORDS-1];
    (* ram_style = "distributed" *) reg [7:0] lane1 [0:WORDS-1];
    (* ram_style = "distributed" *) reg [7:0] lane2 [0:WORDS-1];
    (* ram_style = "distributed" *) reg [7:0] lane3 [0:WORDS-1];

    wire [3:0] b_we = b_en ? b_wstrb : 4'b0000;

    always @(posedge clk) begin
        a_rdata <= {lane3[a_addr], lane2[a_addr], lane1[a_addr], lane0[a_addr]};
        b_rdata <= {lane3[b_addr], lane2[b_addr], lane1[b_addr], lane0[b_addr]};
        if (b_we[0]) lane0[b_addr] <= b_wdata[7:0];
        if (b_we[1]) lane1[b_addr] <= b_wdata[15:8];
        if (b_we[2]) lane2[b_addr] <= b_wdata[23:16];
        if (b_we[3]) lane3[b_addr] <= b_wdata[31:24];
    end
endmodule

`default_nettype wire
