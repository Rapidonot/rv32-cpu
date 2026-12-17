// gpu_mc.v - GPU v2 with several rasterisers (ROADMAP G2b).
//
// The module gpu of this file has gpu.v's ports and stands where it
// stands; inside are GPU_CORES rasterisers (gpu_core: gpu2.v compiled with
// GPU_MC defined), a dispatcher that reads the command list and hands the
// commands out, the depth buffer in one bank for each core, and the turns
// on the two things there are only one of: the memory bus and the
// framebuffer's port. Build: -DGPU_MC, gpu2.v and this file.
//
// The rule is gpu/model/gpu_model.c's picture, pixel for pixel, with any
// number of cores. How that is kept:
//
//   Set-up once, ahead of the cores. The dispatcher has GPU_CORES set-up
//   units (gpu_setup, gpu2.v's). A TRI_VERTS or TRI_PERSP is read into a
//   slot and set up there while the list is read on into the next slot;
//   the slots are emptied in the list's order, each triangle going, as a
//   TRI that is set up already, into the queues of the cores that have a
//   tile its box touches. So a triangle is set up once however many cores
//   draw it, and as many are being set up at a time as there are units.
//
//   Tiles. The screen is tiles of 2**TILE_LOG pixels square, in a
//   chequerboard: a tile's core is (its column + its row) mod GPU_CORES. A
//   core draws a triangle's pixels in its own tiles only, and each core
//   gets the commands in the list's order, so at every pixel the commands
//   arrive in the list's order whatever the cores' speeds.
//
//   One at a time where order is not a pixel's own. FILL, COPY and BLIT
//   are drawn by core 0 alone, on every tile, with the others idle before
//   it begins and until it ends: a COPY reads pixels that other cores'
//   commands write, and a BLIT can end in an error half way.
//
//   Errors. A list that ends in an error must leave the picture the model
//   leaves: everything before the error drawn and nothing after it. A
//   triangle with a texture can end so (a texel that is not in memory),
//   and with cores side by side pixels after it would be there already. So
//   a textured triangle goes to the cores side by side only if its texture
//   has been found readable: the dispatcher reads the texture's first and
//   last word, and takes it from the two that every word between can be
//   read too. THAT IS AN ASSUMPTION ABOUT THE MEMORY (true of the SoC's
//   RAM and of the testbench's): what can be read between two addresses
//   that can be read has no hole. A textured triangle whose texture is
//   not found readable is drawn as a BLIT is, by core 0 alone, and its
//   error is then the model's. The last texture found readable is
//   remembered, so a run of triangles with one texture is probed once.
//
// The depth buffer: bank k holds the depths of core k's tiles and nothing
// else (a row of a bank is the core's tiles of that row, side by side),
// so the cores never want the same word. When core 0 draws alone it is
// given every bank, the pixel's own.
//
// The framebuffer has one port, as in G1 (soc/soc_video.v is not
// changed): one pixel is written in a cycle, the cores take turns, and a
// core whose turn it is not waits in its write state. A FILL writes a
// pixel every cycle, which is why it gains nothing from more cores.
`default_nettype none

// The module has G1's name in a file of another, as gpu2.v's has.
/* verilator lint_off DECLFILENAME */
module gpu #(
`ifdef GPU_CORES
    parameter GPU_CORES = `GPU_CORES,   // 1, 2 or 4
`else
    parameter GPU_CORES = 2,
`endif
`ifdef GPU_TILE_LOG
    parameter TILE_LOG  = `GPU_TILE_LOG,    // a tile is 2**TILE_LOG pixels square
`else
    parameter TILE_LOG  = 4,
`endif
    parameter Q_LOG     = 7,        // each core's queue holds 2**Q_LOG words of commands
    parameter FB_W  = 160,
    parameter FB_H  = 120,
    parameter FB_AW = 15            // FB_W * FB_H <= 2**FB_AW
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             reg_sel,
    input  wire [1:0]       reg_addr,
    input  wire [3:0]       reg_wstrb,
    input  wire [31:0]      reg_wdata,
    output reg  [31:0]      reg_rdata,
    output wire             m_valid,
    output wire [31:0]      m_addr,
    input  wire             m_ready,
    input  wire             m_err,
    input  wire [31:0]      m_rdata,
    output wire [FB_AW-1:0] fb_addr,
    output wire             fb_we,
    output wire [3:0]       fb_wdata,
    input  wire [3:0]       fb_rdata,
    output wire             busy
);
    localparam N = GPU_CORES;
    localparam [N-1:0] ONLY0 = 1;       // core 0 and no other
    localparam [1:0] CMASK = N == 4 ? 2'd3 : N == 2 ? 2'd1 : 2'd0;    // a core's number is a sum's low bits
    localparam [7:0] OP_END = 8'd0, OP_TRI = 8'd4, OP_VERTS = 8'd5, OP_PERSP = 8'd6;

    // ---------------------------------------------------------- dispatcher
    // Two machines with the slots between them. The front reads the list
    // into the slot `ap` (a triangle by its corners into that slot's
    // set-up unit); the back takes the slot `cp` when it is ready, finds
    // who draws it and puts it into queues.
    localparam [3:0] W_IDLE   = 4'd0,
                     W_NEXT   = 4'd1,   // waiting for the oldest slot to be ready
                     W_CLASS  = 4'd2,   // the command is here: who draws it
                     W_PROBE0 = 4'd3,   // reading the texture's first word
                     W_PROBE1 = 4'd4,   // and its last
                     W_OFFER  = 4'd5,   // waiting for room in the queues of the cores named in pend
                     W_PUSH   = 4'd10,  // its words go into those queues, one a cycle
                     W_SWAIT  = 4'd6,   // one at a time: waiting for every core to be idle
                     W_SRUN   = 4'd7,   // core 0 is taking it, then drawing it
                     W_DRAIN  = 4'd8,   // the list has ended (or cannot go on): waiting for the cores
                     W_STOP   = 4'd9,   // the cores are told to stop
                     W_HALT   = 4'd11;  // a core has ended in an error: the front's last request is let end
    reg         end_err;                // W_DRAIN ends in an error
    reg  [31:0] s_pc [0:3];             // pc after each slot's command
    reg  [3:0]  wstate;
    reg         error, stopped;
    reg  [31:0] list, pc, count;
    reg  [4:0]  widx;                   // the front: the word being read
    reg  [4:0]  pidx;                   // the back: the word being put into queues
    reg  [N-1:0] pend;                  // the cores the command in the oldest slot is for
    reg         serial;                 // core 0 draws alone, on every tile
    reg         f_run;                  // the front is reading the list
    reg  [7:0]  f_op;                   // the command it is in
    reg         f_persp;

    // The slots: N of them, a ring.
    localparam [1:0] K_CMD = 2'd0, K_END = 2'd1, K_ERR = 2'd2;
    reg  [1:0]  ap, cp;                 // the slot being filled, the oldest
    reg  [2:0]  s_n;                    // slots in use
    reg  [3:0]  s_done, s_empty, s_persp;
    // The slot's set-up unit is at work on this list's triangle. A unit is
    // not stopped with the list (it begins again at its next triangle), so
    // one left running by a list that was stopped or ended in an error
    // goes on into the next list: what it says then is not the slot's.
    reg  [3:0]  s_live;
    reg  [1:0]  s_kind [0:3];
    reg  [7:0]  s_op   [0:3];
    wire [29*32*N-1:0] s_words;         // each slot's 29 words
    wire        s_free = s_n < N[2:0];
    wire [N-1:0] su_done, su_empty;

    wire [7:0]  new_op = m_rdata[7:0];
    function [4:0] last_of;             // a command's last word, as the list has it
        input [7:0] o;
        begin
            case (o)
                OP_END:   last_of = 5'd0;
                OP_TRI:   last_of = 5'd25;
                OP_VERTS: last_of = 5'd14;
                OP_PERSP: last_of = 5'd17;
                default:  last_of = 5'd3;
            endcase
        end
    endfunction
    wire [4:0]  last_word = last_of(widx == 5'd0 ? new_op : f_op);
    // TRI_PERSP's words as TRI_VERTS counts them, 16 to 18 for the three q
    // (as in gpu2.v).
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
    wire        f_corners = f_op == OP_VERTS || f_op == OP_PERSP;
    wire [4:0]  vidx = f_persp ? p_map : widx;

    // The oldest slot's command, as the back sees it: every triangle is a
    // TRI by now, its box in words 1 and 2.
    wire [29*32-1:0] cmd_all = s_words[29 * 32 * cp +: 29 * 32];
    wire [31:0] cmd0  = cmd_all[31:0];
    wire [31:0] cmd1  = cmd_all[32 * 1 +: 32];
    wire [31:0] cmd2  = cmd_all[32 * 2 +: 32];
    wire [31:0] cmd24 = cmd_all[32 * 24 +: 32];
    wire [31:0] cmd25 = cmd_all[32 * 25 +: 32];
    wire [7:0]  op       = s_op[cp];
    wire        c_persp  = s_persp[cp];
    wire        is_tri   = op == OP_TRI || op == OP_VERTS || op == OP_PERSP;
    wire        textured = cmd0[9];
    wire [31:0] tex_at   = cmd24;
    wire [31:0] tex_size = cmd25;
    wire [4:0]  tex_log  = {1'b0, tex_size[3:0]} + {1'b0, tex_size[7:4]};      // its bytes are 2**tex_log
    wire [32:0] tex_end  = {1'b0, tex_at} + ((33'd1 << tex_log) - 33'd1);       // the last byte's address
    // The last texture found readable.
    reg         good_v;
    reg  [31:0] good_at;
    reg  [7:0]  good_size;
    wire        tex_good = good_v && good_at == tex_at && good_size == tex_size[7:0];
    // What goes into the queues: a triangle as TRI (4), or as 7 with q's
    // three words after TRI's 26; anything else as it is.
    wire [7:0]  push_op   = !is_tri ? op : c_persp ? 8'd7 : OP_TRI;
    wire [4:0]  cmd_last  = !is_tri ? 5'd3 : c_persp ? 5'd28 : 5'd25;
    wire [31:0] cmd_word  = cmd_all[32 * pidx +: 32];

    // Which cores a triangle is for: those with a tile its box touches
    // (the box as the core will clamp it).
    wire [15:0] b_x0   = cmd1[15:0], b_y0 = cmd1[31:16];
    wire [15:0] b_x1   = cmd2[15:0]  > FB_W - 1 ? FB_W - 1 : cmd2[15:0];
    wire [15:0] b_y1   = cmd2[31:16] > FB_H - 1 ? FB_H - 1 : cmd2[31:16];
    wire        b_none = b_x0 > b_x1 || b_y0 > b_y1;
    // Its tiles: columns t_x0 to t_x1, rows t_y0 to t_y1. Their cores are
    // the sums from t_x0 + t_y0 to t_x1 + t_y1, every one, modulo N.
    wire [15:0] t_x0 = b_x0 >> TILE_LOG, t_x1 = b_x1 >> TILE_LOG;
    wire [15:0] t_y0 = b_y0 >> TILE_LOG, t_y1 = b_y1 >> TILE_LOG;
    wire [15:0] t_span = (t_x1 - t_x0) + (t_y1 - t_y0);
    wire [1:0]  t_sum  = t_x0[1:0] + t_y0[1:0];
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [3:0]   targets4;              // four wide whatever N is: a core's number is two bits
    /* verilator lint_on UNUSEDSIGNAL */
    integer      ti;
    reg  [1:0]   t_at;
    always @(*) begin
        targets4 = 4'd0;
        for (ti = 0; ti < N; ti = ti + 1) begin
            t_at = (t_sum + ti[1:0]) & CMASK;
            if (ti[15:0] <= t_span)
                targets4[t_at] = 1'b1;
        end
        if (b_none)
            targets4 = 4'd0;
    end
    wire [N-1:0] targets = targets4[N-1:0];

    wire reg_wr   = reg_sel && reg_wstrb[0];
    assign busy   = wstate != W_IDLE;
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

    // ------------------------------------------------------------ the cores
    wire [N-1:0]    c_valid, c_fetching, c_fb_we, c_z_we, c_error, c_busy;
    wire [32*N-1:0] c_addr, c_status;
    wire [FB_AW*N-1:0] c_fb_addr;
    wire [4*N-1:0]  c_fb_wdata;
    wire [16*N-1:0] c_px, c_py, c_z_wdata;
    reg  [16*N-1:0] c_zq;
    wire [N-1:0]    c_ready;            // the answer to each core's request
    wire [N-1:0]    fb_gnt;
    // Each core's queue of commands, word by word, the last word of a
    // command marked: the dispatcher goes on reading the list while the
    // cores set up and draw.
    localparam QN = 1 << Q_LOG;
    wire [N-1:0]    q_empty, q_room;
    wire [33*N-1:0] q_head;
    reg  [N-1:0]    c_mid;              // the core has taken a command's first word and not its last
    wire            push     = wstate == W_PUSH;
    wire [32:0]     push_w   = {pidx == cmd_last, pidx == 5'd0 ? {cmd_word[31:8], push_op} : cmd_word};

    // A core with nothing to do asks for the first word of a command and
    // its queue has none.
    wire [N-1:0] c_idle;
    wire         all_idle = &c_idle;

    // The memory bus: the dispatcher's own reads first, then the cores'
    // requests for texels (and core 0's for a BLIT's bytes), the lowest
    // number first. A request that has been put on the bus stays until it
    // is answered.
    // (The dispatcher's two: a probe of a texture goes before the list.)
    wire         p_req  = wstate == W_PROBE0 || wstate == W_PROBE1;
    wire         f_req  = f_run && s_free;
    wire         w_req  = p_req || f_req;
    wire [31:0]  w_addr = wstate == W_PROBE0 ? {tex_at[31:2], 2'b00} : {tex_end[31:2], 2'b00};
    wire [N-1:0] t_req  = c_valid & ~c_fetching;
    // Core numbers are two bits whatever N is; the vectors they pick from
    // are made four wide for that.
    wire [3:0]   t_req4 = {{(4 - N){1'b0}}, t_req};
    wire [3:0]   fb_we4 = {{(4 - N){1'b0}}, c_fb_we};
    reg          lock;                  // a request is on the bus, unanswered
    reg          lock_w;                // it is the dispatcher's
    reg          lock_p;                // and of those a probe
    reg  [1:0]   lock_c;                // or this core's
    reg          pick_any;
    reg  [1:0]   pick_c;
    integer      pi;
    always @(*) begin
        pick_any = 1'b0;
        pick_c   = 2'd0;
        for (pi = N - 1; pi >= 0; pi = pi - 1)
            if (t_req4[pi]) begin
                pick_any = 1'b1;
                pick_c   = pi[1:0];
            end
    end
    wire         sel_w = lock ? lock_w : w_req;
    wire [1:0]   sel_c = lock ? lock_c : pick_c;
    wire         sel_t = lock ? !lock_w : (!w_req && pick_any);     // a core's request is on the bus
    assign m_valid = sel_w ? (sel_p ? p_req : f_req) : (sel_t && t_req4[sel_c]);
    assign m_addr  = sel_w ? (sel_p ? w_addr : pc) : c_addr[32 * sel_c +: 32];
    wire         sel_p   = lock ? lock_p : p_req;
    wire         p_ready = sel_w && sel_p && m_ready;       // a probe's answer
    wire         f_ready = sel_w && !sel_p && m_ready;      // a word of the list
    always @(posedge clk) begin
        if (rst) begin
            lock <= 1'b0;
        end else begin
            lock   <= m_valid && !m_ready;
            lock_w <= sel_w;
            lock_p <= sel_p;
            lock_c <= sel_c;
        end
    end

    // The framebuffer: one write a cycle, the cores in turn (the one after
    // the last that wrote goes first). When core 0 draws alone it is the
    // only one that asks, and its address is the port's also when it reads
    // (COPY).
    reg  [1:0]   fb_last;
    reg          fb_any;
    reg  [1:0]   fb_c;
    integer      fi;
    reg  [1:0]   fb_try;
    always @(*) begin
        fb_any = 1'b0;
        fb_c   = 2'd0;
        for (fi = N; fi >= 1; fi = fi - 1) begin
            fb_try = (fb_last + fi[1:0]) & CMASK;
            if (fb_we4[fb_try]) begin
                fb_any = 1'b1;
                fb_c   = fb_try;
            end
        end
    end
    assign fb_we    = fb_any;
    assign fb_addr  = c_fb_addr[FB_AW * fb_c +: FB_AW];
    assign fb_wdata = c_fb_wdata[4 * fb_c +: 4];

    // ------------------------------------------------------- depth buffer
    // Bank k: the depths of core k's tiles. In a row of tiles a core has
    // every N-th tile; they lie side by side in its bank's row.
    localparam TILES_X = (FB_W + (1 << TILE_LOG) - 1) >> TILE_LOG;
    localparam BANK_W  = ((TILES_X + N - 1) / N) << TILE_LOG;       // pixels in a bank's row
    localparam BANK_N  = BANK_W * FB_H;
    localparam BANK_AW = $clog2(BANK_N);
    function [15:0] bank_addr;          // where in its bank the pixel's depth is
        input [15:0] x;
        input [15:0] y;
        reg   [15:0] tile, in_row;
        begin
            tile      = (x >> TILE_LOG) / N;
            in_row    = (tile << TILE_LOG) | (x & ((16'd1 << TILE_LOG) - 16'd1));
            bank_addr = y * BANK_W[15:0] + in_row;
        end
    endfunction
    /* verilator lint_off UNUSEDSIGNAL */
    // (Two bits of a tile's column and of its row are all the sum needs.)
    function [1:0] owner;               // the core whose tile the pixel is in
        input [15:0] x;
        input [15:0] y;
        reg   [1:0] tx, ty;
        begin
            tx    = x[TILE_LOG +: 2];
            ty    = y[TILE_LOG +: 2];
            owner = (tx + ty) & CMASK;
        end
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    wire [1:0]  own0 = owner(c_px[15:0], c_py[15:0]);       // core 0's pixel is this core's
    reg  [1:0]  own0_q;
    wire [16*N-1:0] bank_q;
    always @(posedge clk)
        own0_q <= own0;
    integer zi;
    always @(*) begin
        for (zi = 0; zi < N; zi = zi + 1)
            c_zq[16 * zi +: 16] = bank_q[16 * zi +: 16];
        if (serial)
            c_zq[15:0] = bank_q[16 * own0_q +: 16];
    end

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : core
            wire [31:0] status;
            wire        fetching;
            // Its queue.
            reg  [32:0]      q [0:QN-1];
            reg  [Q_LOG-1:0] q_wr, q_rd;
            reg  [Q_LOG:0]   q_n;
            wire             take = c_fetching[g] && !q_empty[g];
            wire             put  = push && pend[g];
            assign q_empty[g] = q_n == {(Q_LOG + 1){1'b0}};
            // Room for the whole of the longest command, so that one is
            // never half in a queue.
            assign q_room[g]  = q_n <= QN - 29;
            assign q_head[33 * g +: 33] = q[q_rd];
            always @(posedge clk) begin
                if (rst || do_start || do_stop) begin
                    q_wr     <= {Q_LOG{1'b0}};
                    q_rd     <= {Q_LOG{1'b0}};
                    q_n      <= {(Q_LOG + 1){1'b0}};
                    c_mid[g] <= 1'b0;
                end else begin
                    if (put) begin
                        q[q_wr] <= push_w;
                        q_wr    <= q_wr + 1'b1;
                    end
                    if (take) begin
                        q_rd     <= q_rd + 1'b1;
                        c_mid[g] <= !q_head[33 * g + 32];
                    end
                    q_n <= q_n + {{Q_LOG{1'b0}}, put} - {{Q_LOG{1'b0}}, take};
                end
            end
            // A word of a command from the queue; else the bus' answer,
            // if the request on the bus is this core's.
            assign c_ready[g] = c_fetching[g] ? !q_empty[g] : (sel_t && sel_c == g && m_ready);
            assign c_idle[g]  = c_fetching[g] && c_valid[g] && !c_mid[g] && q_empty[g];
            assign fb_gnt[g]  = fb_any && fb_c == g;
            assign c_error[g] = status[1];
            assign c_busy[g]  = status[0];
            assign c_status[32 * g +: 32] = status;
            assign c_fetching[g] = fetching;
            gpu_core #(.CORES(N), .CORE_ID(g), .TILE_LOG(TILE_LOG),
                       .FB_W(FB_W), .FB_H(FB_H), .FB_AW(FB_AW)) u (
                .clk(clk), .rst(rst),
                .all_tiles(serial && g == 0),
                .fb_gnt(fb_gnt[g]),
                .fetching_o(fetching),
                .px_o(c_px[16 * g +: 16]), .py_o(c_py[16 * g +: 16]),
                .z_we_o(c_z_we[g]), .z_wdata_o(c_z_wdata[16 * g +: 16]),
                .zq_i(c_zq[16 * g +: 16]),
                // Started with the list and stopped at its end, by CTRL.
                .reg_sel(do_start || do_stop || wstate == W_STOP), .reg_addr(2'd0), .reg_wstrb(4'b0001),
                .reg_wdata(do_start ? 32'd1 : 32'd2), .reg_rdata(status),
                .m_valid(c_valid[g]), .m_addr(c_addr[32 * g +: 32]),
                .m_ready(c_ready[g]), .m_err(fetching ? 1'b0 : m_err),
                .m_rdata(fetching ? q_head[33 * g +: 32] : m_rdata),
                .fb_addr(c_fb_addr[FB_AW * g +: FB_AW]), .fb_we(c_fb_we[g]),
                .fb_wdata(c_fb_wdata[4 * g +: 4]), .fb_rdata(fb_rdata),
                /* verilator lint_off PINCONNECTEMPTY */
                .busy()
                /* verilator lint_on PINCONNECTEMPTY */
            );

            // Its bank. Core 0 alone has every bank, the pixel's own.
            reg  [15:0] zmem [0:BANK_N-1];
            reg  [15:0] zq;
            /* verilator lint_off UNUSEDSIGNAL */
            // (The bank is smaller than sixteen bits of address.)
            wire [15:0] at16 = serial ? bank_addr(c_px[15:0], c_py[15:0])
                                      : bank_addr(c_px[16 * g +: 16], c_py[16 * g +: 16]);
            /* verilator lint_on UNUSEDSIGNAL */
            wire [BANK_AW-1:0] at = at16[BANK_AW-1:0];
            wire        we  = serial ? (c_z_we[0] && own0 == g) : c_z_we[g];
            wire [15:0] wd  = serial ? c_z_wdata[15:0] : c_z_wdata[16 * g +: 16];
            always @(posedge clk) begin
                if (we)
                    zmem[at] <= wd;
                zq <= zmem[at];
            end
            assign bank_q[16 * g +: 16] = zq;
        end
    endgenerate

    // ------------------------------------------------------------ the slots
    wire        halting = wstate == W_HALT;
    wire [7:0]  cur_op  = widx == 5'd0 ? new_op : f_op;
    wire        f_bad   = m_err || (widx == 5'd0 && new_op > OP_PERSP);
    wire        f_word  = f_ready && !halting && !f_bad;        // a word of the list, to be kept
    wire        f_last  = f_word && widx == last_word;
    wire        do_alloc = f_ready && !halting && (f_bad || widx == last_word);
    wire        do_free  = (wstate == W_NEXT && s_n != 3'd0 && s_done[cp] && s_kind[cp] == K_CMD && s_empty[cp]) ||
                           (wstate == W_OFFER && pend == {N{1'b0}}) ||
                           (wstate == W_PUSH && pidx == cmd_last && !serial) ||
                           (wstate == W_SRUN && c_idle[0]);
    genvar sg, sk;
    generate
        for (sg = 0; sg < N; sg = sg + 1) begin : slot
            reg  [31:0] w [0:28];
            wire        mine = f_word && ap == sg;
            wire        corn = mine && widx != 5'd0 && f_corners;   // a word of a triangle given by its corners
            wire        u_we;
            wire [4:0]  u_idx;
            wire [31:0] u_data;
            gpu_setup #(.FB_W(FB_W), .FB_H(FB_H)) unit (
                .clk(clk),
                .persp(s_persp[sg]),
                .w_en(corn && vidx <= 5'd12), .w_idx(vidx[3:0]), .w_data(m_rdata),
                .q_en(corn && vidx[4]), .q_c(vidx[1:0]),
                .go(corn && vidx == 5'd14),
                .c_we(u_we), .c_idx(u_idx), .c_data(u_data),
                .done(su_done[sg]), .empty(su_empty[sg])
            );
            always @(posedge clk) begin
                // The list's words: a command's own, or of a triangle by
                // its corners the first and the texture's two.
                if (mine && !corn)
                    w[widx] <= m_rdata;
                if (corn && vidx == 5'd13)
                    w[24] <= m_rdata;
                if (corn && vidx == 5'd14)
                    w[25] <= m_rdata;
                // The set-up's: 1 to 23, and 26 to 28 for q's plane.
                if (u_we && s_live[sg])
                    w[u_idx] <= u_data;
            end
            for (sk = 0; sk < 29; sk = sk + 1) begin : word
                assign s_words[(29 * sg + sk) * 32 +: 32] = w[sk];
            end
        end
    endgenerate

    // ------------------------------------------------------ state machine
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            wstate  <= W_IDLE;
            error   <= 1'b0;
            stopped <= 1'b0;
            list    <= 32'd0;
            pc      <= 32'd0;
            count   <= 32'd0;
            widx    <= 5'd0;
            pidx    <= 5'd0;
            pend    <= {N{1'b0}};
            serial  <= 1'b0;
            good_v  <= 1'b0;
            fb_last <= 2'd0;
            f_run   <= 1'b0;
            ap      <= 2'd0;
            cp      <= 2'd0;
            s_n     <= 3'd0;
            s_live  <= 4'd0;
        end else begin
            if (reg_sel && reg_addr == 2'd1) begin
                if (reg_wstrb[0]) list[7:0]   <= {reg_wdata[7:2], 2'b00};
                if (reg_wstrb[1]) list[15:8]  <= reg_wdata[15:8];
                if (reg_wstrb[2]) list[23:16] <= reg_wdata[23:16];
                if (reg_wstrb[3]) list[31:24] <= reg_wdata[31:24];
            end
            if (fb_we) begin
                count   <= count + 32'd1;
                fb_last <= fb_c;
            end

            // ---- the front: the list into the slots
            if (f_ready && halting) begin
                f_run <= 1'b0;                  // the word is dropped
            end else if (f_ready && f_bad) begin
                // Nothing there, or not a command: an error, once what
                // came before is drawn. pc stays at a word that could not
                // be read and is past one that was not a command, as in G1.
                s_kind[ap]  <= K_ERR;
                s_done[ap]  <= 1'b1;
                s_empty[ap] <= 1'b0;
                f_run       <= 1'b0;
                widx        <= 5'd0;
                if (!m_err)
                    pc <= pc + 32'd4;
            end else if (f_ready) begin
                pc <= pc + 32'd4;
                if (widx == 5'd0) begin
                    f_op        <= new_op;
                    f_persp     <= new_op == OP_PERSP;
                    s_op[ap]    <= new_op;
                    s_persp[ap] <= new_op == OP_PERSP;
                    s_kind[ap]  <= new_op == OP_END ? K_END : K_CMD;
                end
                if (f_last) begin
                    widx        <= 5'd0;
                    s_pc[ap]    <= pc + 32'd4;
                    s_empty[ap] <= 1'b0;
                    // A triangle by its corners is ready when its unit says so.
                    s_done[ap]  <= !(cur_op == OP_VERTS || cur_op == OP_PERSP);
                    if (cur_op == OP_END)
                        f_run <= 1'b0;
                end else begin
                    widx <= widx + 5'd1;
                end
            end
            if (halting && !f_req)
                f_run <= 1'b0;
            for (k = 0; k < N; k = k + 1)
                if (su_done[k] && s_live[k]) begin
                    s_done[k]  <= 1'b1;
                    s_empty[k] <= su_empty[k];
                    s_live[k]  <= 1'b0;
                end
            if (f_word && widx != 5'd0 && f_corners && vidx == 5'd14)
                s_live[ap] <= 1'b1;     // the unit begins, with the command's last word
            if (do_alloc)
                ap <= (ap + 2'd1) & CMASK;
            if (do_free)
                cp <= (cp + 2'd1) & CMASK;
            s_n <= s_n + {2'd0, do_alloc} - {2'd0, do_free};

            // ---- the back: the oldest slot into the queues
            case (wstate)
                W_NEXT: if (s_n != 3'd0 && s_done[cp]) begin
                    if (s_kind[cp] != K_CMD) begin
                        end_err <= s_kind[cp] == K_ERR;
                        wstate  <= W_DRAIN;
                    end else if (!s_empty[cp]) begin
                        wstate <= W_CLASS;
                    end
                    // (A triangle with nothing to draw: the slot is freed.)
                end

                W_CLASS: begin
                    pidx <= 5'd0;
                    if (!is_tri)
                        wstate <= W_SWAIT;
                    else if (!textured || tex_good) begin
                        pend   <= targets;
                        wstate <= W_OFFER;
                    end else if (tex_end[32])
                        wstate <= W_SWAIT;      // it runs past the last address there is
                    else
                        wstate <= W_PROBE0;
                end

                W_PROBE0: if (p_ready)
                    wstate <= m_err ? W_SWAIT : W_PROBE1;
                W_PROBE1: if (p_ready) begin
                    if (m_err) begin
                        wstate <= W_SWAIT;
                    end else begin
                        good_v    <= 1'b1;
                        good_at   <= tex_at;
                        good_size <= tex_size[7:0];
                        pend      <= targets;
                        wstate    <= W_OFFER;
                    end
                end

                // (No core: a triangle with nothing on the screen.)
                W_OFFER: if (pend == {N{1'b0}})
                    wstate <= W_NEXT;
                else if ((pend & ~q_room) == {N{1'b0}})
                    wstate <= W_PUSH;
                W_PUSH: if (pidx == cmd_last) begin
                    // One at a time: core 0 has it in its queue, so it is
                    // not idle again before the command is drawn.
                    wstate <= serial ? W_SRUN : W_NEXT;
                end else begin
                    pidx <= pidx + 5'd1;
                end

                W_SWAIT: if (all_idle) begin
                    serial <= 1'b1;
                    pend   <= ONLY0;
                    wstate <= W_PUSH;
                end
                W_SRUN: if (c_idle[0]) begin
                    serial <= 1'b0;
                    wstate <= W_NEXT;
                end

                W_DRAIN: if (all_idle) begin
                    error  <= end_err;
                    wstate <= W_STOP;
                end

                W_HALT: if (!f_run)
                    wstate <= W_STOP;
                W_STOP: wstate <= W_IDLE;
                default: ;
            endcase

            // A core that has stopped with an error: a texel or a BLIT's
            // byte that is not in memory. The list ends there, pc after
            // the command that was being drawn (the front is further on).
            if (busy && wstate != W_STOP && wstate != W_HALT && (|(c_error & ~c_busy))) begin
                error  <= 1'b1;
                serial <= 1'b0;
                pc     <= s_pc[cp];
                wstate <= W_HALT;
            end

            if (do_start) begin
                wstate  <= W_NEXT;
                pc      <= list;
                widx    <= 5'd0;
                count   <= 32'd0;
                error   <= 1'b0;
                stopped <= 1'b0;
                pend    <= {N{1'b0}};
                serial  <= 1'b0;
                good_v  <= 1'b0;        // a texture's place may hold another by now, or nothing
                f_run   <= 1'b1;
                ap      <= 2'd0;
                cp      <= 2'd0;
                s_n     <= 3'd0;
                s_live  <= 4'd0;        // what a unit is still doing is the last list's
            end
            if (do_stop) begin
                wstate  <= W_IDLE;
                stopped <= 1'b1;
                serial  <= 1'b0;
                pend    <= {N{1'b0}};
                f_run   <= 1'b0;
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire _unused = &{1'b0, c_status, tex_end[1:0], tex_size[31:8], cmd0[31:10], cmd0[8:0], 1'b0};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
