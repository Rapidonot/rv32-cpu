// soc_ram_banks.v - main memory, fallback 1: the same memory as soc_ram.v
// for the processor, built from blocks of 2048 x 8 bits.
//
// soc_ram.v leaves the shape of the block RAMs to yosys, which makes
// 8192 x 2 bit blocks of it. The open tools' hardware tests on the Tang
// Nano 9K cover true dual-port blocks 8 and 9 bits wide, not 2. If the
// board's RAM misbehaves, this is the first thing to try: each byte lane is
// split into banks of 2048 bytes, each bank a memory of its own, so that
// every block RAM is the tested 2048 x 8. As in soc_ram.v: both ports read
// in every cycle, nothing is disabled, no byte enables, and a bank that is
// written keeps its previous read data on the writing port.
//
// The upper address bits, a cycle late, pick the bank whose output is the
// read data. Unlike soc_ram.v, the read data of the data port after a
// write is therefore not "what it was": it is whatever the addressed bank
// last read. The processor never looks at read data after a write.
// WORDS must be a multiple of 2048 and at least 4096.
`default_nettype none

module soc_ram_banks #(
    parameter WORDS = 8192,         // size in 32-bit words
    parameter AW    = 13            // address bits: WORDS <= 2**AW
) (
    input  wire          clk,
    // Port A: instruction fetch.
    input  wire [AW-1:0] a_addr,    // word index
    output wire [31:0]   a_rdata,
    // Port B: data.
    input  wire          b_en,      // without it nothing is written
    input  wire [AW-1:0] b_addr,
    input  wire [3:0]    b_wstrb,
    input  wire [31:0]   b_wdata,
    output wire [31:0]   b_rdata
);
    localparam BANKS = WORDS / 2048;

    wire [3:0]     b_we   = b_en ? b_wstrb : 4'b0000;
    wire [AW-12:0] a_bank = a_addr[AW-1:11];
    wire [AW-12:0] b_bank = b_addr[AW-1:11];
    reg  [AW-12:0] a_bank_q, b_bank_q;
    always @(posedge clk) begin
        a_bank_q <= a_bank;
        b_bank_q <= b_bank;
    end

    wire [32*BANKS-1:0] a_q, b_q;
    genvar k, l;
    generate
        for (k = 0; k < BANKS; k = k + 1) begin : bank
            for (l = 0; l < 4; l = l + 1) begin : lane
                (* no_rw_check *) reg [7:0] mem [0:2047];
                reg  [7:0] qa, qb;
                wire       we = b_we[l] && b_bank == k;
                always @(posedge clk)
                    qa <= mem[a_addr[10:0]];
                always @(posedge clk) begin
                    if (we) mem[b_addr[10:0]] <= b_wdata[8*l +: 8];
                    else    qb                <= mem[b_addr[10:0]];
                end
                assign a_q[32*k + 8*l +: 8] = qa;
                assign b_q[32*k + 8*l +: 8] = qb;
            end
        end
    endgenerate

    assign a_rdata = a_q[32*a_bank_q +: 32];
    assign b_rdata = b_q[32*b_bank_q +: 32];
endmodule

`default_nettype wire
