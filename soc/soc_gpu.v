// soc_gpu.v - a small graphics unit: fills, copies, and triangles with a depth
// buffer, shading and textures, from a command list in memory.
//
// docs/GPU.md describes the commands; gpu/model/gpu_model.c is the
// definition of what they draw, and this file is compared with it pixel
// for pixel (scripts/gpu_test.py, 'make gpu-test').
//
// Three sides:
//   registers  for the processor: where the list is, start, stop, status.
//   m_*        a read-only bus master, for the words of the list and the
//              bytes of textures. A request is held until m_ready; m_err
//              in that cycle means there is nothing at the address.
//   fb_*       the framebuffer, one port: the pixel at fb_addr arrives in
//              fb_rdata a cycle later, or is written when fb_we is set.
// The depth buffer is a memory of its own inside this module.
//
// A triangle arrives already set up: a box, three edge functions and four
// interpolated quantities, each as a starting value and its steps to the
// right and down. So there is no multiplier or divider here, only adders:
// the divisions of triangle setup are the driver's work.
//
// The design favours being obviously the same as the model over speed: one
// state machine, one pixel at a time, one to four cycles a pixel.
`default_nettype none

module soc_gpu #(
    parameter FB_W  = 160,
    parameter FB_H  = 120,
    parameter FB_AW = 15            // FB_W * FB_H <= 2**FB_AW
) (
    input  wire             clk,
    input  wire             rst,
    // Registers (word index): 0 CTRL, 1 LIST, 2 PC, 3 COUNT. A write takes
    // effect at the clock edge; reads are combinational. CTRL is written by
    // its low byte; LIST byte by byte.
    input  wire             reg_sel,
    input  wire [1:0]       reg_addr,
    input  wire [3:0]       reg_wstrb,
    input  wire [31:0]      reg_wdata,
    output reg  [31:0]      reg_rdata,
    // Memory, read only.
    output wire             m_valid,
    output wire [31:0]      m_addr,
    input  wire             m_ready,
    input  wire             m_err,
    input  wire [31:0]      m_rdata,
    // Framebuffer.
    output wire [FB_AW-1:0] fb_addr,
    output wire             fb_we,
    output wire [3:0]       fb_wdata,
    input  wire [3:0]       fb_rdata,
    output wire             busy
);
    localparam [7:0] OP_END = 8'd0, OP_FILL = 8'd1, OP_COPY = 8'd2, OP_BLIT = 8'd3, OP_TRI = 8'd4;

    localparam [3:0] S_IDLE    = 4'd0,
                     S_FETCH   = 4'd1,   // reading the words of a command
                     S_SETUP   = 4'd2,   // all words are here: clamp, load
                     S_FILL    = 4'd3,
                     S_COPY_RD = 4'd4,   // source pixel addressed
                     S_COPY_WR = 4'd5,   // source pixel here, written to the destination
                     S_BLIT    = 4'd6,   // waiting for the pixel's byte
                     S_TRI_PIX = 4'd7,   // is the pixel in the triangle?
                     S_TRI_Z   = 4'd8,   // the stored depth is here
                     S_TRI_TEX = 4'd9,   // waiting for the texel's byte
                     S_TRI_WR  = 4'd10;

    reg [3:0]  state;
    reg        error, stopped;
    reg [31:0] list, pc, count;

    // ------------------------------------------------------- command words
    reg [31:0] cw [0:25];
    reg [4:0]  widx;                    // the word being fetched

    wire [7:0]  op    = cw[0][7:0];
    wire        f8    = cw[0][8];       // FILL colour; COPY, BLIT key; TRI Gouraud
    wire        f9    = cw[0][9];       // FILL depth; TRI texture
    wire        t_ztest  = cw[0][10];
    wire        t_zwrite = cw[0][11];
    wire        t_dither = cw[0][12];
    wire        t_key    = cw[0][13];
    wire [3:0]  colour   = cw[0][19:16];    // TRI flat colour; COPY, BLIT key
    wire [3:0]  tex_key  = cw[0][23:20];

    // Words of the command being fetched, for the first word's decision.
    wire [7:0] new_op = m_rdata[7:0];
    reg  [4:0] last_word;               // index of a command's last word
    always @(*) begin
        case (widx == 5'd0 ? new_op : op)
            OP_END:  last_word = 5'd0;
            OP_TRI:  last_word = 5'd25;
            default: last_word = 5'd3;
        endcase
    end

    // ------------------------------------------------------------ counters
    // FILL and TRI walk a box of the screen: (px, py) from (x0, y0) to
    // (x1c, y1c), the box's far corner clamped to the screen.
    wire [15:0] x0 = cw[1][15:0], y0 = cw[1][31:16];
    wire [15:0] x1 = cw[2][15:0], y1 = cw[2][31:16];
    wire [15:0] x1c = x1 > FB_W - 1 ? FB_W - 1 : x1;
    wire [15:0] y1c = y1 > FB_H - 1 ? FB_H - 1 : y1;
    wire        box_empty = x0 > x1c || y0 > y1c;
    reg  [15:0] px, py;
    wire        box_last_x = px == x1c;
    wire        box_last   = box_last_x && py == y1c;

    // COPY and BLIT walk a rectangle of cw3's width and height: (col, row),
    // forwards, or for an overlapping copy backwards.
    wire [9:0]  rw = cw[3][9:0], rh = cw[3][25:16];
    wire        rect_empty = rw == 10'd0 || rh == 10'd0;
    wire [15:0] sx = cw[1][15:0], sy = cw[1][31:16];
    wire [15:0] dx = cw[2][15:0], dy = cw[2][31:16];
    wire        back = op == OP_COPY && (dy > sy || (dy == sy && dx > sx));
    reg  [9:0]  col, row;
    wire        rect_last_x = back ? col == 10'd0 : col == rw - 10'd1;
    wire        rect_last_y = back ? row == 10'd0 : row == rh - 10'd1;
    wire        rect_last   = rect_last_x && rect_last_y;
    reg  [19:0] bidx;                   // BLIT: which byte of the picture

    wire [16:0] src_x = {1'b0, sx} + {7'd0, col};
    wire [16:0] src_y = {1'b0, sy} + {7'd0, row};
    wire [16:0] dst_x = {1'b0, dx} + {7'd0, col};
    wire [16:0] dst_y = {1'b0, dy} + {7'd0, row};
    wire        src_on = src_x < FB_W && src_y < FB_H;
    wire        dst_on = dst_x < FB_W && dst_y < FB_H;

    // Framebuffer address of a point on the screen (only used for points
    // that are on it, so the address width holds every term). Multiplying
    // by a constant is shifts and adds.
    function [FB_AW-1:0] pix;
        input [FB_AW-1:0] x;
        input [FB_AW-1:0] y;
        pix = y * FB_W[FB_AW-1:0] + x;
    endfunction
    wire [FB_AW-1:0] box_pix = pix(px[FB_AW-1:0], py[FB_AW-1:0]);
    wire [FB_AW-1:0] src_pix = pix(src_x[FB_AW-1:0], src_y[FB_AW-1:0]);
    wire [FB_AW-1:0] dst_pix = pix(dst_x[FB_AW-1:0], dst_y[FB_AW-1:0]);

    // ------------------------------------------- triangle: the accumulators
    // Seven quantities (edges 0 to 2, depth, shade, u, v), each with its
    // value at the start of the row and at the pixel.
    reg [31:0] acc_row [0:6];
    reg [31:0] acc     [0:6];
    wire covered = !(acc[0][31] || acc[1][31] || acc[2][31]);
    wire [15:0] z = acc[3][31:16];

    // Shade: a colour number with four bits of fraction, which the dither
    // matrix rounds up or down according to where the pixel is.
    reg [3:0] bayer;
    always @(*) begin
        case ({py[1:0], px[1:0]})
            4'h0: bayer = 4'd0;   4'h1: bayer = 4'd8;   4'h2: bayer = 4'd2;   4'h3: bayer = 4'd10;
            4'h4: bayer = 4'd12;  4'h5: bayer = 4'd4;   4'h6: bayer = 4'd14;  4'h7: bayer = 4'd6;
            4'h8: bayer = 4'd3;   4'h9: bayer = 4'd11;  4'ha: bayer = 4'd1;   4'hb: bayer = 4'd9;
            4'hc: bayer = 4'd15;  4'hd: bayer = 4'd7;   4'he: bayer = 4'd13;  default: bayer = 4'd5;
        endcase
    end
    wire [3:0] level0 = acc[4][23:20];
    wire [3:0] frac   = acc[4][19:16];
    wire [3:0] level  = (t_dither && frac > bayer && level0 != 4'd15) ? level0 + 4'd1 : level0;

    // Texture: 2**lw by 2**lh texels of one byte, the coordinates wrapped.
    wire [3:0]  lw = cw[25][3:0], lh = cw[25][7:4];
    wire [15:0] tu = acc[5][31:16] & ~(16'hffff << lw);
    wire [15:0] tv = acc[6][31:16] & ~(16'hffff << lh);
    wire [31:0] tex_addr = cw[24] + ({16'd0, tv} << lw) + {16'd0, tu};
    reg  [3:0]  texel;
    wire [4:0]  lit = {1'b0, texel} + {1'b0, level};
    wire [3:0]  tri_colour = f9 ? (f8 ? (lit[4] ? 4'd15 : lit[3:0]) : texel)
                                : (f8 ? level : colour);

    // ------------------------------------------------------- depth buffer
    reg  [15:0] zmem [0:FB_W*FB_H-1];
    reg  [15:0] zq;
    wire        z_we    = (state == S_FILL && f9) || (state == S_TRI_WR && t_zwrite);
    wire [15:0] z_wdata = state == S_FILL ? cw[3][31:16] : z;
    always @(posedge clk) begin
        if (z_we)
            zmem[box_pix] <= z_wdata;
        zq <= zmem[box_pix];
    end

    // ---------------------------------------------------------------- bus
    wire [31:0] blit_addr = cw[1] + {12'd0, bidx};
    wire [31:0] byte_addr = state == S_BLIT ? blit_addr : tex_addr;
    wire        blit_go   = state == S_BLIT && dst_on;
    assign m_valid = state == S_FETCH || blit_go || state == S_TRI_TEX;
    assign m_addr  = state == S_FETCH ? pc : {byte_addr[31:2], 2'b00};
    wire [3:0]  m_nib  = m_rdata[{byte_addr[1:0], 3'b000} +: 4];   // a pixel is a byte's low half
    wire        m_ok   = m_valid && m_ready && !m_err;
    wire        m_bad  = m_valid && m_ready && m_err;

    // -------------------------------------------------------- framebuffer
    wire blit_wr = blit_go && m_ok && !(f8 && m_nib == colour);
    wire copy_wr = state == S_COPY_WR && !(f8 && fb_rdata == colour);
    wire fill_wr = state == S_FILL && f8;
    wire tri_wr  = state == S_TRI_WR;
    assign fb_we    = fill_wr || copy_wr || blit_wr || tri_wr;
    assign fb_wdata = state == S_FILL    ? cw[3][3:0] :
                      state == S_COPY_WR ? fb_rdata :
                      state == S_BLIT    ? m_nib : tri_colour;
    assign fb_addr  = state == S_COPY_RD ? src_pix :
                      (state == S_COPY_WR || state == S_BLIT) ? dst_pix : box_pix;

    // ---------------------------------------------------------- registers
    assign busy = state != S_IDLE;
    wire reg_wr   = reg_sel && reg_wstrb[0];
    wire do_start = reg_wr && reg_addr == 2'd0 && reg_wdata[0] && !busy && !reg_wdata[1];
    wire do_stop  = reg_wr && reg_addr == 2'd0 && reg_wdata[1] && busy;

    always @(*) begin
        case (reg_addr)
            2'd0:    reg_rdata = {29'd0, stopped, error, busy};
            2'd1:    reg_rdata = list;
            2'd2:    reg_rdata = pc;
            default: reg_rdata = count;
        endcase
    end

    // ------------------------------------------------------ state machine
    // "Next pixel" for each kind of walk; the walk's last pixel goes back
    // to fetching.
    wire box_step  = state == S_FILL ||
                     (state == S_TRI_PIX && !covered) ||
                     (state == S_TRI_Z && t_ztest && !(z < zq)) ||
                     (state == S_TRI_TEX && m_ok && t_key && m_nib == tex_key) ||
                     state == S_TRI_WR;
    wire rect_step = (state == S_COPY_RD && !(src_on && dst_on)) ||
                     state == S_COPY_WR ||
                     (state == S_BLIT && (!dst_on || m_ok));

    integer k;
    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            error   <= 1'b0;
            stopped <= 1'b0;
            list    <= 32'd0;
            pc      <= 32'd0;
            count   <= 32'd0;
            widx    <= 5'd0;
        end else begin
            if (reg_sel && reg_addr == 2'd1) begin
                if (reg_wstrb[0]) list[7:0]   <= {reg_wdata[7:2], 2'b00};
                if (reg_wstrb[1]) list[15:8]  <= reg_wdata[15:8];
                if (reg_wstrb[2]) list[23:16] <= reg_wdata[23:16];
                if (reg_wstrb[3]) list[31:24] <= reg_wdata[31:24];
            end
            if (fb_we)
                count <= count + 32'd1;

            case (state)
                S_FETCH: if (m_ready) begin
                    if (m_err || (widx == 5'd0 && new_op > OP_TRI)) begin
                        // Nothing there, or not a command. pc stays at a
                        // word that could not be read, and is past one that
                        // was not a command.
                        error <= 1'b1;
                        state <= S_IDLE;
                        if (!m_err)
                            pc <= pc + 32'd4;
                    end else begin
                        cw[widx] <= m_rdata;
                        pc       <= pc + 32'd4;
                        if (widx != last_word)
                            widx <= widx + 5'd1;
                        else if (widx == 5'd0)
                            state <= S_IDLE;        // END
                        else
                            state <= S_SETUP;
                    end
                end

                S_SETUP: begin
                    widx <= 5'd0;
                    px   <= x0;
                    py   <= y0;
                    col  <= back ? rw - 10'd1 : 10'd0;
                    row  <= back ? rh - 10'd1 : 10'd0;
                    bidx <= 20'd0;
                    for (k = 0; k < 7; k = k + 1) begin
                        acc[k]     <= cw[3 + 3 * k];
                        acc_row[k] <= cw[3 + 3 * k];
                    end
                    case (op)
                        OP_FILL: state <= box_empty  ? S_FETCH : S_FILL;
                        OP_COPY: state <= rect_empty ? S_FETCH : S_COPY_RD;
                        OP_BLIT: state <= rect_empty ? S_FETCH : S_BLIT;
                        default: state <= box_empty  ? S_FETCH : S_TRI_PIX;
                    endcase
                end

                S_COPY_RD: if (src_on && dst_on) state <= S_COPY_WR;
                S_COPY_WR: state <= S_COPY_RD;

                S_BLIT: if (m_bad) begin
                    error <= 1'b1;
                    state <= S_IDLE;
                end

                S_TRI_PIX: if (covered)
                    state <= t_ztest ? S_TRI_Z : f9 ? S_TRI_TEX : S_TRI_WR;
                S_TRI_Z:   state <= f9 ? S_TRI_TEX : S_TRI_WR;
                S_TRI_TEX: if (m_bad) begin
                    error <= 1'b1;
                    state <= S_IDLE;
                end else if (m_ok) begin
                    texel <= m_nib;
                    state <= S_TRI_WR;
                end

                default: ;
            endcase

            // The walks. These come after the case so that a step decides
            // the next state.
            if (box_step) begin
                if (box_last) begin
                    state <= S_FETCH;
                end else if (box_last_x) begin
                    px <= x0;
                    py <= py + 16'd1;
                    for (k = 0; k < 7; k = k + 1) begin
                        acc[k]     <= acc_row[k] + cw[5 + 3 * k];
                        acc_row[k] <= acc_row[k] + cw[5 + 3 * k];
                    end
                    if (state != S_FILL) state <= S_TRI_PIX;
                end else begin
                    px <= px + 16'd1;
                    for (k = 0; k < 7; k = k + 1)
                        acc[k] <= acc[k] + cw[4 + 3 * k];
                    if (state != S_FILL) state <= S_TRI_PIX;
                end
            end
            if (rect_step) begin
                bidx <= bidx + 20'd1;
                if (rect_last) begin
                    state <= S_FETCH;
                end else if (rect_last_x) begin
                    col <= back ? rw - 10'd1 : 10'd0;
                    row <= back ? row - 10'd1 : row + 10'd1;
                end else begin
                    col <= back ? col - 10'd1 : col + 10'd1;
                end
                if (!rect_last && state == S_COPY_WR) state <= S_COPY_RD;
            end

            // Start and stop, from the processor.
            if (do_start) begin
                state   <= S_FETCH;
                pc      <= list;
                widx    <= 5'd0;
                count   <= 32'd0;       // COUNT is per list
                error   <= 1'b0;        // and so are the two flags
                stopped <= 1'b0;
            end
            if (do_stop) begin
                state   <= S_IDLE;
                stopped <= 1'b1;
            end
        end
    end
endmodule
