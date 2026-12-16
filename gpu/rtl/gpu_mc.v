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
    parameter Q_LOG     = 6,        // each core's queue holds 2**Q_LOG words of commands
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
    localparam [3:0] W_IDLE   = 4'd0,
                     W_FETCH  = 4'd1,   // reading a command's words into cmd
                     W_CLASS  = 4'd2,   // the command is here: who draws it
                     W_PROBE0 = 4'd3,   // reading the texture's first word
                     W_PROBE1 = 4'd4,   // and its last
                     W_OFFER  = 4'd5,   // waiting for room in the queues of the cores named in pend
                     W_PUSH   = 4'd10,  // its words go into those queues, one a cycle
                     W_SWAIT  = 4'd6,   // one at a time: waiting for every core to be idle
                     W_SRUN   = 4'd7,   // core 0 is taking it, then drawing it
                     W_DRAIN  = 4'd8,   // the list has ended (or cannot go on): waiting for the cores
                     W_STOP   = 4'd9;   // the cores are told to stop
    reg  [3:0]  wstate;
    reg         error, stopped;
    reg         end_err;                // W_DRAIN ends in an error
    reg  [31:0] list, pc, count;
    reg  [31:0] cmd [0:25];
    reg  [4:0]  widx;
    reg  [N-1:0] pend;                  // the cores the command in cmd is for
    reg         serial;                 // core 0 draws alone, on every tile

    wire [7:0]  new_op = m_rdata[7:0];
    wire [7:0]  op     = cmd[0][7:0];
    function [4:0] last_of;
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
    wire [4:0]  last_word = last_of(widx == 5'd0 ? new_op : op);
    wire        is_tri    = op == OP_TRI || op == OP_VERTS || op == OP_PERSP;
    wire        textured  = cmd[0][9];
    // The texture's two words, wherever the command has them.
    wire [31:0] tex_at   = op == OP_TRI ? cmd[24] : op == OP_VERTS ? cmd[13] : cmd[16];
    wire [31:0] tex_size = op == OP_TRI ? cmd[25] : op == OP_VERTS ? cmd[14] : cmd[17];
    wire [4:0]  tex_log  = {1'b0, tex_size[3:0]} + {1'b0, tex_size[7:4]};      // its bytes are 2**tex_log
    wire [32:0] tex_end  = {1'b0, tex_at} + ((33'd1 << tex_log) - 33'd1);       // the last byte's address
    // The last texture found readable.
    reg         good_v;
    reg  [31:0] good_at;
    reg  [7:0]  good_size;
    wire        tex_good = good_v && good_at == tex_at && good_size == tex_size[7:0];

    // Which cores a triangle is for: those with a tile its box touches.
    // The box here may be larger than the one the core will draw in, never
    // smaller (a core given a triangle it has no pixel of only loses time;
    // one not given a triangle it has pixels of would lose the pixels).
    // TRI has its box in words 1 and 2. For the other two it is around the
    // corners, which are signed sixteenths: the set-up's own box is
    // floor((min + 7) / 16) to floor((max - 8) / 16), inside this one.
    wire [31:0] cn0 = cmd[1];
    wire [31:0] cn1 = op == OP_PERSP ? cmd[6]  : cmd[5];
    wire [31:0] cn2 = op == OP_PERSP ? cmd[11] : cmd[9];
    function signed [15:0] min3;
        input signed [15:0] a, b, c;
        min3 = (a < b) ? ((a < c) ? a : c) : ((b < c) ? b : c);
    endfunction
    function signed [15:0] max3;
        input signed [15:0] a, b, c;
        max3 = (a > b) ? ((a > c) ? a : c) : ((b > c) ? b : c);
    endfunction
    wire signed [15:0] v_x0 = min3(cn0[15:0], cn1[15:0], cn2[15:0]) >>> 4;
    wire signed [15:0] v_x1 = max3(cn0[15:0], cn1[15:0], cn2[15:0]) >>> 4;
    wire signed [15:0] v_y0 = min3(cn0[31:16], cn1[31:16], cn2[31:16]) >>> 4;
    wire signed [15:0] v_y1 = max3(cn0[31:16], cn1[31:16], cn2[31:16]) >>> 4;
    // The box on the screen, and whether anything of it is.
    wire        raw     = op == OP_TRI;
    wire [15:0] b_x0    = raw ? cmd[1][15:0]  : v_x0[15] ? 16'd0 : v_x0;
    wire [15:0] b_y0    = raw ? cmd[1][31:16] : v_y0[15] ? 16'd0 : v_y0;
    wire        x1_off  = raw ? cmd[2][15:0]  > FB_W - 1 : (!v_x1[15] && v_x1 > FB_W - 1);
    wire        y1_off  = raw ? cmd[2][31:16] > FB_H - 1 : (!v_y1[15] && v_y1 > FB_H - 1);
    wire [15:0] b_x1    = x1_off ? FB_W - 1 : raw ? cmd[2][15:0]  : v_x1;
    wire [15:0] b_y1    = y1_off ? FB_H - 1 : raw ? cmd[2][31:16] : v_y1;
    wire        b_none  = (!raw && (v_x1[15] || v_y1[15])) || b_x0 > b_x1 || b_y0 > b_y1;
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
    wire [4:0]      cmd_last = last_of(op);
    wire            push     = wstate == W_PUSH;
    wire [32:0]     push_w   = {widx == cmd_last, cmd[widx]};

    // A core with nothing to do asks for the first word of a command and
    // its queue has none.
    wire [N-1:0] c_idle;
    wire         all_idle = &c_idle;

    // The memory bus: the dispatcher's own reads first, then the cores'
    // requests for texels (and core 0's for a BLIT's bytes), the lowest
    // number first. A request that has been put on the bus stays until it
    // is answered.
    wire         w_req  = wstate == W_FETCH || wstate == W_PROBE0 || wstate == W_PROBE1;
    wire [31:0]  w_addr = wstate == W_FETCH ? pc :
                          wstate == W_PROBE0 ? {tex_at[31:2], 2'b00} : {tex_end[31:2], 2'b00};
    wire [N-1:0] t_req  = c_valid & ~c_fetching;
    // Core numbers are two bits whatever N is; the vectors they pick from
    // are made four wide for that.
    wire [3:0]   t_req4 = {{(4 - N){1'b0}}, t_req};
    wire [3:0]   fb_we4 = {{(4 - N){1'b0}}, c_fb_we};
    reg          lock;                  // a request is on the bus, unanswered
    reg          lock_w;                // it is the dispatcher's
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
    assign m_valid = sel_w ? w_req : (sel_t && t_req4[sel_c]);
    assign m_addr  = sel_w ? w_addr : c_addr[32 * sel_c +: 32];
    wire         w_ready = sel_w && m_ready;
    always @(posedge clk) begin
        if (rst) begin
            lock <= 1'b0;
        end else begin
            lock   <= m_valid && !m_ready;
            lock_w <= sel_w;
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
            assign q_room[g]  = q_n <= QN - 26;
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

    // ------------------------------------------------------ state machine
    always @(posedge clk) begin
        if (rst) begin
            wstate  <= W_IDLE;
            error   <= 1'b0;
            stopped <= 1'b0;
            list    <= 32'd0;
            pc      <= 32'd0;
            count   <= 32'd0;
            widx    <= 5'd0;
            pend    <= {N{1'b0}};
            serial  <= 1'b0;
            good_v  <= 1'b0;
            fb_last <= 2'd0;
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

            case (wstate)
                W_FETCH: if (w_ready) begin
                    if (m_err || (widx == 5'd0 && new_op > OP_PERSP)) begin
                        // Nothing there, or not a command: an error, once
                        // what came before is drawn. pc stays at a word
                        // that could not be read and is past one that was
                        // not a command, as in G1.
                        end_err <= 1'b1;
                        wstate  <= W_DRAIN;
                        if (!m_err)
                            pc <= pc + 32'd4;
                    end else begin
                        cmd[widx] <= m_rdata;
                        pc        <= pc + 32'd4;
                        if (widx != last_word) begin
                            widx <= widx + 5'd1;
                        end else begin
                            widx <= 5'd0;
                            if (widx == 5'd0) begin         // END
                                end_err <= 1'b0;
                                wstate  <= W_DRAIN;
                            end else begin
                                wstate <= W_CLASS;
                            end
                        end
                    end
                end

                W_CLASS: begin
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

                W_PROBE0: if (w_ready)
                    wstate <= m_err ? W_SWAIT : W_PROBE1;
                W_PROBE1: if (w_ready) begin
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
                    wstate <= W_FETCH;
                else if ((pend & ~q_room) == {N{1'b0}})
                    wstate <= W_PUSH;
                W_PUSH: if (widx == cmd_last) begin
                    widx   <= 5'd0;
                    // One at a time: core 0 has it in its queue, so it is
                    // not idle again before the command is drawn.
                    wstate <= serial ? W_SRUN : W_FETCH;
                end else begin
                    widx <= widx + 5'd1;
                end

                W_SWAIT: if (all_idle) begin
                    serial <= 1'b1;
                    pend   <= ONLY0;
                    wstate <= W_PUSH;
                end
                W_SRUN: if (c_idle[0]) begin
                    serial <= 1'b0;
                    wstate <= W_FETCH;
                end

                W_DRAIN: if (all_idle) begin
                    error  <= end_err;
                    wstate <= W_STOP;
                end

                W_STOP: wstate <= W_IDLE;
                default: ;
            endcase

            // A core that has stopped with an error: a texel or a BLIT's
            // byte that is not in memory. The list ends there.
            if (busy && wstate != W_STOP && (|(c_error & ~c_busy))) begin
                error  <= 1'b1;
                serial <= 1'b0;
                wstate <= W_STOP;
            end

            if (do_start) begin
                wstate  <= W_FETCH;
                pc      <= list;
                widx    <= 5'd0;
                count   <= 32'd0;
                error   <= 1'b0;
                stopped <= 1'b0;
                pend    <= {N{1'b0}};
                serial  <= 1'b0;
                good_v  <= 1'b0;        // a texture's place may hold another by now, or nothing
            end
            if (do_stop) begin
                wstate  <= W_IDLE;
                stopped <= 1'b1;
                serial  <= 1'b0;
                pend    <= {N{1'b0}};
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire _unused = &{1'b0, c_status, tex_end[1:0], tex_size[31:8], 1'b0};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
