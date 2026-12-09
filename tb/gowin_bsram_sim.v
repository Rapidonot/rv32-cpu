// gowin_bsram_sim.v - simulation models of the Gowin block RAM cells that
// the board designs use, for simulating the netlist that synthesis writes
// ('make board-gate'). yosys' own cells_sim.v models LUTs, flip-flops, adders
// and LUT RAM but has only empty shells for block RAM.
//
// These models are this project's, written from Gowin's description of the
// cells (UG285, "Gowin BSRAM & SSRAM User Guide") and from the way yosys
// connects them (share/gowin/brams_map.v); they have not been compared with
// Gowin's own simulation library or with hardware. They cover exactly what
// the design uses and stop the simulation on anything else:
//
//   DPB   true dual port, 16,384 bits. Widths 1, 2, 4 and 8 (no byte
//         enables); READ_MODE 0 (no output register); WRITE_MODE 0 (a port
//         that writes keeps its output), 1 (shows the written data) and 2
//         (shows the old data). The address counts bits: for width W its
//         low log2(W) bits are not used.
//   SPX9  single port, 18,432 bits, read only here: width 18, READ_MODE 0;
//         a write stops the simulation. Word n is at address n * 16.
//   DPX9B true dual port, 18,432 bits, width 9 only (at the end of the
//         file; for the fallback design with 2048 x 8 blocks).
//   SP    single port, 16,384 bits, read only, widths up to 8 (at the end;
//         for the board demo's ROM).
//
// In both, CE gates everything, RESET clears the output synchronously, and
// BLKSEL must equal BLK_SEL for the block to respond. INIT_RAM_00 holds the
// lowest-addressed bits. The parameter lists below are generated.
`default_nettype none

module DPB #(
    parameter        READ_MODE0  = 1'b0,
    parameter        READ_MODE1  = 1'b0,
    parameter [1:0]  WRITE_MODE0 = 2'b00,
    parameter [1:0]  WRITE_MODE1 = 2'b00,
    parameter        BIT_WIDTH_0 = 16,
    parameter        BIT_WIDTH_1 = 16,
    parameter [2:0]  BLK_SEL_0   = 3'b000,
    parameter [2:0]  BLK_SEL_1   = 3'b000,
    parameter        RESET_MODE  = "SYNC",
    parameter [255:0] INIT_RAM_00 = 256'd0,
    parameter [255:0] INIT_RAM_01 = 256'd0,
    parameter [255:0] INIT_RAM_02 = 256'd0,
    parameter [255:0] INIT_RAM_03 = 256'd0,
    parameter [255:0] INIT_RAM_04 = 256'd0,
    parameter [255:0] INIT_RAM_05 = 256'd0,
    parameter [255:0] INIT_RAM_06 = 256'd0,
    parameter [255:0] INIT_RAM_07 = 256'd0,
    parameter [255:0] INIT_RAM_08 = 256'd0,
    parameter [255:0] INIT_RAM_09 = 256'd0,
    parameter [255:0] INIT_RAM_0A = 256'd0,
    parameter [255:0] INIT_RAM_0B = 256'd0,
    parameter [255:0] INIT_RAM_0C = 256'd0,
    parameter [255:0] INIT_RAM_0D = 256'd0,
    parameter [255:0] INIT_RAM_0E = 256'd0,
    parameter [255:0] INIT_RAM_0F = 256'd0,
    parameter [255:0] INIT_RAM_10 = 256'd0,
    parameter [255:0] INIT_RAM_11 = 256'd0,
    parameter [255:0] INIT_RAM_12 = 256'd0,
    parameter [255:0] INIT_RAM_13 = 256'd0,
    parameter [255:0] INIT_RAM_14 = 256'd0,
    parameter [255:0] INIT_RAM_15 = 256'd0,
    parameter [255:0] INIT_RAM_16 = 256'd0,
    parameter [255:0] INIT_RAM_17 = 256'd0,
    parameter [255:0] INIT_RAM_18 = 256'd0,
    parameter [255:0] INIT_RAM_19 = 256'd0,
    parameter [255:0] INIT_RAM_1A = 256'd0,
    parameter [255:0] INIT_RAM_1B = 256'd0,
    parameter [255:0] INIT_RAM_1C = 256'd0,
    parameter [255:0] INIT_RAM_1D = 256'd0,
    parameter [255:0] INIT_RAM_1E = 256'd0,
    parameter [255:0] INIT_RAM_1F = 256'd0,
    parameter [255:0] INIT_RAM_20 = 256'd0,
    parameter [255:0] INIT_RAM_21 = 256'd0,
    parameter [255:0] INIT_RAM_22 = 256'd0,
    parameter [255:0] INIT_RAM_23 = 256'd0,
    parameter [255:0] INIT_RAM_24 = 256'd0,
    parameter [255:0] INIT_RAM_25 = 256'd0,
    parameter [255:0] INIT_RAM_26 = 256'd0,
    parameter [255:0] INIT_RAM_27 = 256'd0,
    parameter [255:0] INIT_RAM_28 = 256'd0,
    parameter [255:0] INIT_RAM_29 = 256'd0,
    parameter [255:0] INIT_RAM_2A = 256'd0,
    parameter [255:0] INIT_RAM_2B = 256'd0,
    parameter [255:0] INIT_RAM_2C = 256'd0,
    parameter [255:0] INIT_RAM_2D = 256'd0,
    parameter [255:0] INIT_RAM_2E = 256'd0,
    parameter [255:0] INIT_RAM_2F = 256'd0,
    parameter [255:0] INIT_RAM_30 = 256'd0,
    parameter [255:0] INIT_RAM_31 = 256'd0,
    parameter [255:0] INIT_RAM_32 = 256'd0,
    parameter [255:0] INIT_RAM_33 = 256'd0,
    parameter [255:0] INIT_RAM_34 = 256'd0,
    parameter [255:0] INIT_RAM_35 = 256'd0,
    parameter [255:0] INIT_RAM_36 = 256'd0,
    parameter [255:0] INIT_RAM_37 = 256'd0,
    parameter [255:0] INIT_RAM_38 = 256'd0,
    parameter [255:0] INIT_RAM_39 = 256'd0,
    parameter [255:0] INIT_RAM_3A = 256'd0,
    parameter [255:0] INIT_RAM_3B = 256'd0,
    parameter [255:0] INIT_RAM_3C = 256'd0,
    parameter [255:0] INIT_RAM_3D = 256'd0,
    parameter [255:0] INIT_RAM_3E = 256'd0,
    parameter [255:0] INIT_RAM_3F = 256'd0
) (
    input  wire        CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB,
    input  wire [13:0] ADA, ADB,
    input  wire [2:0]  BLKSELA, BLKSELB,
    input  wire [15:0] DIA, DIB,
    output reg  [15:0] DOA, DOB
);
    reg [16383:0] mem;
    integer       i;

    initial begin
        mem[256*0 +: 256] = INIT_RAM_00;
        mem[256*1 +: 256] = INIT_RAM_01;
        mem[256*2 +: 256] = INIT_RAM_02;
        mem[256*3 +: 256] = INIT_RAM_03;
        mem[256*4 +: 256] = INIT_RAM_04;
        mem[256*5 +: 256] = INIT_RAM_05;
        mem[256*6 +: 256] = INIT_RAM_06;
        mem[256*7 +: 256] = INIT_RAM_07;
        mem[256*8 +: 256] = INIT_RAM_08;
        mem[256*9 +: 256] = INIT_RAM_09;
        mem[256*10 +: 256] = INIT_RAM_0A;
        mem[256*11 +: 256] = INIT_RAM_0B;
        mem[256*12 +: 256] = INIT_RAM_0C;
        mem[256*13 +: 256] = INIT_RAM_0D;
        mem[256*14 +: 256] = INIT_RAM_0E;
        mem[256*15 +: 256] = INIT_RAM_0F;
        mem[256*16 +: 256] = INIT_RAM_10;
        mem[256*17 +: 256] = INIT_RAM_11;
        mem[256*18 +: 256] = INIT_RAM_12;
        mem[256*19 +: 256] = INIT_RAM_13;
        mem[256*20 +: 256] = INIT_RAM_14;
        mem[256*21 +: 256] = INIT_RAM_15;
        mem[256*22 +: 256] = INIT_RAM_16;
        mem[256*23 +: 256] = INIT_RAM_17;
        mem[256*24 +: 256] = INIT_RAM_18;
        mem[256*25 +: 256] = INIT_RAM_19;
        mem[256*26 +: 256] = INIT_RAM_1A;
        mem[256*27 +: 256] = INIT_RAM_1B;
        mem[256*28 +: 256] = INIT_RAM_1C;
        mem[256*29 +: 256] = INIT_RAM_1D;
        mem[256*30 +: 256] = INIT_RAM_1E;
        mem[256*31 +: 256] = INIT_RAM_1F;
        mem[256*32 +: 256] = INIT_RAM_20;
        mem[256*33 +: 256] = INIT_RAM_21;
        mem[256*34 +: 256] = INIT_RAM_22;
        mem[256*35 +: 256] = INIT_RAM_23;
        mem[256*36 +: 256] = INIT_RAM_24;
        mem[256*37 +: 256] = INIT_RAM_25;
        mem[256*38 +: 256] = INIT_RAM_26;
        mem[256*39 +: 256] = INIT_RAM_27;
        mem[256*40 +: 256] = INIT_RAM_28;
        mem[256*41 +: 256] = INIT_RAM_29;
        mem[256*42 +: 256] = INIT_RAM_2A;
        mem[256*43 +: 256] = INIT_RAM_2B;
        mem[256*44 +: 256] = INIT_RAM_2C;
        mem[256*45 +: 256] = INIT_RAM_2D;
        mem[256*46 +: 256] = INIT_RAM_2E;
        mem[256*47 +: 256] = INIT_RAM_2F;
        mem[256*48 +: 256] = INIT_RAM_30;
        mem[256*49 +: 256] = INIT_RAM_31;
        mem[256*50 +: 256] = INIT_RAM_32;
        mem[256*51 +: 256] = INIT_RAM_33;
        mem[256*52 +: 256] = INIT_RAM_34;
        mem[256*53 +: 256] = INIT_RAM_35;
        mem[256*54 +: 256] = INIT_RAM_36;
        mem[256*55 +: 256] = INIT_RAM_37;
        mem[256*56 +: 256] = INIT_RAM_38;
        mem[256*57 +: 256] = INIT_RAM_39;
        mem[256*58 +: 256] = INIT_RAM_3A;
        mem[256*59 +: 256] = INIT_RAM_3B;
        mem[256*60 +: 256] = INIT_RAM_3C;
        mem[256*61 +: 256] = INIT_RAM_3D;
        mem[256*62 +: 256] = INIT_RAM_3E;
        mem[256*63 +: 256] = INIT_RAM_3F;
        DOA = 16'd0;
        DOB = 16'd0;
        if (READ_MODE0 != 1'b0 || READ_MODE1 != 1'b0 || BIT_WIDTH_0 > 8 || BIT_WIDTH_1 > 8) begin
            $display("RESULT ERROR DPB model: configuration not supported (%m)");
            $finish;
        end
    end

    // The bit a port's address points at: the low bits below the width are
    // ignored.
    wire [13:0] offa = ADA & ~(BIT_WIDTH_0 - 1);
    wire [13:0] offb = ADB & ~(BIT_WIDTH_1 - 1);

    always @(posedge CLKA) begin
        if (CEA && BLKSELA == BLK_SEL_0) begin
            if (RESETA) begin
                DOA <= 16'd0;
            end else if (WREA) begin
                for (i = 0; i < BIT_WIDTH_0; i = i + 1) begin
                    if (WRITE_MODE0 == 2'd1) DOA[i] <= DIA[i];
                    if (WRITE_MODE0 == 2'd2) DOA[i] <= mem[offa + i];
                    mem[offa + i] <= DIA[i];
                end
            end else begin
                for (i = 0; i < BIT_WIDTH_0; i = i + 1)
                    DOA[i] <= mem[offa + i];
            end
        end
    end

    always @(posedge CLKB) begin
        if (CEB && BLKSELB == BLK_SEL_1) begin
            if (RESETB) begin
                DOB <= 16'd0;
            end else if (WREB) begin
                for (i = 0; i < BIT_WIDTH_1; i = i + 1) begin
                    if (WRITE_MODE1 == 2'd1) DOB[i] <= DIB[i];
                    if (WRITE_MODE1 == 2'd2) DOB[i] <= mem[offb + i];
                    mem[offb + i] <= DIB[i];
                end
            end else begin
                for (i = 0; i < BIT_WIDTH_1; i = i + 1)
                    DOB[i] <= mem[offb + i];
            end
        end
    end

    // Unused: the output registers of READ_MODE 1.
    wire unused = &{1'b0, OCEA, OCEB};
endmodule

module SPX9 #(
    parameter        READ_MODE  = 1'b0,
    parameter [1:0]  WRITE_MODE = 2'b00,
    parameter        BIT_WIDTH  = 36,
    parameter [2:0]  BLK_SEL    = 3'b000,
    parameter        RESET_MODE = "SYNC",
    parameter [287:0] INIT_RAM_00 = 288'd0,
    parameter [287:0] INIT_RAM_01 = 288'd0,
    parameter [287:0] INIT_RAM_02 = 288'd0,
    parameter [287:0] INIT_RAM_03 = 288'd0,
    parameter [287:0] INIT_RAM_04 = 288'd0,
    parameter [287:0] INIT_RAM_05 = 288'd0,
    parameter [287:0] INIT_RAM_06 = 288'd0,
    parameter [287:0] INIT_RAM_07 = 288'd0,
    parameter [287:0] INIT_RAM_08 = 288'd0,
    parameter [287:0] INIT_RAM_09 = 288'd0,
    parameter [287:0] INIT_RAM_0A = 288'd0,
    parameter [287:0] INIT_RAM_0B = 288'd0,
    parameter [287:0] INIT_RAM_0C = 288'd0,
    parameter [287:0] INIT_RAM_0D = 288'd0,
    parameter [287:0] INIT_RAM_0E = 288'd0,
    parameter [287:0] INIT_RAM_0F = 288'd0,
    parameter [287:0] INIT_RAM_10 = 288'd0,
    parameter [287:0] INIT_RAM_11 = 288'd0,
    parameter [287:0] INIT_RAM_12 = 288'd0,
    parameter [287:0] INIT_RAM_13 = 288'd0,
    parameter [287:0] INIT_RAM_14 = 288'd0,
    parameter [287:0] INIT_RAM_15 = 288'd0,
    parameter [287:0] INIT_RAM_16 = 288'd0,
    parameter [287:0] INIT_RAM_17 = 288'd0,
    parameter [287:0] INIT_RAM_18 = 288'd0,
    parameter [287:0] INIT_RAM_19 = 288'd0,
    parameter [287:0] INIT_RAM_1A = 288'd0,
    parameter [287:0] INIT_RAM_1B = 288'd0,
    parameter [287:0] INIT_RAM_1C = 288'd0,
    parameter [287:0] INIT_RAM_1D = 288'd0,
    parameter [287:0] INIT_RAM_1E = 288'd0,
    parameter [287:0] INIT_RAM_1F = 288'd0,
    parameter [287:0] INIT_RAM_20 = 288'd0,
    parameter [287:0] INIT_RAM_21 = 288'd0,
    parameter [287:0] INIT_RAM_22 = 288'd0,
    parameter [287:0] INIT_RAM_23 = 288'd0,
    parameter [287:0] INIT_RAM_24 = 288'd0,
    parameter [287:0] INIT_RAM_25 = 288'd0,
    parameter [287:0] INIT_RAM_26 = 288'd0,
    parameter [287:0] INIT_RAM_27 = 288'd0,
    parameter [287:0] INIT_RAM_28 = 288'd0,
    parameter [287:0] INIT_RAM_29 = 288'd0,
    parameter [287:0] INIT_RAM_2A = 288'd0,
    parameter [287:0] INIT_RAM_2B = 288'd0,
    parameter [287:0] INIT_RAM_2C = 288'd0,
    parameter [287:0] INIT_RAM_2D = 288'd0,
    parameter [287:0] INIT_RAM_2E = 288'd0,
    parameter [287:0] INIT_RAM_2F = 288'd0,
    parameter [287:0] INIT_RAM_30 = 288'd0,
    parameter [287:0] INIT_RAM_31 = 288'd0,
    parameter [287:0] INIT_RAM_32 = 288'd0,
    parameter [287:0] INIT_RAM_33 = 288'd0,
    parameter [287:0] INIT_RAM_34 = 288'd0,
    parameter [287:0] INIT_RAM_35 = 288'd0,
    parameter [287:0] INIT_RAM_36 = 288'd0,
    parameter [287:0] INIT_RAM_37 = 288'd0,
    parameter [287:0] INIT_RAM_38 = 288'd0,
    parameter [287:0] INIT_RAM_39 = 288'd0,
    parameter [287:0] INIT_RAM_3A = 288'd0,
    parameter [287:0] INIT_RAM_3B = 288'd0,
    parameter [287:0] INIT_RAM_3C = 288'd0,
    parameter [287:0] INIT_RAM_3D = 288'd0,
    parameter [287:0] INIT_RAM_3E = 288'd0,
    parameter [287:0] INIT_RAM_3F = 288'd0
) (
    output reg  [35:0] DO,
    input  wire [35:0] DI,
    input  wire [2:0]  BLKSEL,
    input  wire [13:0] AD,
    input  wire        WRE, CLK, CE, OCE, RESET
);
    reg [18431:0] mem;
    integer       i;

    initial begin
        mem[288*0 +: 288] = INIT_RAM_00;
        mem[288*1 +: 288] = INIT_RAM_01;
        mem[288*2 +: 288] = INIT_RAM_02;
        mem[288*3 +: 288] = INIT_RAM_03;
        mem[288*4 +: 288] = INIT_RAM_04;
        mem[288*5 +: 288] = INIT_RAM_05;
        mem[288*6 +: 288] = INIT_RAM_06;
        mem[288*7 +: 288] = INIT_RAM_07;
        mem[288*8 +: 288] = INIT_RAM_08;
        mem[288*9 +: 288] = INIT_RAM_09;
        mem[288*10 +: 288] = INIT_RAM_0A;
        mem[288*11 +: 288] = INIT_RAM_0B;
        mem[288*12 +: 288] = INIT_RAM_0C;
        mem[288*13 +: 288] = INIT_RAM_0D;
        mem[288*14 +: 288] = INIT_RAM_0E;
        mem[288*15 +: 288] = INIT_RAM_0F;
        mem[288*16 +: 288] = INIT_RAM_10;
        mem[288*17 +: 288] = INIT_RAM_11;
        mem[288*18 +: 288] = INIT_RAM_12;
        mem[288*19 +: 288] = INIT_RAM_13;
        mem[288*20 +: 288] = INIT_RAM_14;
        mem[288*21 +: 288] = INIT_RAM_15;
        mem[288*22 +: 288] = INIT_RAM_16;
        mem[288*23 +: 288] = INIT_RAM_17;
        mem[288*24 +: 288] = INIT_RAM_18;
        mem[288*25 +: 288] = INIT_RAM_19;
        mem[288*26 +: 288] = INIT_RAM_1A;
        mem[288*27 +: 288] = INIT_RAM_1B;
        mem[288*28 +: 288] = INIT_RAM_1C;
        mem[288*29 +: 288] = INIT_RAM_1D;
        mem[288*30 +: 288] = INIT_RAM_1E;
        mem[288*31 +: 288] = INIT_RAM_1F;
        mem[288*32 +: 288] = INIT_RAM_20;
        mem[288*33 +: 288] = INIT_RAM_21;
        mem[288*34 +: 288] = INIT_RAM_22;
        mem[288*35 +: 288] = INIT_RAM_23;
        mem[288*36 +: 288] = INIT_RAM_24;
        mem[288*37 +: 288] = INIT_RAM_25;
        mem[288*38 +: 288] = INIT_RAM_26;
        mem[288*39 +: 288] = INIT_RAM_27;
        mem[288*40 +: 288] = INIT_RAM_28;
        mem[288*41 +: 288] = INIT_RAM_29;
        mem[288*42 +: 288] = INIT_RAM_2A;
        mem[288*43 +: 288] = INIT_RAM_2B;
        mem[288*44 +: 288] = INIT_RAM_2C;
        mem[288*45 +: 288] = INIT_RAM_2D;
        mem[288*46 +: 288] = INIT_RAM_2E;
        mem[288*47 +: 288] = INIT_RAM_2F;
        mem[288*48 +: 288] = INIT_RAM_30;
        mem[288*49 +: 288] = INIT_RAM_31;
        mem[288*50 +: 288] = INIT_RAM_32;
        mem[288*51 +: 288] = INIT_RAM_33;
        mem[288*52 +: 288] = INIT_RAM_34;
        mem[288*53 +: 288] = INIT_RAM_35;
        mem[288*54 +: 288] = INIT_RAM_36;
        mem[288*55 +: 288] = INIT_RAM_37;
        mem[288*56 +: 288] = INIT_RAM_38;
        mem[288*57 +: 288] = INIT_RAM_39;
        mem[288*58 +: 288] = INIT_RAM_3A;
        mem[288*59 +: 288] = INIT_RAM_3B;
        mem[288*60 +: 288] = INIT_RAM_3C;
        mem[288*61 +: 288] = INIT_RAM_3D;
        mem[288*62 +: 288] = INIT_RAM_3E;
        mem[288*63 +: 288] = INIT_RAM_3F;
        DO = 36'd0;
        if (READ_MODE != 1'b0 || BIT_WIDTH != 18) begin
            $display("RESULT ERROR SPX9 model: configuration not supported (%m)");
            $finish;
        end
    end

    wire [14:0] off = {5'd0, AD[13:4]} * 15'd18;

    always @(posedge CLK) begin
        if (CE && BLKSEL == BLK_SEL) begin
            if (RESET) begin
                DO <= 36'd0;
            end else if (WRE) begin
                $display("RESULT ERROR SPX9 model: writing is not supported (%m)");
                $finish;
            end else begin
                for (i = 0; i < 18; i = i + 1)
                    DO[i] <= mem[off + i];
            end
        end
    end

    wire unused = &{1'b0, OCE, DI, AD[3:0]};
endmodule

// DPX9B: true dual port, 18,432 bits, here 9 bits wide (2048 words; the
// fallback design 'banks' uses 8 of the 9). Word n is at address n * 8.
// As DPB otherwise.
module DPX9B #(
    parameter        READ_MODE0  = 1'b0,
    parameter        READ_MODE1  = 1'b0,
    parameter [1:0]  WRITE_MODE0 = 2'b00,
    parameter [1:0]  WRITE_MODE1 = 2'b00,
    parameter        BIT_WIDTH_0 = 18,
    parameter        BIT_WIDTH_1 = 18,
    parameter [2:0]  BLK_SEL_0   = 3'b000,
    parameter [2:0]  BLK_SEL_1   = 3'b000,
    parameter        RESET_MODE  = "SYNC",
    parameter [287:0] INIT_RAM_00 = 288'd0,
    parameter [287:0] INIT_RAM_01 = 288'd0,
    parameter [287:0] INIT_RAM_02 = 288'd0,
    parameter [287:0] INIT_RAM_03 = 288'd0,
    parameter [287:0] INIT_RAM_04 = 288'd0,
    parameter [287:0] INIT_RAM_05 = 288'd0,
    parameter [287:0] INIT_RAM_06 = 288'd0,
    parameter [287:0] INIT_RAM_07 = 288'd0,
    parameter [287:0] INIT_RAM_08 = 288'd0,
    parameter [287:0] INIT_RAM_09 = 288'd0,
    parameter [287:0] INIT_RAM_0A = 288'd0,
    parameter [287:0] INIT_RAM_0B = 288'd0,
    parameter [287:0] INIT_RAM_0C = 288'd0,
    parameter [287:0] INIT_RAM_0D = 288'd0,
    parameter [287:0] INIT_RAM_0E = 288'd0,
    parameter [287:0] INIT_RAM_0F = 288'd0,
    parameter [287:0] INIT_RAM_10 = 288'd0,
    parameter [287:0] INIT_RAM_11 = 288'd0,
    parameter [287:0] INIT_RAM_12 = 288'd0,
    parameter [287:0] INIT_RAM_13 = 288'd0,
    parameter [287:0] INIT_RAM_14 = 288'd0,
    parameter [287:0] INIT_RAM_15 = 288'd0,
    parameter [287:0] INIT_RAM_16 = 288'd0,
    parameter [287:0] INIT_RAM_17 = 288'd0,
    parameter [287:0] INIT_RAM_18 = 288'd0,
    parameter [287:0] INIT_RAM_19 = 288'd0,
    parameter [287:0] INIT_RAM_1A = 288'd0,
    parameter [287:0] INIT_RAM_1B = 288'd0,
    parameter [287:0] INIT_RAM_1C = 288'd0,
    parameter [287:0] INIT_RAM_1D = 288'd0,
    parameter [287:0] INIT_RAM_1E = 288'd0,
    parameter [287:0] INIT_RAM_1F = 288'd0,
    parameter [287:0] INIT_RAM_20 = 288'd0,
    parameter [287:0] INIT_RAM_21 = 288'd0,
    parameter [287:0] INIT_RAM_22 = 288'd0,
    parameter [287:0] INIT_RAM_23 = 288'd0,
    parameter [287:0] INIT_RAM_24 = 288'd0,
    parameter [287:0] INIT_RAM_25 = 288'd0,
    parameter [287:0] INIT_RAM_26 = 288'd0,
    parameter [287:0] INIT_RAM_27 = 288'd0,
    parameter [287:0] INIT_RAM_28 = 288'd0,
    parameter [287:0] INIT_RAM_29 = 288'd0,
    parameter [287:0] INIT_RAM_2A = 288'd0,
    parameter [287:0] INIT_RAM_2B = 288'd0,
    parameter [287:0] INIT_RAM_2C = 288'd0,
    parameter [287:0] INIT_RAM_2D = 288'd0,
    parameter [287:0] INIT_RAM_2E = 288'd0,
    parameter [287:0] INIT_RAM_2F = 288'd0,
    parameter [287:0] INIT_RAM_30 = 288'd0,
    parameter [287:0] INIT_RAM_31 = 288'd0,
    parameter [287:0] INIT_RAM_32 = 288'd0,
    parameter [287:0] INIT_RAM_33 = 288'd0,
    parameter [287:0] INIT_RAM_34 = 288'd0,
    parameter [287:0] INIT_RAM_35 = 288'd0,
    parameter [287:0] INIT_RAM_36 = 288'd0,
    parameter [287:0] INIT_RAM_37 = 288'd0,
    parameter [287:0] INIT_RAM_38 = 288'd0,
    parameter [287:0] INIT_RAM_39 = 288'd0,
    parameter [287:0] INIT_RAM_3A = 288'd0,
    parameter [287:0] INIT_RAM_3B = 288'd0,
    parameter [287:0] INIT_RAM_3C = 288'd0,
    parameter [287:0] INIT_RAM_3D = 288'd0,
    parameter [287:0] INIT_RAM_3E = 288'd0,
    parameter [287:0] INIT_RAM_3F = 288'd0
) (
    input  wire        CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB,
    input  wire [13:0] ADA, ADB,
    input  wire [2:0]  BLKSELA, BLKSELB,
    input  wire [17:0] DIA, DIB,
    output reg  [17:0] DOA, DOB
);
    reg [18431:0] mem;
    integer       i;

    initial begin
        mem[288*0 +: 288] = INIT_RAM_00;
        mem[288*1 +: 288] = INIT_RAM_01;
        mem[288*2 +: 288] = INIT_RAM_02;
        mem[288*3 +: 288] = INIT_RAM_03;
        mem[288*4 +: 288] = INIT_RAM_04;
        mem[288*5 +: 288] = INIT_RAM_05;
        mem[288*6 +: 288] = INIT_RAM_06;
        mem[288*7 +: 288] = INIT_RAM_07;
        mem[288*8 +: 288] = INIT_RAM_08;
        mem[288*9 +: 288] = INIT_RAM_09;
        mem[288*10 +: 288] = INIT_RAM_0A;
        mem[288*11 +: 288] = INIT_RAM_0B;
        mem[288*12 +: 288] = INIT_RAM_0C;
        mem[288*13 +: 288] = INIT_RAM_0D;
        mem[288*14 +: 288] = INIT_RAM_0E;
        mem[288*15 +: 288] = INIT_RAM_0F;
        mem[288*16 +: 288] = INIT_RAM_10;
        mem[288*17 +: 288] = INIT_RAM_11;
        mem[288*18 +: 288] = INIT_RAM_12;
        mem[288*19 +: 288] = INIT_RAM_13;
        mem[288*20 +: 288] = INIT_RAM_14;
        mem[288*21 +: 288] = INIT_RAM_15;
        mem[288*22 +: 288] = INIT_RAM_16;
        mem[288*23 +: 288] = INIT_RAM_17;
        mem[288*24 +: 288] = INIT_RAM_18;
        mem[288*25 +: 288] = INIT_RAM_19;
        mem[288*26 +: 288] = INIT_RAM_1A;
        mem[288*27 +: 288] = INIT_RAM_1B;
        mem[288*28 +: 288] = INIT_RAM_1C;
        mem[288*29 +: 288] = INIT_RAM_1D;
        mem[288*30 +: 288] = INIT_RAM_1E;
        mem[288*31 +: 288] = INIT_RAM_1F;
        mem[288*32 +: 288] = INIT_RAM_20;
        mem[288*33 +: 288] = INIT_RAM_21;
        mem[288*34 +: 288] = INIT_RAM_22;
        mem[288*35 +: 288] = INIT_RAM_23;
        mem[288*36 +: 288] = INIT_RAM_24;
        mem[288*37 +: 288] = INIT_RAM_25;
        mem[288*38 +: 288] = INIT_RAM_26;
        mem[288*39 +: 288] = INIT_RAM_27;
        mem[288*40 +: 288] = INIT_RAM_28;
        mem[288*41 +: 288] = INIT_RAM_29;
        mem[288*42 +: 288] = INIT_RAM_2A;
        mem[288*43 +: 288] = INIT_RAM_2B;
        mem[288*44 +: 288] = INIT_RAM_2C;
        mem[288*45 +: 288] = INIT_RAM_2D;
        mem[288*46 +: 288] = INIT_RAM_2E;
        mem[288*47 +: 288] = INIT_RAM_2F;
        mem[288*48 +: 288] = INIT_RAM_30;
        mem[288*49 +: 288] = INIT_RAM_31;
        mem[288*50 +: 288] = INIT_RAM_32;
        mem[288*51 +: 288] = INIT_RAM_33;
        mem[288*52 +: 288] = INIT_RAM_34;
        mem[288*53 +: 288] = INIT_RAM_35;
        mem[288*54 +: 288] = INIT_RAM_36;
        mem[288*55 +: 288] = INIT_RAM_37;
        mem[288*56 +: 288] = INIT_RAM_38;
        mem[288*57 +: 288] = INIT_RAM_39;
        mem[288*58 +: 288] = INIT_RAM_3A;
        mem[288*59 +: 288] = INIT_RAM_3B;
        mem[288*60 +: 288] = INIT_RAM_3C;
        mem[288*61 +: 288] = INIT_RAM_3D;
        mem[288*62 +: 288] = INIT_RAM_3E;
        mem[288*63 +: 288] = INIT_RAM_3F;
        DOA = 18'd0;
        DOB = 18'd0;
        if (READ_MODE0 != 1'b0 || READ_MODE1 != 1'b0 || BIT_WIDTH_0 != 9 || BIT_WIDTH_1 != 9) begin
            $display("RESULT ERROR DPX9B model: configuration not supported (%m)");
            $finish;
        end
    end

    wire [14:0] offa = {4'd0, ADA[13:3]} * 15'd9;
    wire [14:0] offb = {4'd0, ADB[13:3]} * 15'd9;

    always @(posedge CLKA) begin
        if (CEA && BLKSELA == BLK_SEL_0) begin
            if (RESETA) begin
                DOA <= 18'd0;
            end else if (WREA) begin
                for (i = 0; i < 9; i = i + 1) begin
                    if (WRITE_MODE0 == 2'd1) DOA[i] <= DIA[i];
                    if (WRITE_MODE0 == 2'd2) DOA[i] <= mem[offa + i];
                    mem[offa + i] <= DIA[i];
                end
            end else begin
                for (i = 0; i < 9; i = i + 1)
                    DOA[i] <= mem[offa + i];
            end
        end
    end

    always @(posedge CLKB) begin
        if (CEB && BLKSELB == BLK_SEL_1) begin
            if (RESETB) begin
                DOB <= 18'd0;
            end else if (WREB) begin
                for (i = 0; i < 9; i = i + 1) begin
                    if (WRITE_MODE1 == 2'd1) DOB[i] <= DIB[i];
                    if (WRITE_MODE1 == 2'd2) DOB[i] <= mem[offb + i];
                    mem[offb + i] <= DIB[i];
                end
            end else begin
                for (i = 0; i < 9; i = i + 1)
                    DOB[i] <= mem[offb + i];
            end
        end
    end

    wire unused = &{1'b0, OCEA, OCEB, DIA[17:9], DIB[17:9], ADA[2:0], ADB[2:0]};
endmodule

// SP: single port, 16,384 bits, read only here (the board demo's ROM,
// fpga/tangnano9k/tn9k_demo.v, is built from it): widths up to 8,
// READ_MODE 0; a write stops the simulation. The address counts bits, as
// in DPB.
module SP #(
    parameter        READ_MODE  = 1'b0,
    parameter [1:0]  WRITE_MODE = 2'b00,
    parameter        BIT_WIDTH  = 32,
    parameter [2:0]  BLK_SEL    = 3'b000,
    parameter        RESET_MODE = "SYNC",
    parameter [255:0] INIT_RAM_00 = 256'd0,
    parameter [255:0] INIT_RAM_01 = 256'd0,
    parameter [255:0] INIT_RAM_02 = 256'd0,
    parameter [255:0] INIT_RAM_03 = 256'd0,
    parameter [255:0] INIT_RAM_04 = 256'd0,
    parameter [255:0] INIT_RAM_05 = 256'd0,
    parameter [255:0] INIT_RAM_06 = 256'd0,
    parameter [255:0] INIT_RAM_07 = 256'd0,
    parameter [255:0] INIT_RAM_08 = 256'd0,
    parameter [255:0] INIT_RAM_09 = 256'd0,
    parameter [255:0] INIT_RAM_0A = 256'd0,
    parameter [255:0] INIT_RAM_0B = 256'd0,
    parameter [255:0] INIT_RAM_0C = 256'd0,
    parameter [255:0] INIT_RAM_0D = 256'd0,
    parameter [255:0] INIT_RAM_0E = 256'd0,
    parameter [255:0] INIT_RAM_0F = 256'd0,
    parameter [255:0] INIT_RAM_10 = 256'd0,
    parameter [255:0] INIT_RAM_11 = 256'd0,
    parameter [255:0] INIT_RAM_12 = 256'd0,
    parameter [255:0] INIT_RAM_13 = 256'd0,
    parameter [255:0] INIT_RAM_14 = 256'd0,
    parameter [255:0] INIT_RAM_15 = 256'd0,
    parameter [255:0] INIT_RAM_16 = 256'd0,
    parameter [255:0] INIT_RAM_17 = 256'd0,
    parameter [255:0] INIT_RAM_18 = 256'd0,
    parameter [255:0] INIT_RAM_19 = 256'd0,
    parameter [255:0] INIT_RAM_1A = 256'd0,
    parameter [255:0] INIT_RAM_1B = 256'd0,
    parameter [255:0] INIT_RAM_1C = 256'd0,
    parameter [255:0] INIT_RAM_1D = 256'd0,
    parameter [255:0] INIT_RAM_1E = 256'd0,
    parameter [255:0] INIT_RAM_1F = 256'd0,
    parameter [255:0] INIT_RAM_20 = 256'd0,
    parameter [255:0] INIT_RAM_21 = 256'd0,
    parameter [255:0] INIT_RAM_22 = 256'd0,
    parameter [255:0] INIT_RAM_23 = 256'd0,
    parameter [255:0] INIT_RAM_24 = 256'd0,
    parameter [255:0] INIT_RAM_25 = 256'd0,
    parameter [255:0] INIT_RAM_26 = 256'd0,
    parameter [255:0] INIT_RAM_27 = 256'd0,
    parameter [255:0] INIT_RAM_28 = 256'd0,
    parameter [255:0] INIT_RAM_29 = 256'd0,
    parameter [255:0] INIT_RAM_2A = 256'd0,
    parameter [255:0] INIT_RAM_2B = 256'd0,
    parameter [255:0] INIT_RAM_2C = 256'd0,
    parameter [255:0] INIT_RAM_2D = 256'd0,
    parameter [255:0] INIT_RAM_2E = 256'd0,
    parameter [255:0] INIT_RAM_2F = 256'd0,
    parameter [255:0] INIT_RAM_30 = 256'd0,
    parameter [255:0] INIT_RAM_31 = 256'd0,
    parameter [255:0] INIT_RAM_32 = 256'd0,
    parameter [255:0] INIT_RAM_33 = 256'd0,
    parameter [255:0] INIT_RAM_34 = 256'd0,
    parameter [255:0] INIT_RAM_35 = 256'd0,
    parameter [255:0] INIT_RAM_36 = 256'd0,
    parameter [255:0] INIT_RAM_37 = 256'd0,
    parameter [255:0] INIT_RAM_38 = 256'd0,
    parameter [255:0] INIT_RAM_39 = 256'd0,
    parameter [255:0] INIT_RAM_3A = 256'd0,
    parameter [255:0] INIT_RAM_3B = 256'd0,
    parameter [255:0] INIT_RAM_3C = 256'd0,
    parameter [255:0] INIT_RAM_3D = 256'd0,
    parameter [255:0] INIT_RAM_3E = 256'd0,
    parameter [255:0] INIT_RAM_3F = 256'd0
) (
    output reg  [31:0] DO,
    input  wire [31:0] DI,
    input  wire [2:0]  BLKSEL,
    input  wire [13:0] AD,
    input  wire        WRE, CLK, CE, OCE, RESET
);
    reg [16383:0] mem;
    integer       i;

    initial begin
        mem[256*0 +: 256] = INIT_RAM_00;
        mem[256*1 +: 256] = INIT_RAM_01;
        mem[256*2 +: 256] = INIT_RAM_02;
        mem[256*3 +: 256] = INIT_RAM_03;
        mem[256*4 +: 256] = INIT_RAM_04;
        mem[256*5 +: 256] = INIT_RAM_05;
        mem[256*6 +: 256] = INIT_RAM_06;
        mem[256*7 +: 256] = INIT_RAM_07;
        mem[256*8 +: 256] = INIT_RAM_08;
        mem[256*9 +: 256] = INIT_RAM_09;
        mem[256*10 +: 256] = INIT_RAM_0A;
        mem[256*11 +: 256] = INIT_RAM_0B;
        mem[256*12 +: 256] = INIT_RAM_0C;
        mem[256*13 +: 256] = INIT_RAM_0D;
        mem[256*14 +: 256] = INIT_RAM_0E;
        mem[256*15 +: 256] = INIT_RAM_0F;
        mem[256*16 +: 256] = INIT_RAM_10;
        mem[256*17 +: 256] = INIT_RAM_11;
        mem[256*18 +: 256] = INIT_RAM_12;
        mem[256*19 +: 256] = INIT_RAM_13;
        mem[256*20 +: 256] = INIT_RAM_14;
        mem[256*21 +: 256] = INIT_RAM_15;
        mem[256*22 +: 256] = INIT_RAM_16;
        mem[256*23 +: 256] = INIT_RAM_17;
        mem[256*24 +: 256] = INIT_RAM_18;
        mem[256*25 +: 256] = INIT_RAM_19;
        mem[256*26 +: 256] = INIT_RAM_1A;
        mem[256*27 +: 256] = INIT_RAM_1B;
        mem[256*28 +: 256] = INIT_RAM_1C;
        mem[256*29 +: 256] = INIT_RAM_1D;
        mem[256*30 +: 256] = INIT_RAM_1E;
        mem[256*31 +: 256] = INIT_RAM_1F;
        mem[256*32 +: 256] = INIT_RAM_20;
        mem[256*33 +: 256] = INIT_RAM_21;
        mem[256*34 +: 256] = INIT_RAM_22;
        mem[256*35 +: 256] = INIT_RAM_23;
        mem[256*36 +: 256] = INIT_RAM_24;
        mem[256*37 +: 256] = INIT_RAM_25;
        mem[256*38 +: 256] = INIT_RAM_26;
        mem[256*39 +: 256] = INIT_RAM_27;
        mem[256*40 +: 256] = INIT_RAM_28;
        mem[256*41 +: 256] = INIT_RAM_29;
        mem[256*42 +: 256] = INIT_RAM_2A;
        mem[256*43 +: 256] = INIT_RAM_2B;
        mem[256*44 +: 256] = INIT_RAM_2C;
        mem[256*45 +: 256] = INIT_RAM_2D;
        mem[256*46 +: 256] = INIT_RAM_2E;
        mem[256*47 +: 256] = INIT_RAM_2F;
        mem[256*48 +: 256] = INIT_RAM_30;
        mem[256*49 +: 256] = INIT_RAM_31;
        mem[256*50 +: 256] = INIT_RAM_32;
        mem[256*51 +: 256] = INIT_RAM_33;
        mem[256*52 +: 256] = INIT_RAM_34;
        mem[256*53 +: 256] = INIT_RAM_35;
        mem[256*54 +: 256] = INIT_RAM_36;
        mem[256*55 +: 256] = INIT_RAM_37;
        mem[256*56 +: 256] = INIT_RAM_38;
        mem[256*57 +: 256] = INIT_RAM_39;
        mem[256*58 +: 256] = INIT_RAM_3A;
        mem[256*59 +: 256] = INIT_RAM_3B;
        mem[256*60 +: 256] = INIT_RAM_3C;
        mem[256*61 +: 256] = INIT_RAM_3D;
        mem[256*62 +: 256] = INIT_RAM_3E;
        mem[256*63 +: 256] = INIT_RAM_3F;
        DO = 32'd0;
        if (READ_MODE != 1'b0 || BIT_WIDTH > 8) begin
            $display("RESULT ERROR SP model: configuration not supported (%m)");
            $finish;
        end
    end

    wire [13:0] off = AD & ~(BIT_WIDTH - 1);

    always @(posedge CLK) begin
        if (CE && BLKSEL == BLK_SEL) begin
            if (RESET) begin
                DO <= 32'd0;
            end else if (WRE) begin
                $display("RESULT ERROR SP model: writing is not supported (%m)");
                $finish;
            end else begin
                for (i = 0; i < BIT_WIDTH; i = i + 1)
                    DO[i] <= mem[off + i];
            end
        end
    end

    wire unused = &{1'b0, OCE, DI, WRITE_MODE};
endmodule

`default_nettype wire
