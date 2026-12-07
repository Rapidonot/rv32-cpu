// gowin_video_sim.v - this project's simulation models of the Gowin
// primitives in fpga/tangnano9k/tn9k_video_top.v: rPLL, CLKDIV, OSER10 and
// ELVDS_OBUF. yosys ships empty shells for the first three.
//
// They are models of what the design needs from those cells, written from
// Gowin's descriptions of them, not copies of the silicon:
//
//   rPLL    A simulation driven by one clock cannot multiply a frequency,
//           so the testbench (tb/tb_vboard.v) owns the fast clock and
//           derives the board's 27 MHz from it; this model hands the fast
//           clock out as CLKOUT. It checks that the parameters ask for
//           exactly five times the input, raises LOCK after 64 fast
//           cycles, and reports an error otherwise.
//   CLKDIV  Divides by DIV_MODE (5 here): high for 5 of 10 half-cycles.
//           Held low while RESETN is low.
//   OSER10  Takes ten bits on each rising edge of PCLK and sends them, D0
//           first, one per edge of FCLK (both edges). How many clock cycles
//           the real cell delays the data is not modelled; a receiver finds
//           the word boundary from the data, as tb/tmds_monitor.v does.
//   ELVDS_OBUF  O = I, OB = not I.
//
// What these models cannot show is in docs/FPGA.md, "Video".
`default_nettype none

// These modules carry the real cells' names, ports and parameters, most of
// which a model has no use for, and share one file.
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off DECLFILENAME */

module rPLL (
    input  wire       CLKIN,
    input  wire       CLKFB,
    input  wire       RESET,
    input  wire       RESET_P,
    input  wire [5:0] FBDSEL,
    input  wire [5:0] IDSEL,
    input  wire [5:0] ODSEL,
    input  wire [3:0] PSDA,
    input  wire [3:0] DUTYDA,
    input  wire [3:0] FDLY,
    output wire       CLKOUT,
    output wire       LOCK,
    output wire       CLKOUTP,
    output wire       CLKOUTD,
    output wire       CLKOUTD3
);
    parameter FCLKIN = "100.0";
    parameter DYN_IDIV_SEL = "false";
    parameter IDIV_SEL = 0;
    parameter DYN_FBDIV_SEL = "false";
    parameter FBDIV_SEL = 0;
    parameter DYN_ODIV_SEL = "false";
    parameter ODIV_SEL = 8;
    parameter PSDA_SEL = "0000";
    parameter DYN_DA_EN = "false";
    parameter DUTYDA_SEL = "1000";
    parameter CLKOUT_FT_DIR = 1'b1;
    parameter CLKOUTP_FT_DIR = 1'b1;
    parameter CLKOUT_DLY_STEP = 0;
    parameter CLKOUTP_DLY_STEP = 0;
    parameter CLKFB_SEL = "internal";
    parameter CLKOUT_BYPASS = "false";
    parameter CLKOUTP_BYPASS = "false";
    parameter CLKOUTD_BYPASS = "false";
    parameter DYN_SDIV_SEL = 2;
    parameter CLKOUTD_SRC = "CLKOUT";
    parameter CLKOUTD3_SRC = "CLKOUT";
    parameter DEVICE = "GW1N-1";

    // The testbench's fast clock: tb_vboard is the simulation top. ('make
    // lint' checks the board's top level without a testbench and defines
    // VIDEO_LINT; nothing is simulated that way.)
`ifdef VIDEO_LINT
    wire fast = CLKIN;
`else
    wire fast = tb_vboard.fast;
`endif

    reg [6:0] count;
    reg       seen_in;              // CLKIN has been seen high
    initial begin
        count   = 7'd0;
        seen_in = 1'b0;
        if ((FBDIV_SEL + 1) != 5 * (IDIV_SEL + 1)) begin
            $display("RESULT ERROR rPLL model: parameters do not multiply by 5");
            $finish;
        end
    end
    always @(posedge fast) begin
        if (CLKIN)
            seen_in <= 1'b1;
        if (RESET || RESET_P)
            count <= 7'd0;
        else if (seen_in && !count[6])
            count <= count + 7'd1;
    end

    assign CLKOUT   = fast;
    assign LOCK     = count[6];
    assign CLKOUTP  = fast;
    assign CLKOUTD  = 1'b0;
    assign CLKOUTD3 = 1'b0;

    // Unused in this model.
    wire _unused = &{1'b0, CLKFB, FBDSEL, IDSEL, ODSEL, PSDA, DUTYDA, FDLY};
endmodule

module CLKDIV (
    input  wire HCLKIN,
    input  wire RESETN,
    input  wire CALIB,
    output reg  CLKOUT
);
    parameter DIV_MODE = "2";
    parameter GSREN = "false";

    // Half-cycles of HCLKIN per half-cycle of CLKOUT.
    localparam [3:0] N = (DIV_MODE == "5") ? 4'd5 : (DIV_MODE == "4") ? 4'd4 :
                         (DIV_MODE == "8") ? 4'd8 : (DIV_MODE == "2") ? 4'd2 : 4'd0;
    reg [3:0] count;
    initial begin
        CLKOUT = 1'b0;
        count  = 4'd0;
        if (N == 4'd0) begin
            $display("RESULT ERROR CLKDIV model: this DIV_MODE is not modelled");
            $finish;
        end
    end
    always @(posedge HCLKIN or negedge HCLKIN) begin
        if (!RESETN) begin
            CLKOUT <= 1'b0;
            count  <= 4'd0;
        end else if (count == N - 4'd1) begin
            CLKOUT <= !CLKOUT;
            count  <= 4'd0;
        end else begin
            count <= count + 4'd1;
        end
    end

    wire _unused = &{1'b0, CALIB};
endmodule

module OSER10 (
    input  wire D9, D8, D7, D6, D5, D4, D3, D2, D1, D0,
    input  wire FCLK,
    input  wire PCLK,
    input  wire RESET,
    output wire Q
);
    parameter GSREN = "false";
    parameter LSREN = "true";

    reg [9:0] hold, shift;
    reg       pclk_q;
    initial begin
        hold   = 10'd0;
        shift  = 10'd0;
        pclk_q = 1'b0;
    end

    always @(posedge PCLK)
        hold <= {D9, D8, D7, D6, D5, D4, D3, D2, D1, D0};

    // On the first fast edge that sees PCLK high the word taken at that
    // rising edge starts to go out; nine more edges send the rest.
    always @(posedge FCLK or negedge FCLK) begin
        pclk_q <= PCLK;
        if (RESET)
            shift <= 10'd0;
        else if (PCLK && !pclk_q)
            shift <= hold;
        else
            shift <= {1'b0, shift[9:1]};
    end
    assign Q = shift[0];
endmodule

module ELVDS_OBUF (
    input  wire I,
    output wire O,
    output wire OB
);
    assign O  = I;
    assign OB = ~I;
endmodule

/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
/* verilator lint_on DECLFILENAME */
`default_nettype wire
