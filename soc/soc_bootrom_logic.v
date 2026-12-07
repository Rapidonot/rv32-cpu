// soc_bootrom_logic.v - the boot ROM of soc_bootrom.v built from LUTs
// instead of block RAM, for the fallback design without block RAM
// (docs/FPGA.md, "Fallbacks"). Same ports, same contents, same timing: the
// word addressed in one cycle is the output in the next.
`default_nettype none

module soc_bootrom_logic #(
    parameter AW     = 8,           // 2**AW words
    parameter HEX_LO = "build/boot/boot_lo.hex",  // 16-bit hex words: bits 15:0 of each word
    parameter HEX_HI = "build/boot/boot_hi.hex"   // bits 31:16
) (
    input  wire          clk,
    input  wire [AW-1:0] addr,      // word index
    output reg  [31:0]   rdata
);
    (* rom_style = "logic" *) reg [15:0] lo [0:(1<<AW)-1];
    (* rom_style = "logic" *) reg [15:0] hi [0:(1<<AW)-1];

    initial begin
        $readmemh(HEX_LO, lo);
        $readmemh(HEX_HI, hi);
    end

    always @(posedge clk)
        rdata <= {hi[addr], lo[addr]};
endmodule

`default_nettype wire
