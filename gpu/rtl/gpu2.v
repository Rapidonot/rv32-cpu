// gpu2.v - GPU v2 (ROADMAP G2a): gpu.v with the triangle's set-up in
// hardware. The module is still called gpu and has gpu.v's ports, so a
// build takes this file in place of gpu.v (make GPU_RTL=gpu/rtl/gpu2.v).
//
// Why a second file and not a parameter of gpu.v: gpu.v is built into the
// second chip, whose layout is finished, and its netlist must not change.
// With the set-up behind a parameter that was off, yosys gave the chip
// 97,464 cells for 97,537; even an unused module added at the end of gpu.v
// changed its cell count (PROGRESS.md, sixtieth run). So gpu.v is left as
// it is to the byte, and everything of G1 is here a second time, line for
// line: scripts/gpu2_same.py ('make lint') requires every line of gpu.v to
// be in this file, in order, but for the four it names. What is new is
// marked "GPU v2" or "TRI_VERTS".
//
// gpu.v's own description follows.
//
// gpu.v - a small graphics unit: fills, copies, and triangles with a depth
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
//
// GPU v2: the command TRI_VERTS gives a triangle by its three corners, and
// gpu_setup (below, in this file) works out TRI's 26 words from them with
// one sequential multiplier and one sequential divider.
//
// GPU v2, step 2: the command TRI_PERSP is TRI_VERTS with q = 1/w at each
// corner and u/w, v/w for u, v. gpu_setup makes q a plane of its own (an
// eighth accumulator here), and a textured pixel's texel is u/w and v/w
// each divided by q: two dividers side by side, two bits of the quotient
// a cycle, 17 cycles a textured pixel (S_TRI_DIV). What is new for it is marked "TRI_PERSP".
//
// GPU v2, step 3: a texture cache. The words a textured pixel's texel is
// read from are kept, 2**TC_LOG of them, direct-mapped by the word's
// address; a texel whose word is there costs no request on the memory bus
// and one cycle in S_TRI_TEX. The cache is emptied at every start, so a
// texture written between two lists is never seen stale; one written while
// a list runs may be (as it may be half drawn without a cache). The
// picture does not change: the model knows nothing of it. Marked "texture
// cache".
`default_nettype none

// The module keeps G1's name in a file of another: see above.
/* verilator lint_off DECLFILENAME */
// GPU v2, several cores (ROADMAP G2b): with GPU_MC defined this machine is
// one rasteriser of several, gpu_core, under gpu/rtl/gpu_mc.v, which has
// the module gpu. What changes for it is marked "GPU_MC": it draws only
// the pixels of its own tiles, waits for its turn to write a pixel, and
// its depth buffer is a bank outside.
`ifdef GPU_MC
module gpu_core #(
    parameter CORES    = 1,         // 1, 2 or 4
    parameter CORE_ID  = 0,
    parameter TILE_LOG = 4,         // a tile is 2**TILE_LOG pixels square
`else
module gpu #(
`endif
    // GPU v2, step 3: the texture cache. TEX_CACHE = 0 leaves it out;
    // 2**TC_LOG words, TC_LOG at least 1. The two macros are for builds
    // that measure the GPU without it or with another size
    // (scripts/gpu_test.py --texcache, scripts/gpu_bench.py).
`ifdef GPU2_NO_TEX_CACHE
    parameter TEX_CACHE = 0,
`else
    parameter TEX_CACHE = 1,
`endif
`ifdef GPU2_TC_LOG
    parameter TC_LOG = `GPU2_TC_LOG,
`else
    parameter TC_LOG = 3,
`endif
    parameter FB_W  = 160,
    parameter FB_H  = 120,
    parameter FB_AW = 15            // FB_W * FB_H <= 2**FB_AW
) (
    input  wire             clk,
    input  wire             rst,
`ifdef GPU_MC
    input  wire             all_tiles,  // this core draws every pixel (the others are idle)
    input  wire             fb_gnt,     // a triangle's pixel is written in this cycle
    output wire             fetching_o, // the request on m_* is for a word of a command
    output wire [15:0]      px_o,       // the pixel the depth buffer is asked for
    output wire [15:0]      py_o,
    output wire             z_we_o,
    output wire [15:0]      z_wdata_o,
    input  wire [15:0]      zq_i,       // its depth, a cycle later
`endif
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
    localparam [7:0] OP_VERTS = 8'd5;       // GPU v2: TRI_VERTS
    localparam [7:0] OP_PERSP = 8'd6;       // GPU v2: TRI_PERSP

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
                     S_TRI_WR  = 4'd10,
                     S_VFETCH  = 4'd11,  // GPU v2: reading the words of TRI_VERTS
                     S_VSETUP  = 4'd12,  // GPU v2: gpu_setup is making TRI's words
                     S_TRI_DIV = 4'd13;  // TRI_PERSP: the texel's column and row are being divided out
    // GPU_MC: a core is given its triangles set up, and one that was a
    // TRI_PERSP as command 7: TRI's 26 words and then the three of q's
    // plane, read in this state.
`ifdef GPU_MC
    localparam [3:0] S_QFETCH  = 4'd14;
    localparam [7:0] OP_TRIQ   = 8'd7;
`endif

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

    // ------------------------------------------------ TRI_VERTS (GPU v2)
    // Its first word becomes TRI's word 0 and its last two TRI's words 24
    // and 25; the twelve between go to gpu_setup, which writes words 1 to
    // 23 and then says whether there is anything to draw. From there on
    // the command is a TRI.
    //
    // TRI_PERSP is the same with a fifth word for each corner, q: 18 words.
    // vidx is the word's number as TRI_VERTS counts (1 to 12 the corners,
    // 13 and 14 the texture), and 16 to 18 for the three q.
    reg         persp;                  // the command being fetched or drawn is a TRI_PERSP
`ifdef GPU_MC
    reg         triq;                   // the TRI being fetched is command 7
`endif
    reg  [4:0]  p_map;
    always @(*) begin
        case (widx)
            5'd5:    p_map = 5'd16;
            5'd10:   p_map = 5'd17;
            5'd15:   p_map = 5'd18;
            default: p_map = widx < 5'd5 ? widx : widx < 5'd10 ? widx - 5'd1 :
                             widx < 5'd15 ? widx - 5'd2 : widx - 5'd3;
        endcase
    end
    wire [4:0]  vidx = persp ? p_map : widx;
    wire        verts_first = state == S_FETCH && m_ready && !m_err &&
                              widx == 5'd0 && (new_op == OP_VERTS || new_op == OP_PERSP);
    wire        v_fetch = state == S_VFETCH;
    wire        v_setup = state == S_VSETUP;
    wire        su_we, su_done, su_empty;
    wire [4:0]  su_idx;
    wire [31:0] su_data;
    wire        v_word = v_fetch && m_ready && !m_err;
`ifdef GPU_MC
    // GPU_MC: a core has no set-up unit. The dispatcher's slots have them
    // (gpu_mc.v), which hand a core every triangle set up, as a TRI or as
    // command 7: no triangle reaches a core by its corners (one that did
    // would wait for a set-up that is not there).
    assign su_we    = 1'b0;
    assign su_done  = 1'b0;
    assign su_empty = 1'b0;
    assign su_idx   = 5'd0;
    assign su_data  = 32'd0;
    /* verilator lint_off UNUSEDSIGNAL */
    wire _unused_mc = &{1'b0, v_word, vidx, 1'b0};
    /* verilator lint_on UNUSEDSIGNAL */
`else
    gpu_setup #(.FB_W(FB_W), .FB_H(FB_H)) setup (
        .clk(clk),
        .persp(persp),
        .w_en(v_word && vidx <= 5'd12), .w_idx(vidx[3:0]), .w_data(m_rdata),
        .q_en(v_word && vidx[4]), .q_c(vidx[1:0]),
        .go(v_word && vidx == 5'd14),
        .c_we(su_we), .c_idx(su_idx), .c_data(su_data),
        .done(su_done), .empty(su_empty)
    );
`endif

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
    // GPU_MC: tiles in a chequerboard, a tile's core the sum of its column
    // and row modulo the number of cores. A pixel of another core's tile is
    // not covered, whatever the edges say.
`ifdef GPU_MC
    wire [15:0] tile_sum = (px >> TILE_LOG) + (py >> TILE_LOG);
    wire [15:0] tile_own = tile_sum & (CORES - 1);
    wire        in_tile  = all_tiles || tile_own == CORE_ID;
    wire        wr_ok    = fb_gnt;
    assign px_o = px;
    assign py_o = py;
`endif
    // (G1's line stays as it is: scripts/gpu2_same.py and G1's injected
    // bugs name it. With GPU_MC it is in a scope of its own and the name
    // is given to what a core needs; without, the text is the single
    // rasteriser's, word for word, and so is what yosys makes of it. The
    // same is done twice below.)
`ifdef GPU_MC
    generate if (1) begin : g1c
`endif
    wire covered = !(acc[0][31] || acc[1][31] || acc[2][31]);
`ifdef GPU_MC
    end endgenerate
    wire covered = g1c.covered && in_tile;
`endif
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

    // ------------------------------------------------ TRI_PERSP: q, the divisions
    // q = 1/w is an eighth quantity (8.24: gpu_setup's words 26 to 28), and
    // acc[5] and acc[6] hold u/w and v/w. A textured pixel that is to be
    // drawn has its column floor((u/w) / q) and its row likewise, q without
    // its low 8 bits and at least 1 (so 23 bits), as tri() in
    // gpu/model/gpu_model.c: two restoring dividers side by side, two bits
    // of the quotient a step (the remainder with the dividend's next two
    // bits is compared with q, 2 q and 3 q), 16 steps.
    // For a negative dividend n, floor(n / d) is ~(~n / d).
    reg  [31:0] cq [0:2];               // q's value at the box's first pixel, its steps right and down
    reg  [31:0] q_acc, q_row;
    wire [22:0] qd = (q_acc[31] || q_acc[30:8] == 23'd0) ? 23'd1 : q_acc[30:8];
    reg  [4:0]  pd_cnt;
    reg  [31:0] pu_n, pv_n;             // the dividend's magnitude, then the quotient
    reg  [22:0] pu_rem, pv_rem;
    reg         pu_neg, pv_neg;
    // One step: the remainder (under d) and two more bits of the dividend
    // in; the new remainder and two bits of the quotient out.
    function [24:0] div_step;
        input [22:0] rem;
        input [1:0]  top;
        input [22:0] d;
        reg   [24:0] r, d1, d2, d3;
        begin
            r  = {rem, top};                    // under 4 d
            d1 = {2'b00, d};
            d2 = {1'b0, d, 1'b0};
            d3 = d1 + d2;
            if (r >= d3)      div_step = {r[22:0] - d3[22:0], 2'd3};    // the differences are under d,
            else if (r >= d2) div_step = {r[22:0] - d2[22:0], 2'd2};    // so their low 23 bits are all of them
            else if (r >= d1) div_step = {r[22:0] - d1[22:0], 2'd1};
            else              div_step = {r[22:0], 2'd0};
        end
    endfunction
    wire [24:0] pu_step = div_step(pu_rem, pu_n[31:30], qd);
    wire [24:0] pv_step = div_step(pv_rem, pv_n[31:30], qd);
    wire [15:0] pu_q = pu_neg ? ~pu_n[15:0] : pu_n[15:0];
    wire [15:0] pv_q = pv_neg ? ~pv_n[15:0] : pv_n[15:0];
    // The texel's address from the quotients, as tex_addr from u and v.
    wire [15:0] ptu = pu_q & ~(16'hffff << lw);
    wire [15:0] ptv = pv_q & ~(16'hffff << lh);
    wire [31:0] p_tex_addr = cw[24] + ({16'd0, ptv} << lw) + {16'd0, ptu};
    // The pixel is to be drawn and has a texture: where G1 goes to S_TRI_TEX.
    wire        to_tex = (state == S_TRI_PIX && covered && !t_ztest && f9) ||
                         (state == S_TRI_Z && f9 && !(t_ztest && !(z < zq)));

    // ------------------------------------------------------- depth buffer
`ifdef GPU_MC
    wire [15:0] zq = zq_i;              // GPU_MC: the depth buffer is outside, in banks
`else
    reg  [15:0] zmem [0:FB_W*FB_H-1];
    reg  [15:0] zq;
`endif
`ifdef GPU_MC
    generate if (1) begin : g1z
`endif
    wire        z_we    = (state == S_FILL && f9) || (state == S_TRI_WR && t_zwrite);
`ifdef GPU_MC
    end endgenerate
    wire        z_we    = g1z.z_we && !(state == S_TRI_WR && !wr_ok);    // GPU_MC: when the pixel is written
`endif
    wire [15:0] z_wdata = state == S_FILL ? cw[3][31:16] : z;
`ifdef GPU_MC
    assign z_we_o    = z_we;
    assign z_wdata_o = z_wdata;
`else
    always @(posedge clk) begin
        if (z_we)
            zmem[box_pix] <= z_wdata;
        zq <= zmem[box_pix];
    end
`endif

    // ---------------------------------------------------------------- bus
    wire [31:0] blit_addr = cw[1] + {12'd0, bidx};
    wire [31:0] byte_addr = state == S_BLIT ? blit_addr : persp ? p_tex_addr : tex_addr;    // GPU v2: TRI_PERSP's texel
    wire        blit_go   = state == S_BLIT && dst_on;
`ifdef GPU_MC
    wire        fetching = state == S_FETCH || v_fetch || state == S_QFETCH;
    assign fetching_o = fetching;
`else
    wire        fetching = state == S_FETCH || v_fetch;     // GPU v2: TRI_VERTS' words too
`endif
    assign m_valid = fetching || blit_go || (state == S_TRI_TEX && !tc_hit);     // texture cache: no request on a hit
    assign m_addr  = fetching ? pc : {byte_addr[31:2], 2'b00};
    wire [31:0] m_word = tc_hit ? tc_word : m_rdata;                // texture cache: the word kept
    wire [3:0]  m_nib  = m_word[{byte_addr[1:0], 3'b000} +: 4];    // a pixel is a byte's low half
    wire        m_ok   = (m_valid && m_ready && !m_err) || tc_hit;  // texture cache: a hit is a word read
    wire        m_bad  = m_valid && m_ready && m_err;

    // ------------------------------------------- GPU v2: the texture cache
    // Direct-mapped: a word's place is its address' low TC_LOG bits, the
    // rest of the address is kept beside it. Only S_TRI_TEX looks in it and
    // fills it (a BLIT's bytes are each read once: nothing to gain). A
    // word that could not be read (m_err) is not kept, so a hit is always
    // a word this list has read.
    localparam TC_N  = 1 << TC_LOG;
    localparam TC_TW = 30 - TC_LOG;
    reg  [TC_N-1:0]   tc_valid;
    reg  [TC_TW-1:0]  tc_tag  [0:TC_N-1];
    reg  [31:0]       tc_data [0:TC_N-1];
    wire [TC_LOG-1:0] tc_idx  = byte_addr[2 +: TC_LOG];
    wire [31:0]       tc_word = tc_data[tc_idx];
    wire              tc_hit  = TEX_CACHE != 0 && state == S_TRI_TEX && tc_valid[tc_idx] &&
                                tc_tag[tc_idx] == byte_addr[31:2 + TC_LOG];
    always @(posedge clk) begin
        if (rst || do_start) begin
            tc_valid <= {TC_N{1'b0}};       // a texture may have been written since the last list
        end else if (TEX_CACHE != 0 && state == S_TRI_TEX && m_valid && m_ready && !m_err) begin
            tc_valid[tc_idx] <= 1'b1;
            tc_tag[tc_idx]   <= byte_addr[31:2 + TC_LOG];
            tc_data[tc_idx]  <= m_rdata;
        end
    end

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
`ifdef GPU_MC
    generate if (1) begin : g1b
`endif
    wire box_step  = state == S_FILL ||
                     (state == S_TRI_PIX && !covered) ||
                     (state == S_TRI_Z && t_ztest && !(z < zq)) ||
                     (state == S_TRI_TEX && m_ok && t_key && m_nib == tex_key) ||
                     state == S_TRI_WR;
`ifdef GPU_MC
    end endgenerate
    wire box_step  = g1b.box_step && !(state == S_TRI_WR && !wr_ok);     // GPU_MC: the pixel's turn to be written
`endif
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

            // GPU v2: TRI_VERTS. These come after the case and override it.
            if (state == S_FETCH && m_ready && widx == 5'd0)
                persp <= !m_err && new_op == OP_PERSP;
            if (verts_first) begin
                // S_FETCH above took the 5 (or 6) for no command: an error,
                // with pc past it. It is a command here, and no error
                // (the bit is clear while a list runs).
                cw[0]  <= {m_rdata[31:8], OP_TRI};
                widx   <= 5'd1;
                error  <= 1'b0;
                state  <= S_VFETCH;
            end
            // A word that cannot be read is an error with pc left on
            // it, as in S_FETCH.
            if (v_fetch && m_ready) begin
                if (m_err) begin
                    error <= 1'b1;
                    state <= S_IDLE;
                end else begin
                    pc   <= pc + 32'd4;
                    widx <= widx + 5'd1;
                    if (vidx == 5'd13)
                        cw[24] <= m_rdata;
                    if (vidx == 5'd14) begin
                        cw[25] <= m_rdata;
                        state  <= S_VSETUP;
                    end
                end
            end
            if (v_setup) begin
                if (su_we) begin
                    if (su_idx >= 5'd26)
                        cq[su_idx[1:0] - 2'd2] <= su_data;      // TRI_PERSP: 26 to 28 are q's plane
                    else
                        cw[su_idx] <= su_data;
                end
                if (su_done) begin
                    widx  <= 5'd0;
                    state <= su_empty ? S_FETCH : S_SETUP;
                end
            end

`ifdef GPU_MC
            // GPU_MC: command 7. Its first word is taken as TRI's (S_FETCH
            // above took it for no command), its words 1 to 25 are read as
            // TRI's, and then three more.
            if (state == S_FETCH && m_ready && widx == 5'd0) begin
                triq <= new_op == OP_TRIQ;
                if (new_op == OP_TRIQ) begin
                    // (One space before "<=": the line of TRI_VERTS above
                    // is named by an injected bug and must be the only one.)
                    cw[0] <= {m_rdata[31:8], OP_TRI};
                    widx   <= 5'd1;
                    error  <= 1'b0;
                    state  <= S_FETCH;
                    persp  <= 1'b1;
                end
            end
            if (state == S_FETCH && m_ready && widx == 5'd25 && triq) begin
                widx  <= 5'd0;
                state <= S_QFETCH;
            end
            if (state == S_QFETCH && m_ready) begin
                cq[widx[1:0]] <= m_rdata;
                widx          <= widx + 5'd1;
                if (widx == 5'd2)
                    state <= S_SETUP;
            end
`endif
            // TRI_PERSP: q walks the box as the seven others do.
            if (state == S_SETUP) begin
                q_acc <= cq[0];
                q_row <= cq[0];
            end
            if (box_step && !box_last) begin
                if (box_last_x) begin
                    q_acc <= q_row + cq[2];
                    q_row <= q_row + cq[2];
                end else begin
                    q_acc <= q_acc + cq[1];
                end
            end
            // And a textured pixel waits for its two divisions.
            if (persp && to_tex) begin
                state  <= S_TRI_DIV;
                pd_cnt <= 5'd0;
                pu_neg <= acc[5][31];
                pv_neg <= acc[6][31];
                pu_n   <= acc[5][31] ? ~acc[5] : acc[5];
                pv_n   <= acc[6][31] ? ~acc[6] : acc[6];
                pu_rem <= 23'd0;
                pv_rem <= 23'd0;
            end
            if (state == S_TRI_DIV) begin
                if (pd_cnt == 5'd16) begin
                    state <= S_TRI_TEX;
                end else begin
                    pu_rem <= pu_step[24:2];
                    pv_rem <= pv_step[24:2];
                    pu_n   <= {pu_n[29:0], pu_step[1:0]};
                    pv_n   <= {pv_n[29:0], pv_step[1:0]};
                    pd_cnt <= pd_cnt + 5'd1;
                end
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


// gpu_setup - a triangle's set-up: from three corners to the box, the three
// edge functions and the four planes of the TRI command, as tri_setup in
// gpu/model/gpu_model.c defines them (and as the driver's gpu_tri computes
// them for G1).
//
// The arithmetic is 64 bits wide and wraps, as the model's does. Every
// product has one factor of 17 bits (a difference of two coordinates), so
// the multiplier adds the other factor shifted, one bit of the short
// factor a cycle: 18 cycles. Every division is by the triangle's area,
// made positive, and rounds down: 64 subtract-and-shift steps on the
// dividend's magnitude (for a negative dividend n, floor(n / d) is
// ~(~n / d)), 66 cycles. A triangle is 32 products and 12 divisions,
// about 1,400 cycles (TRI_PERSP: a fifth plane, 6 products and 3 divisions
// more, about 1,700).
// It lives in this file so that the GPU stays one source file, as the
// builds of the SoC expect.
module gpu_setup #(
    parameter FB_W = 160,
    parameter FB_H = 120
) (
    input  wire        clk,
    // TRI_PERSP: there is a fifth plane, q's, whose three words are numbered 26 to 28.
    input  wire        persp,
    // The corners, as the command's words 1 to 12 arrive.
    input  wire        w_en,
    input  wire [3:0]  w_idx,
    input  wire [31:0] w_data,
    // TRI_PERSP: corner q_c's q, in w_data's low 17 bits.
    input  wire        q_en,
    input  wire [1:0]  q_c,
    // The command's last word is here: begin (again, whatever was going on).
    input  wire        go,
    // TRI's words 1 to 23, one at a time (and 26 to 28).
    output reg         c_we,
    output reg  [4:0]  c_idx,
    output reg  [31:0] c_data,
    // One cycle: finished. empty: there is nothing to draw (no area, or no
    // pixel's centre on the screen can be inside), and not all words were made.
    output reg         done,
    output reg         empty
);
    localparam [4:0] T_IDLE = 5'd0,
                     T_A1 = 5'd1,  T_A2 = 5'd2,     // the area (twice the triangle's)
                     T_ORIENT = 5'd3,               // corners in the order of positive area
                     T_BOX = 5'd4, T_BOX2 = 5'd5,   // the box: words 1 and 2
                     T_E1 = 5'd6,  T_E2 = 5'd7,     // an edge function at the first centre
                     T_EW0 = 5'd8, T_EW1 = 5'd9, T_EW2 = 5'd10,
                     T_NX1 = 5'd11, T_NX2 = 5'd12, T_NXL = 5'd13,   // a plane's numerators
                     T_NY1 = 5'd14, T_NY2 = 5'd15, T_NYL = 5'd16,
                     T_S1 = 5'd17, T_S2 = 5'd18,    // its value at the first centre, times the area
                     T_D0 = 5'd19, T_D1 = 5'd20, T_D2 = 5'd21;      // the three divisions

    reg [4:0] st;
    reg [6:0] cnt;                  // the cycle within a product or a division
    reg [1:0] ei;                   // which edge; 0 while the planes are made
    reg [2:0] pk;                   // which plane: depth, shade, u, v, and TRI_PERSP's q

    // ------------------------------------------------------------ corners
    reg [15:0] vx [0:2];            // signed sixteenths of a pixel
    reg [15:0] vy [0:2];
    reg [32:0] vq [0:14];           // signed 16.16: plane k's value at corner i in vq[3k + i]
                                    // (q: 8.24, eight bits more of fraction, as the model's)

    wire [3:0] w_n = w_idx - 4'd1;  // corner in bits 3:2, which word of it in 1:0
    wire [1:0] w_c = w_n[3:2];

    function [16:0] sx17;           // a coordinate, a bit wider for differences
        input [15:0] a;
        sx17 = {a[15], a};
    endfunction
    function [63:0] sx64;
        input [16:0] a;
        sx64 = {{47{a[16]}}, a};
    endfunction

    wire [16:0] dx10 = sx17(vx[1]) - sx17(vx[0]);
    wire [16:0] dy10 = sx17(vy[1]) - sx17(vy[0]);
    wire [16:0] dx20 = sx17(vx[2]) - sx17(vx[0]);
    wire [16:0] dy20 = sx17(vy[2]) - sx17(vy[0]);

    // ---------------------------------------------------------------- box
    // The pixels whose centres (16 X + 8, 16 Y + 8) can be inside, on the
    // screen: from floor((min + 7) / 16) to floor((max - 8) / 16).
    function [15:0] min2;
        input [15:0] a;
        input [15:0] b;
        min2 = $signed(a) < $signed(b) ? a : b;
    endfunction
    function [15:0] max2;
        input [15:0] a;
        input [15:0] b;
        max2 = $signed(a) > $signed(b) ? a : b;
    endfunction
    // The four low bits are the sixteenths, which the division by 16 drops.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [16:0] lo_x = sx17(min2(vx[0], min2(vx[1], vx[2]))) + 17'd7;
    wire [16:0] lo_y = sx17(min2(vy[0], min2(vy[1], vy[2]))) + 17'd7;
    wire [16:0] hi_x = sx17(max2(vx[0], max2(vx[1], vx[2]))) - 17'd8;
    wire [16:0] hi_y = sx17(max2(vy[0], max2(vy[1], vy[2]))) - 17'd8;
    /* verilator lint_on UNUSEDSIGNAL */
    // In pixels, 13 bits with the sign; then clamped to the screen.
    wire [12:0] bx0 = lo_x[16] ? 13'd0 : lo_x[16:4];
    wire [12:0] by0 = lo_y[16] ? 13'd0 : lo_y[16:4];
    wire        x1_over = !hi_x[16] && hi_x[16:4] > FB_W - 1;
    wire        y1_over = !hi_y[16] && hi_y[16:4] > FB_H - 1;
    wire [12:0] bx1 = x1_over ? FB_W - 1 : hi_x[16:4];
    wire [12:0] by1 = y1_over ? FB_H - 1 : hi_y[16:4];
    wire        box_none = $signed(bx0) > $signed(bx1) || $signed(by0) > $signed(by1);
    reg  [11:0] fx, fy;             // the box's first pixel
    wire [16:0] cx = {1'b0, fx, 4'd8};      // its centre, in sixteenths
    wire [16:0] cy = {1'b0, fy, 4'd8};

    // -------------------------------------------------------------- edges
    // Edge ei goes from corner ei to the next. With ei = 0, (xa, ya) is
    // corner 0, which the planes start from.
    wire [1:0]  en = ei == 2'd2 ? 2'd0 : ei + 2'd1;
    wire [16:0] xa = sx17(vx[ei]), ya = sx17(vy[ei]);
    wire [16:0] xb = sx17(vx[en]), yb = sx17(vy[en]);
    wire [16:0] ea = ya - yb;
    wire [16:0] eb = xb - xa;
    wire [16:0] cxd = cx - xa;      // from the corner to the first centre
    wire [16:0] cyd = cy - ya;
    // A centre exactly on the edge is inside only for a left edge or a
    // horizontal top one.
    wire        top_left = (!ea[16] && ea != 17'd0) || (ea == 17'd0 && !eb[16] && eb != 17'd0);

    // ------------------------------------------------------------- planes
    wire [3:0]  q0i = {pk, 1'b0} + {1'b0, pk};      // 3 pk
    wire [4:0]  p_word = pk[2] ? 5'd26 : 5'd12 + {1'b0, q0i};       // the plane's first word
    wire [2:0]  pk_last = persp ? 3'd4 : 3'd3;
    wire [32:0] q0 = vq[q0i];
    wire [33:0] dq1 = {vq[q0i + 4'd1][32], vq[q0i + 4'd1]} - {q0[32], q0};
    wire [33:0] dq2 = {vq[q0i + 4'd2][32], vq[q0i + 4'd2]} - {q0[32], q0};
    wire [63:0] dq1x = {{30{dq1[33]}}, dq1};
    wire [63:0] dq2x = {{30{dq2[33]}}, dq2};
    reg  [63:0] nx, ny;

    // --------------------------------------------- multiply and accumulate
    // acc <= (0 or acc) + or - a * b, b a signed 17 bits.
    reg  [63:0] acc, ma;
    reg  [16:0] mb;
    reg  [63:0] sel_a;
    reg  [16:0] sel_b;
    reg         is_mac, mac_clear, mac_sub;
    always @(*) begin
        sel_a = 64'd0;
        sel_b = 17'd0;
        is_mac = 1'b1;
        mac_clear = 1'b0;
        mac_sub = 1'b0;
        case (st)
            T_A1:  begin sel_a = sx64(dx10); sel_b = dy20; mac_clear = 1'b1; end
            T_A2:  begin sel_a = sx64(dy10); sel_b = dx20; mac_sub = 1'b1; end
            T_E1:  begin sel_a = sx64(eb);   sel_b = cyd;  mac_clear = 1'b1; end
            T_E2:  begin sel_a = sx64(ea);   sel_b = cxd; end
            T_NX1: begin sel_a = dq1x;       sel_b = dy20; mac_clear = 1'b1; end
            T_NX2: begin sel_a = dq2x;       sel_b = dy10; mac_sub = 1'b1; end
            T_NY1: begin sel_a = dq2x;       sel_b = dx10; mac_clear = 1'b1; end
            T_NY2: begin sel_a = dq1x;       sel_b = dx20; mac_sub = 1'b1; end
            T_S1:  begin sel_a = nx;         sel_b = cxd;  mac_clear = 1'b1; end
            T_S2:  begin sel_a = ny;         sel_b = cyd; end
            default: is_mac = 1'b0;
        endcase
    end
    // The short factor's top bit counts negative.
    wire mac_minus = mac_sub ^ (cnt == 7'd17);

    // ------------------------------------------------------------ division
    // The area (twice the triangle's) is under 2**32: the corners lie in a
    // square of 65535 sixteenths, and a triangle fills at most half of one.
    reg  [31:0] area;               // positive
    reg  [63:0] dn;                 // the dividend's magnitude, then the quotient
    reg  [31:0] rem;
    reg         dneg;
    wire        is_div = st == T_D0 || st == T_D1 || st == T_D2;
    wire [63:0] div_n = st == T_D0 ? acc : st == T_D1 ? {nx[59:0], 4'd0} : {ny[59:0], 4'd0};
    wire [32:0] rem_sh = {rem, dn[63]};
    wire        rem_ge = rem_sh >= {1'b0, area};
    wire [31:0] rem_sub = rem_sh[31:0] - area;      // right where rem_ge: then it is under the area
    wire [31:0] quot = dneg ? ~dn[31:0] : dn[31:0];
    wire [31:0] half = (pk[2] || pk[1]) ? 32'd0 : 32'h0000_8000;    // depth and shade: half a unit

    integer i;
    always @(posedge clk) begin
        c_we <= 1'b0;
        done <= 1'b0;
        if (w_en) begin
            case (w_n[1:0])
                2'd0: begin
                    vx[w_c] <= w_data[15:0];
                    vy[w_c] <= w_data[31:16];
                end
                2'd1: begin
                    vq[{2'd0, w_c}]         <= {1'b0, w_data[15:0], 16'd0};
                    vq[4'd3 + {2'd0, w_c}]  <= {9'd0, w_data[23:16], 16'd0};
                end
                2'd2: vq[4'd6 + {2'd0, w_c}] <= {w_data[31], w_data};
                default: vq[4'd9 + {2'd0, w_c}] <= {w_data[31], w_data};
            endcase
        end
        if (q_en)
            vq[4'd12 + {2'd0, q_c}] <= {8'd0, w_data[16:0], 8'd0};

        if (go) begin
            st  <= T_A1;
            cnt <= 7'd0;
            ei  <= 2'd0;
            pk  <= 3'd0;
        end else if (is_mac) begin
            if (cnt == 7'd0) begin
                ma  <= sel_a;
                mb  <= sel_b;
                if (mac_clear)
                    acc <= 64'd0;
                cnt <= 7'd1;
            end else begin
                if (mb[0])
                    acc <= mac_minus ? acc - ma : acc + ma;
                ma  <= {ma[62:0], 1'b0};
                mb  <= {1'b0, mb[16:1]};
                cnt <= cnt + 7'd1;
                if (cnt == 7'd17) begin
                    cnt <= 7'd0;
                    st  <= st + 5'd1;
                end
            end
        end else if (is_div) begin
            if (cnt == 7'd0) begin
                dneg <= div_n[63];
                dn   <= div_n[63] ? ~div_n : div_n;
                rem  <= 32'd0;
                cnt  <= 7'd1;
            end else if (cnt != 7'd65) begin
                rem <= rem_ge ? rem_sub : rem_sh[31:0];
                dn  <= {dn[62:0], rem_ge};
                cnt <= cnt + 7'd1;
            end else begin
                cnt  <= 7'd0;
                c_we <= 1'b1;
                case (st)
                    T_D0: begin
                        c_idx  <= p_word;
                        c_data <= q0[31:0] + quot + half;
                        st     <= T_D1;
                    end
                    T_D1: begin
                        c_idx  <= p_word + 5'd1;
                        c_data <= quot;
                        st     <= T_D2;
                    end
                    default: begin
                        c_idx  <= p_word + 5'd2;
                        c_data <= quot;
                        pk     <= pk + 3'd1;
                        st     <= pk == pk_last ? T_IDLE : T_NX1;
                        if (pk == pk_last) begin
                            done  <= 1'b1;
                            empty <= 1'b0;
                        end
                    end
                endcase
            end
        end else begin
            case (st)
                T_ORIENT: begin
                    if (acc == 64'd0) begin
                        st    <= T_IDLE;
                        done  <= 1'b1;
                        empty <= 1'b1;
                    end else begin
                        st <= T_BOX;
                        if (acc[63]) begin
                            area  <= 32'd0 - acc[31:0];
                            vx[1] <= vx[2];
                            vx[2] <= vx[1];
                            vy[1] <= vy[2];
                            vy[2] <= vy[1];
                            for (i = 0; i < 5; i = i + 1) begin
                                vq[3 * i + 1] <= vq[3 * i + 2];
                                vq[3 * i + 2] <= vq[3 * i + 1];
                            end
                        end else begin
                            area <= acc[31:0];
                        end
                    end
                end
                T_BOX: begin
                    if (box_none) begin
                        st    <= T_IDLE;
                        done  <= 1'b1;
                        empty <= 1'b1;
                    end else begin
                        fx     <= bx0[11:0];
                        fy     <= by0[11:0];
                        c_we   <= 1'b1;
                        c_idx  <= 5'd1;
                        c_data <= {3'd0, by0, 3'd0, bx0};
                        st     <= T_BOX2;
                    end
                end
                T_BOX2: begin
                    c_we   <= 1'b1;
                    c_idx  <= 5'd2;
                    c_data <= {3'd0, by1, 3'd0, bx1};
                    st     <= T_E1;
                end
                T_EW0: begin
                    c_we   <= 1'b1;
                    c_idx  <= 5'd3 + {2'd0, ei, 1'b0} + {3'd0, ei};
                    c_data <= top_left ? acc[31:0] : acc[31:0] - 32'd1;
                    st     <= T_EW1;
                end
                T_EW1: begin
                    c_we   <= 1'b1;
                    c_idx  <= 5'd4 + {2'd0, ei, 1'b0} + {3'd0, ei};
                    c_data <= {{11{ea[16]}}, ea, 4'd0};
                    st     <= T_EW2;
                end
                T_EW2: begin
                    c_we   <= 1'b1;
                    c_idx  <= 5'd5 + {2'd0, ei, 1'b0} + {3'd0, ei};
                    c_data <= {{11{eb[16]}}, eb, 4'd0};
                    ei     <= ei == 2'd2 ? 2'd0 : ei + 2'd1;
                    st     <= ei == 2'd2 ? T_NX1 : T_E1;
                end
                T_NXL: begin
                    nx <= acc;
                    st <= T_NY1;
                end
                T_NYL: begin
                    ny <= acc;
                    st <= T_S1;
                end
                default: ;          // T_IDLE
            endcase
        end
    end
endmodule
