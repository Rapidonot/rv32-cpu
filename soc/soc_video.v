// soc_video.v - framebuffer and video timing.
//
// A framebuffer of FB_W x FB_H pixels, four bits each, shown through a
// palette of sixteen 12-bit colours, each framebuffer pixel SCALE x SCALE
// screen pixels, centred on the screen with black around it. The clock is
// the pixel clock: the whole SoC runs on it.
//
// The default timing is the CEA-861 mode 720x480p at 59.94 Hz, whose pixel
// clock is 27 MHz, the frequency of the Tang Nano 9K's oscillator: 858 x 525
// clock cycles per frame, both sync pulses active low. 160 x 120 pixels at
// SCALE 4 fill 640 x 480 of it, leaving 40 black pixels left and right.
//
// For the processor (word accesses; docs/SOC.md):
//   pixel region, word index p = y * FB_W + x:  bits 3:0 = the pixel.
//       One pixel per word, so that a pixel is written with one store and
//       the memory needs a single write enable (soc_ram.v says why the
//       block RAM's byte enables are avoided).
//   registers, word index:
//       0  FRAME   read: frames shown so far (counts at the start of each
//                  vertical blanking interval)
//       1  STATUS  read: bit 0 = in vertical blanking
//       2  SIZE    read: FB_W in bits 15:0, FB_H in bits 31:16
//       16..31     PALETTE, write only: colour of pixel value 0..15,
//                  red in bits 11:8, green in 7:4, blue in 3:0. Not reset:
//                  a program sets all sixteen before it shows anything.
//
// Timing of the picture path: the counters address the framebuffer in one
// cycle, the pixel arrives in the next (block RAM), the palette turns it
// into a colour that is registered in the third; sync and data enable are
// delayed to match.
//
// Like soc_ram.v this is written for Gowin block RAM as the open tools are
// known to handle it: both ports read in every cycle, nothing is disabled,
// and the processor's port keeps its previous read data in a cycle in which
// it writes.
`default_nettype none

module soc_video #(
    parameter FB_W     = 160,
    parameter FB_H     = 120,
    parameter FB_AW    = 15,        // FB_W * FB_H <= 2**FB_AW; at most 15
    parameter SCALE    = 4,
    parameter H_ACTIVE = 720,
    parameter H_FP     = 16,
    parameter H_SYNC   = 62,
    parameter H_BP     = 60,
    parameter V_ACTIVE = 480,
    parameter V_FP     = 9,
    parameter V_SYNC   = 6,
    parameter V_BP     = 30
) (
    input  wire             clk,
    input  wire             rst,
    // Processor side. A request is answered in the next cycle.
    input  wire             sel_pix,    // pixel region
    input  wire             sel_reg,    // registers
    input  wire [14:0]      addr,       // word index within the region
    input  wire             we,
    input  wire [11:0]      wdata,
    output wire [31:0]      rdata_pix,  // valid the cycle after sel_pix
    output reg  [31:0]      rdata_reg,  // combinational, like the other devices
    output wire             exists,     // the address holds a pixel or a register
`ifdef SOC_GPU
    // The GPU's way into the framebuffer (gpu/rtl/gpu.v): while g_en is set
    // the processor's port of the framebuffer is the GPU's, and rdata_pix
    // is what it reads. The registers and the palette stay the
    // processor's. (Everything about the GPU is under this `ifdef, here and
    // in rv32_soc.v, so that a build without it reads exactly the source
    // it read before the GPU existed.)
    input  wire             g_en,
    input  wire [FB_AW-1:0] g_addr,
    input  wire             g_we,
    input  wire [3:0]       g_wdata,
`endif
    // Picture.
    output reg  [7:0]       vid_r,
    output reg  [7:0]       vid_g,
    output reg  [7:0]       vid_b,
    output reg              vid_hsync,  // active low
    output reg              vid_vsync,  // active low
    output reg              vid_de      // 1 while r, g, b are a pixel of the screen
);
    localparam H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;
    localparam IMG_W   = FB_W * SCALE;
    localparam IMG_H   = FB_H * SCALE;
    localparam X0      = (H_ACTIVE - IMG_W) / 2;
    localparam Y0      = (V_ACTIVE - IMG_H) / 2;
    localparam PIXELS  = FB_W * FB_H;

    // ------------------------------------------------------------ counters
    reg [10:0] hcnt, vcnt;
    wire       h_last = hcnt == H_TOTAL - 1;
    wire       v_last = vcnt == V_TOTAL - 1;

    always @(posedge clk) begin
        if (rst) begin
            hcnt <= 11'd0;
            vcnt <= 11'd0;
        end else if (h_last) begin
            hcnt <= 11'd0;
            vcnt <= v_last ? 11'd0 : vcnt + 11'd1;
        end else begin
            hcnt <= hcnt + 11'd1;
        end
    end

    wire de0 = hcnt < H_ACTIVE && vcnt < V_ACTIVE;
    wire hs0 = hcnt >= H_ACTIVE + H_FP && hcnt < H_ACTIVE + H_FP + H_SYNC;

    // vsync changes together with the leading edge of hsync, as CEA-861
    // draws it: it is set in the cycle before hs0 rises on the last line of
    // the vertical front porch and cleared V_SYNC lines later.
    reg  vs0;
    wire hs_next = hcnt == H_ACTIVE + H_FP - 1;
    always @(posedge clk) begin
        if (rst)
            vs0 <= 1'b0;
        else if (hs_next && vcnt == V_ACTIVE + V_FP - 1)
            vs0 <= 1'b1;
        else if (hs_next && vcnt == V_ACTIVE + V_FP + V_SYNC - 1)
            vs0 <= 1'b0;
    end

    // Inside the picture: one comparison each way, on the distance from the
    // picture's corner (a point left of or above it wraps to a large number).
    wire [11:0] img_dx = {1'b0, hcnt} - X0[11:0];
    wire [11:0] img_dy = {1'b0, vcnt} - Y0[11:0];
    wire img_x0 = img_dx < IMG_W;
    wire img_y0 = img_dy < IMG_H;
    wire img0   = img_x0 && img_y0;

    // Framebuffer address of the pixel under the beam, kept by counting so
    // that no multiplier or divider is needed: fb_x within the row and
    // row_base for the row, each advanced every SCALE screen pixels.
    reg [FB_AW-1:0] row_base, fb_x;
    reg [3:0]       sub_x, sub_y;
    wire [FB_AW-1:0] vid_addr = row_base + fb_x;

    always @(posedge clk) begin
        if (rst) begin
            row_base <= {FB_AW{1'b0}};
            fb_x     <= {FB_AW{1'b0}};
            sub_x    <= 4'd0;
            sub_y    <= 4'd0;
        end else begin
            if (!img_x0) begin
                fb_x  <= {FB_AW{1'b0}};
                sub_x <= 4'd0;
            end else if (sub_x == SCALE - 1) begin
                sub_x <= 4'd0;
                fb_x  <= fb_x + 1'b1;
            end else begin
                sub_x <= sub_x + 4'd1;
            end
            if (h_last) begin
                if (!img_y0) begin
                    row_base <= {FB_AW{1'b0}};
                    sub_y    <= 4'd0;
                end else if (sub_y == SCALE - 1) begin
                    sub_y    <= 4'd0;
                    row_base <= row_base + FB_W[FB_AW-1:0];
                end else begin
                    sub_y <= sub_y + 4'd1;
                end
            end
        end
    end

    // --------------------------------------------------------- framebuffer
    (* no_rw_check *) reg [3:0] fb [0:PIXELS-1];
    reg [3:0] cpu_q, vid_q;

    wire in_range = addr < PIXELS;
`ifdef SOC_GPU
    wire fb_we    = g_en ? g_we : sel_pix && we && in_range;
    wire [FB_AW-1:0] cpu_addr  = g_en ? g_addr : addr[FB_AW-1:0];
    wire [3:0]       cpu_wdata = g_en ? g_wdata : wdata[3:0];

    always @(posedge clk) begin
        if (fb_we) fb[cpu_addr] <= cpu_wdata;
        else       cpu_q        <= fb[cpu_addr];
    end
`else
    wire fb_we    = sel_pix && we && in_range;
    wire [FB_AW-1:0] cpu_addr = addr[FB_AW-1:0];

    always @(posedge clk) begin
        if (fb_we) fb[cpu_addr] <= wdata[3:0];
        else       cpu_q        <= fb[cpu_addr];
    end
`endif
    always @(posedge clk)
        vid_q <= fb[vid_addr];

    assign rdata_pix = {28'd0, cpu_q};

    // ------------------------------------------------------------- palette
    // Sixteen entries read without a clock: a few LUT RAM cells on the FPGA.
    reg [11:0] palette [0:15];
    wire       pal_we = sel_reg && we && addr[14:4] == 11'd1;
    always @(posedge clk)
        if (pal_we) palette[addr[3:0]] <= wdata;

    // ----------------------------------------------------------- registers
    reg [31:0] frame;
    wire       vblank = vcnt >= V_ACTIVE;

    always @(posedge clk) begin
        if (rst)
            frame <= 32'd0;
        else if (hcnt == 11'd0 && vcnt == V_ACTIVE)
            frame <= frame + 32'd1;
    end

    always @* begin
        case (addr[4:0])
            5'd0:    rdata_reg = frame;
            5'd1:    rdata_reg = {31'd0, vblank};
            5'd2:    rdata_reg = (FB_H << 16) | FB_W;
            default: rdata_reg = 32'd0;
        endcase
    end

    // Registers 0 to 2 and the palette at 16 to 31 exist.
    assign exists = sel_pix ? in_range
                            : addr[14:5] == 10'd0 && (addr[4] || addr[3:0] < 4'd3);

    // ------------------------------------------------------------- picture
    reg de1, hs1, vs1, img1;
    wire [11:0] colour = palette[vid_q];

    always @(posedge clk) begin
        if (rst) begin
            de1       <= 1'b0;
            hs1       <= 1'b0;
            vs1       <= 1'b0;
            img1      <= 1'b0;
            vid_de    <= 1'b0;
            vid_hsync <= 1'b1;
            vid_vsync <= 1'b1;
            vid_r     <= 8'd0;
            vid_g     <= 8'd0;
            vid_b     <= 8'd0;
        end else begin
            de1       <= de0;
            hs1       <= hs0;
            vs1       <= vs0;
            img1      <= img0;
            vid_de    <= de1;
            vid_hsync <= !hs1;
            vid_vsync <= !vs1;
            // Each 4-bit channel is repeated to fill 8 bits (f -> ff).
            vid_r     <= img1 ? {colour[11:8], colour[11:8]} : 8'd0;
            vid_g     <= img1 ? {colour[7:4],  colour[7:4]}  : 8'd0;
            vid_b     <= img1 ? {colour[3:0],  colour[3:0]}  : 8'd0;
        end
    end
endmodule

`default_nettype wire
