// soc_bootrom.v - read-only memory for the bootloader, one read port,
// synchronous read in every cycle (no enable: see soc_ram.v).
//
// The contents are kept as two memories of 16-bit words, the low and the
// high half of each 32-bit word. That is deliberate: on the Tang Nano 9K
// with the open tools, block RAM of width 16 is the configuration without
// reported problems for read-only use (docs/FPGA.md, "Block RAM").
`default_nettype none

module soc_bootrom #(
    parameter AW     = 8,           // 2**AW words
    parameter HEX_LO = "build/boot/boot_lo.hex",  // 16-bit hex words: bits 15:0 of each word
    parameter HEX_HI = "build/boot/boot_hi.hex"   // bits 31:16
) (
    input  wire          clk,
    input  wire [AW-1:0] addr,      // word index
    output reg  [31:0]   rdata
);
    reg [15:0] lo [0:(1<<AW)-1];
    reg [15:0] hi [0:(1<<AW)-1];

    initial begin
        $readmemh(HEX_LO, lo);
        $readmemh(HEX_HI, hi);
    end

    always @(posedge clk)
        rdata <= {hi[addr], lo[addr]};
endmodule

`default_nettype wire
