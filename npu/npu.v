// npu.v - a neural engine: a systolic array of int8 multiply-accumulate
// units with memories of its own and a DMA (roadmap N1, docs/NPU.md).
//
// What it computes. One MATMUL command computes, for NT tiles t of N output
// columns each,
//
//     acc[i][j] = (BIAS ? O[BBASE + t][j] : 0)
//               + sum over k < K of A[ABASE + k][i] * W[WBASE + t*K + k][j]
//
// for i, j < N (N x N sums of int8 products, 32 bits, wrapping), and writes
// column j of the tile as one word: to O[OBASE + t*N + j][i] = acc (RAW), or
// else to A[OBASE + t*N + j][i] = requant(acc). requant: ReLU if asked
// (negative to 0), then an arithmetic shift right by SHIFT rounding half up
// (adding 2**(SHIFT-1) first), then saturation to -128..127.
//
// The memories are N lanes wide: a word of A or W holds N int8 values, a
// word of O N int32 values. A holds activations "feature-major": word k is
// feature k of N inputs at once (lane i = input i), so a layer's output,
// written column by column, is in the layout of the next layer's input. W
// word WBASE + t*K + k holds row k of the weights' columns t*N .. t*N+N-1.
// Indices wrap at each memory's size. Tiles run one after the other: tile
// t reads A after tile t-1 has written it.
//
// The array (output stationary). Each cycle one word of A (column k of the
// input tile) and one of W (row k of the weight tile) are read. Lane i of A
// enters row i of the grid i cycles late, lane j of W column j j cycles
// late, and each unit adds the product of what reaches it from the left
// and from above, then passes them on to the right and down: unit (i, j)
// sees A[k][i] and W[k][j] together, k + i + j cycles after word k was
// read. Outside the K words zeros are fed, so the sums are not disturbed.
// A tile takes K + 3N + 3 cycles: 3 to read the bias and clear the grid,
// K + 2N in the grid, N to write the columns out.
//
// DMA. LOAD_W, LOAD_A and LOAD_O copy LEN words from main memory at MADDR
// into a memory at element LADDR (byte LADDR of W or A, which must be a
// multiple of 4: 4 values per main-memory word; element LADDR of O: one
// value per word); STORE_A and STORE_O copy the other way. Element e of a
// memory is lane e mod N of word e / N.
//
// The memory port is the GPU's (soc/rv32_soc.v, SOC_GPU) with writes
// added: m_valid with m_addr (and m_we, m_wdata) is held until m_ready,
// which comes with the read data and m_err; the bus grants it in cycles
// the processor leaves free. One access at a time.
//
// Registers (word index; reads are combinational, writes at the clock
// edge, all 32 bits; byte enables are ignored). Commands start with a
// write to CTRL with bit 0 set while not busy; the other registers are
// copied when a command starts, and may be written while it runs.
//    0 CTRL     write: bit 0 start CMD. read: bit 0 busy, bit 1 done (since
//               the last start), bit 2 error (a bus error, or an unknown
//               command; the command stops there)
//    1 CMD      1 LOAD_W, 2 LOAD_A, 3 LOAD_O, 4 STORE_A, 5 STORE_O, 6 MATMUL
//    2 MADDR    DMA: main-memory byte address (bits 1:0 ignored)
//    3 LADDR    DMA: element address in the engine's memory
//    4 LEN      DMA: words of main memory
//    5 ABASE    MATMUL: word of A where the input begins
//    6 WBASE    MATMUL: word of W where the weights begin
//    7 K        MATMUL: inputs per output (words of A read per tile)
//    8 OBASE    MATMUL: word of A (or O, with RAW) where the output goes
//    9 FLAGS    bit 0 RELU, bit 1 RAW, bit 2 BIAS, bits 12:8 SHIFT
//   10 NT       MATMUL: tiles of N output columns
//   11 BBASE    MATMUL: word of O holding the biases of tile 0
//   12 CYCLES   cycles spent busy (any write clears it)
//   13 INFO     read only: N in bits 7:0, the address bits of A, W and O
//               in 15:8, 23:16, 31:24
`default_nettype none

module npu #(
    parameter N    = 8,     // the grid is N x N; a multiple of 4
    parameter AW_A = 10,    // A: 2**AW_A words of N bytes
    parameter AW_W = 10,    // W: 2**AW_W words of N bytes
    parameter AW_O = 6      // O: 2**AW_O words of N x 32 bits
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        reg_sel,
    input  wire [3:0]  reg_addr,
    input  wire        reg_we,
    input  wire [31:0] reg_wdata,
    output reg  [31:0] reg_rdata,
    output wire        m_valid,
    output wire [31:0] m_addr,
    output wire        m_we,
    output wire [31:0] m_wdata,
    input  wire        m_ready,
    input  wire        m_err,
    input  wire [31:0] m_rdata,
    output wire        busy
);
    localparam LG_N  = N <= 4 ? 2 : N <= 8 ? 3 : N <= 16 ? 4 : N <= 32 ? 5 : 6;
    localparam [2:0] C_LOAD_W = 3'd1, C_LOAD_A = 3'd2, C_LOAD_O = 3'd3,
                     C_STORE_A = 3'd4, C_STORE_O = 3'd5, C_MATMUL = 3'd6;
    localparam [3:0] S_IDLE  = 4'd0,
                     S_LDREQ = 4'd1,    // a word of main memory asked for
                     S_STRD  = 4'd2,    // a local word addressed
                     S_STREQ = 4'd3,    // writing it to main memory
                     S_STWT  = 4'd8,    // it is being read
                     S_STCAP = 4'd9,    // it is here: kept
                     S_BIAS  = 4'd4,    // the bias word addressed
                     S_BWT   = 4'd10,   // it is being read
                     S_CLEAR = 4'd5,    // sums set to the bias, the grid emptied
                     S_GRID  = 4'd6,    // words streaming through the grid
                     S_OUT   = 4'd7;    // columns written out
    localparam [31:0] P_N = N, P_AW_A = AW_A, P_AW_W = AW_W, P_AW_O = AW_O;

    // ------------------------------------------------------------ registers
    reg  [2:0]  cmd;
    reg  [31:0] maddr, laddr, len, abase, wbase, kreg, obase, nt, bbase, cycles;
    reg  [12:0] flags;
    reg  [2:0]  c_cmd;              // CMD and FLAGS as the command started
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [12:0] c_flags;            // bits 7:3 are always 0
    /* verilator lint_on UNUSEDSIGNAL */
    reg         done, err;
    reg  [3:0]  st;
    assign busy = st != S_IDLE;

    always @(*) begin
        case (reg_addr)
            4'd0:  reg_rdata = {29'd0, err, done, busy};
            4'd1:  reg_rdata = {29'd0, cmd};
            4'd2:  reg_rdata = maddr;
            4'd3:  reg_rdata = laddr;
            4'd4:  reg_rdata = len;
            4'd5:  reg_rdata = abase;
            4'd6:  reg_rdata = wbase;
            4'd7:  reg_rdata = kreg;
            4'd8:  reg_rdata = obase;
            4'd9:  reg_rdata = {19'd0, flags};
            4'd10: reg_rdata = nt;
            4'd11: reg_rdata = bbase;
            4'd12: reg_rdata = cycles;
            4'd13: reg_rdata = {P_AW_O[7:0], P_AW_W[7:0], P_AW_A[7:0], P_N[7:0]};
            default: reg_rdata = 32'd0;
        endcase
    end

    wire wr    = reg_sel && reg_we;
    wire start = wr && reg_addr == 4'd0 && reg_wdata[0] && !busy;

    // ------------------------------------------------------------- memories
    // Synchronous read, one access per cycle; writes per lane.
    reg  [AW_A-1:0]   a_addr;
    reg  [N-1:0]      a_we;
    reg  [N*8-1:0]    a_wdata;
    reg  [N*8-1:0]    a_rdata;
    reg  [AW_W-1:0]   w_addr;
    reg  [N-1:0]      w_we;
    reg  [N*8-1:0]    w_wdata;
    reg  [N*8-1:0]    w_rdata;
    reg  [AW_O-1:0]   o_addr;
    reg  [N-1:0]      o_we;
    reg  [N*32-1:0]   o_wdata;
    reg  [N*32-1:0]   o_rdata;

    reg [N*8-1:0]  amem [0:(1<<AW_A)-1];
    reg [N*8-1:0]  wmem [0:(1<<AW_W)-1];
    reg [N*32-1:0] omem [0:(1<<AW_O)-1];

    integer l;
    always @(posedge clk) begin
        a_rdata <= amem[a_addr];
        for (l = 0; l < N; l = l + 1)
            if (a_we[l]) amem[a_addr][l*8 +: 8] <= a_wdata[l*8 +: 8];
    end
    always @(posedge clk) begin
        w_rdata <= wmem[w_addr];
        for (l = 0; l < N; l = l + 1)
            if (w_we[l]) wmem[w_addr][l*8 +: 8] <= w_wdata[l*8 +: 8];
    end
    always @(posedge clk) begin
        o_rdata <= omem[o_addr];
        for (l = 0; l < N; l = l + 1)
            if (o_we[l]) omem[o_addr][l*32 +: 32] <= o_wdata[l*32 +: 32];
    end

    // ------------------------------------------------------------ the grid
    // fa[i]: what enters row i from the left; fb[j]: column j from above.
    // Each unit keeps the A value and the B value it last used (passed on
    // next cycle) and its sum.
    wire [7:0]  fa [0:N-1];
    wire [7:0]  fb [0:N-1];
    reg  [7:0]  pa [0:N*N-1];
    reg  [7:0]  pb [0:N*N-1];
    reg  [31:0] acc [0:N*N-1];
    reg         grid_clear, grid_run;
    reg  [31:0] bias_w [0:N-1];      // the value each column's sums start from

    // The words just read, or zeros outside the K words. A word addressed
    // in cycle c (a_addr, w_addr set at its end) is read at the end of c+1
    // and fed in c+2: feed_p and feed_ok follow it.
    reg         feed_p, feed_ok;
    wire [N*8-1:0] a_in = feed_ok ? a_rdata : {N*8{1'b0}};
    wire [N*8-1:0] w_in = feed_ok ? w_rdata : {N*8{1'b0}};

    genvar gi, gj, gs;
    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_skew
            if (gi == 0) begin : g_d0
                assign fa[gi] = a_in[7:0];
                assign fb[gi] = w_in[7:0];
            end else begin : g_dn
                // Lane gi waits gi cycles.
                reg [7:0] da [0:gi-1];
                reg [7:0] db [0:gi-1];
                for (gs = 0; gs < gi; gs = gs + 1) begin : g_st
                    wire [7:0] da_in, db_in;
                    if (gs == 0) begin : g_first
                        assign da_in = a_in[gi*8 +: 8];
                        assign db_in = w_in[gi*8 +: 8];
                    end else begin : g_next
                        assign da_in = da[gs-1];
                        assign db_in = db[gs-1];
                    end
                    always @(posedge clk) begin
                        if (grid_clear) begin
                            da[gs] <= 8'd0;
                            db[gs] <= 8'd0;
                        end else if (grid_run) begin
                            da[gs] <= da_in;
                            db[gs] <= db_in;
                        end
                    end
                end
                assign fa[gi] = da[gi-1];
                assign fb[gi] = db[gi-1];
            end
        end

        for (gi = 0; gi < N; gi = gi + 1) begin : g_row
            for (gj = 0; gj < N; gj = gj + 1) begin : g_col
                wire [7:0] ain, bin;
                if (gj == 0) begin : g_left
                    assign ain = fa[gi];
                end else begin : g_inner_a
                    assign ain = pa[gi*N + gj - 1];
                end
                if (gi == 0) begin : g_top
                    assign bin = fb[gj];
                end else begin : g_inner_b
                    assign bin = pb[(gi-1)*N + gj];
                end
                wire signed [15:0] prod = $signed(ain) * $signed(bin);
                always @(posedge clk) begin
                    if (grid_clear) begin
                        pa[gi*N + gj]  <= 8'd0;
                        pb[gi*N + gj]  <= 8'd0;
                        acc[gi*N + gj] <= bias_w[gj];
                    end else if (grid_run) begin
                        pa[gi*N + gj]  <= ain;
                        pb[gi*N + gj]  <= bin;
                        acc[gi*N + gj] <= acc[gi*N + gj] + {{16{prod[15]}}, prod};
                    end
                end
            end
        end
    endgenerate

    // ------------------------------------------------------- requantisation
    reg  [LG_N-1:0] col;             // the column being written out
    reg  [N*32-1:0] col_raw;
    reg  [N*8-1:0]  col_q;
    reg  signed [32:0] v;
    wire [31:0]     col32 = {{(32 - LG_N){1'b0}}, col};
    integer qi;
    always @(*) begin
        for (qi = 0; qi < N; qi = qi + 1) begin
            col_raw[qi*32 +: 32] = acc[qi*N + col32];
            v = {acc[qi*N + col32][31], acc[qi*N + col32]};
            if (c_flags[0] && v[32])
                v = 33'sd0;
            if (c_flags[12:8] != 5'd0)
                v = (v + (33'sd1 <<< (c_flags[12:8] - 5'd1))) >>> c_flags[12:8];
            col_q[qi*8 +: 8] = v > 33'sd127 ? 8'h7f : v < -33'sd128 ? 8'h80 : v[7:0];
        end
    end

    // ------------------------------------------------------------- control
    reg  [31:0] c_maddr, c_laddr, c_len, c_k, c_cnt, c_nt, c_t;
    // Indices wrap at each memory's size: their high bits are not used.
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [31:0] c_abase, c_wt, c_obase, c_bbase;   // c_wt: this tile's weights
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [31:0] st_word;            // the word being written to main memory
    wire        dma_o = c_cmd == C_LOAD_O || c_cmd == C_STORE_O;

    assign m_valid = st == S_LDREQ || st == S_STREQ;
    assign m_addr  = {c_maddr[31:2], 2'b00};
    assign m_we    = st == S_STREQ;
    assign m_wdata = st_word;

    // The local word and lane(s) the DMA's element address names.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]     el_word = c_laddr >> LG_N;     // wraps, as above
    /* verilator lint_on UNUSEDSIGNAL */
    wire [LG_N-1:0] el_lane = c_laddr[LG_N-1:0];
    wire [31:0]     lane32  = {{(32 - LG_N){1'b0}}, el_lane};

    // c_cnt in S_GRID: the word of A and W addressed in this cycle. Word
    // c is fed in cycle c + 2 and reaches unit (i, j) in cycle c + 2 + i +
    // j; the last product, of word K-1 in unit (N-1, N-1), is added in
    // cycle K + 2N - 1, which is the first of S_OUT.
    wire [31:0] grid_last = c_k + 2 * N - 2;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0] t_n      = c_t << LG_N;     // wraps, as above
    /* verilator lint_on UNUSEDSIGNAL */

    integer bi;
    always @(posedge clk) begin
        a_we <= {N{1'b0}};
        w_we <= {N{1'b0}};
        o_we <= {N{1'b0}};
        grid_clear <= 1'b0;
        if (rst) begin
            st      <= S_IDLE;
            cmd     <= 3'd0;
            maddr   <= 32'd0; laddr <= 32'd0; len <= 32'd0;
            abase   <= 32'd0; wbase <= 32'd0; kreg <= 32'd0; obase <= 32'd0;
            flags   <= 13'd0; nt <= 32'd0; bbase <= 32'd0; cycles <= 32'd0;
            done    <= 1'b0;
            err     <= 1'b0;
            grid_run <= 1'b0;
            feed_p  <= 1'b0;
            feed_ok <= 1'b0;
        end else begin
            if (busy)
                cycles <= cycles + 32'd1;
            if (wr) begin
                case (reg_addr)
                    4'd1:  cmd   <= reg_wdata[2:0];
                    4'd2:  maddr <= reg_wdata;
                    4'd3:  laddr <= reg_wdata;
                    4'd4:  len   <= reg_wdata;
                    4'd5:  abase <= reg_wdata;
                    4'd6:  wbase <= reg_wdata;
                    4'd7:  kreg  <= reg_wdata;
                    4'd8:  obase <= reg_wdata;
                    4'd9:  flags <= reg_wdata[12:0] & 13'h1f07;
                    4'd10: nt    <= reg_wdata;
                    4'd11: bbase <= reg_wdata;
                    4'd12: cycles <= 32'd0;
                    default: ;
                endcase
            end

            case (st)
            S_IDLE: if (start) begin
                done    <= 1'b0;
                err     <= 1'b0;
                c_maddr <= maddr;
                c_laddr <= laddr;
                c_len   <= len;
                c_k     <= kreg;
                c_nt    <= nt;
                c_t     <= 32'd0;
                c_abase <= abase;
                c_wt    <= wbase;
                c_obase <= obase;
                c_bbase <= bbase;
                c_cmd   <= cmd;
                c_flags <= flags;
                case (cmd)
                    C_LOAD_W, C_LOAD_A, C_LOAD_O:
                        if (len == 32'd0) done <= 1'b1; else st <= S_LDREQ;
                    C_STORE_A, C_STORE_O:
                        if (len == 32'd0) done <= 1'b1; else st <= S_STRD;
                    C_MATMUL:
                        if (nt == 32'd0) done <= 1'b1; else st <= S_BIAS;
                    default: begin
                        err  <= 1'b1;
                        done <= 1'b1;
                    end
                endcase
            end

            // ---- DMA into the engine
            S_LDREQ: if (m_ready) begin
                if (m_err) begin
                    err  <= 1'b1;
                    done <= 1'b1;
                    st   <= S_IDLE;
                end else begin
                    if (dma_o) begin
                        o_addr <= el_word[AW_O-1:0];
                        for (bi = 0; bi < N; bi = bi + 1) begin
                            o_wdata[bi*32 +: 32] <= m_rdata;
                            o_we[bi] <= bi == lane32;
                        end
                    end else begin
                        for (bi = 0; bi < N; bi = bi + 1) begin
                            // Lanes el_lane .. el_lane+3 take the word's bytes.
                            a_wdata[bi*8 +: 8] <= m_rdata[(bi % 4)*8 +: 8];
                            w_wdata[bi*8 +: 8] <= m_rdata[(bi % 4)*8 +: 8];
                            if (c_cmd == C_LOAD_A) a_we[bi] <= bi / 4 == lane32 / 4;
                            if (c_cmd == C_LOAD_W) w_we[bi] <= bi / 4 == lane32 / 4;
                        end
                        a_addr <= el_word[AW_A-1:0];
                        w_addr <= el_word[AW_W-1:0];
                    end
                    c_maddr <= c_maddr + 32'd4;
                    c_laddr <= c_laddr + (dma_o ? 32'd1 : 32'd4);
                    c_len   <= c_len - 32'd1;
                    if (c_len == 32'd1) begin
                        done <= 1'b1;
                        st   <= S_IDLE;
                    end
                end
            end

            // ---- DMA out of the engine
            S_STRD: begin
                a_addr <= el_word[AW_A-1:0];
                o_addr <= el_word[AW_O-1:0];
                st     <= S_STWT;
            end
            S_STWT: st <= S_STCAP;
            S_STCAP: begin
                if (dma_o)
                    st_word <= o_rdata[el_lane*32 +: 32];
                else
                    st_word <= a_rdata[(lane32 / 4) * 32 +: 32];
                st <= S_STREQ;
            end
            S_STREQ: begin
                if (m_ready) begin
                    if (m_err) begin
                        err  <= 1'b1;
                        done <= 1'b1;
                        st   <= S_IDLE;
                    end else begin
                        c_maddr <= c_maddr + 32'd4;
                        c_laddr <= c_laddr + (dma_o ? 32'd1 : 32'd4);
                        c_len   <= c_len - 32'd1;
                        if (c_len == 32'd1) begin
                            done <= 1'b1;
                            st   <= S_IDLE;
                        end else
                            st <= S_STRD;
                    end
                end
            end

            // ---- MATMUL, one tile at a time
            S_BIAS: begin
                o_addr <= c_bbase[AW_O-1:0] + c_t[AW_O-1:0];
                st     <= S_BWT;
            end
            S_BWT: st <= S_CLEAR;
            S_CLEAR: begin
                for (bi = 0; bi < N; bi = bi + 1)
                    bias_w[bi] <= c_flags[2] ? o_rdata[bi*32 +: 32] : 32'd0;
                st     <= S_GRID;
                c_cnt  <= 32'd0;
                // The grid is emptied in the next cycle, when bias_w is set.
                grid_clear <= 1'b1;
                feed_p  <= 1'b0;
                feed_ok <= 1'b0;
                grid_run <= 1'b0;
            end
            S_GRID: begin
                // Address word c_cnt; it is fed in the next cycle.
                a_addr   <= c_abase[AW_A-1:0] + c_cnt[AW_A-1:0];
                w_addr   <= c_wt[AW_W-1:0] + c_cnt[AW_W-1:0];
                feed_p   <= c_cnt < c_k;
                feed_ok  <= feed_p;
                grid_run <= 1'b1;
                c_cnt    <= c_cnt + 32'd1;
                if (c_cnt == grid_last) begin
                    st  <= S_OUT;
                    col <= {LG_N{1'b0}};
                end
            end
            S_OUT: begin
                grid_run <= 1'b0;
                feed_p   <= 1'b0;
                feed_ok  <= 1'b0;
                if (grid_run) begin
                    // The grid's last cycle; nothing to write yet.
                end else begin
                    a_addr <= c_obase[AW_A-1:0] + t_n[AW_A-1:0] + {{(AW_A > LG_N ? AW_A - LG_N : 0){1'b0}}, col};
                    o_addr <= c_obase[AW_O-1:0] + t_n[AW_O-1:0] + {{(AW_O > LG_N ? AW_O - LG_N : 0){1'b0}}, col};
                    a_wdata <= col_q;
                    o_wdata <= col_raw;
                    if (c_flags[1]) o_we <= {N{1'b1}}; else a_we <= {N{1'b1}};
                    col <= col + 1'b1;
                    if (col32 == N - 1) begin
                        c_t  <= c_t + 32'd1;
                        c_wt <= c_wt + c_k;
                        if (c_t + 32'd1 == c_nt) begin
                            done <= 1'b1;
                            st   <= S_IDLE;
                        end else
                            st <= S_BIAS;
                    end
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule
