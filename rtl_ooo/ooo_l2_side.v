// rtl_ooo/ooo_l2_side.v - one side's requests under way at the second-
// level cache (rtl_ooo/ooo_l2.v, where what this is for is said): slots
// in the order of the requests. A request answered from the cache has
// its word from the cycle it was accepted and is `done` L2_LAT cycles
// later; one that went to memory is done when memory's answer comes
// (bq: which slots those are, oldest first). The oldest slot is handed
// on when it is done, or in the very cycle memory answers it.
`default_nettype none

module ooo_l2_side #(
    parameter L2_LAT = 3
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        fire,            // a request is accepted
    input  wire        hit,             // ... and answered from the cache, with `data`
    input  wire [29:0] word,
    input  wire [31:0] data,
    input  wire        keep,            // ... or sent to memory, and its answer may be kept
    input  wire        w_en,            // a write is accepted by the bus
    input  wire [29:0] w_word,
    input  wire        k_en,            // ... or another core's is, by the bus the cores share
    input  wire [29:0] k_word,
    input  wire        m_valid,         // memory answers its oldest request
    input  wire        m_err,
    input  wire [31:0] m_rdata,
    output wire        rsp_valid,
    output wire        rsp_err,
    output wire [31:0] rsp_rdata,
    output wire        x_keep,          // memory's answer now is to go into the cache
    output wire [29:0] x_word
);
    reg  [15:0] s_done;
    reg  [15:0] s_err;
    reg  [15:0] s_keep;
    reg  [31:0] s_data [0:15];
    reg  [29:0] s_word [0:15];
    reg  [3:0]  h, t;                   // the oldest slot, the next free one
    reg  [4:0]  cnt;
    reg  [3:0]  bq [0:15];              // the slots of the requests memory has, oldest first
    reg  [3:0]  bq_h, bq_t;
    wire [3:0]  m_slot = bq[bq_h];

    // Hits on their way: the slot, for L2_LAT cycles.
    wire        due;
    wire [3:0]  due_slot;
    generate
        if (L2_LAT == 0) begin : now
            assign due      = fire && hit;
            assign due_slot = t;
        end else begin : later
            localparam LAST = L2_LAT - 1;
            reg [LAST:0] hv;
            reg [3:0]    hs [0:LAST];
            integer      k;
            always @(posedge clk) begin
                for (k = LAST; k > 0; k = k - 1) begin
                    hv[k] <= !rst && hv[k-1];
                    hs[k] <= hs[k-1];
                end
                hv[0] <= !rst && fire && hit;
                hs[0] <= t;
            end
            assign due      = hv[LAST];
            assign due_slot = hs[LAST];
        end
    endgenerate

    wire m_now = m_valid && m_slot == h;        // memory answers the oldest request of all
    assign rsp_valid = cnt != 5'd0 && (s_done[h] || m_now);
    assign rsp_err   = s_done[h] ? s_err[h]  : m_err;
    assign rsp_rdata = s_done[h] ? s_data[h] : m_rdata;
    assign x_keep    = m_valid && !m_err && s_keep[m_slot];
    assign x_word    = s_word[m_slot];

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            h      <= 4'd0;
            t      <= 4'd0;
            cnt    <= 5'd0;
            bq_h   <= 4'd0;
            bq_t   <= 4'd0;
            s_done <= 16'd0;
            s_keep <= 16'd0;
        end else begin
            // A write makes every answer to its word that is on its way
            // older than memory.
            if (w_en)
                for (i = 0; i < 16; i = i + 1)
                    if (s_word[i] == w_word)
                        s_keep[i] <= 1'b0;
            if (k_en)
                for (i = 0; i < 16; i = i + 1)
                    if (s_word[i] == k_word)
                        s_keep[i] <= 1'b0;
            if (due && L2_LAT != 0)
                s_done[due_slot] <= 1'b1;
            if (m_valid) begin
                s_done[m_slot] <= 1'b1;
                s_err[m_slot]  <= m_err;
                s_data[m_slot] <= m_rdata;
                s_keep[m_slot] <= 1'b0;
                bq_h           <= bq_h + 4'd1;
            end
            if (rsp_valid) begin
                s_done[h] <= 1'b0;
                h         <= h + 4'd1;
            end
            if (fire) begin
                s_done[t] <= hit && L2_LAT == 0;
                s_err[t]  <= 1'b0;
                s_keep[t] <= keep;
                s_data[t] <= data;
                s_word[t] <= word;
                t         <= t + 4'd1;
                if (!hit) begin
                    bq[bq_t] <= t;
                    bq_t     <= bq_t + 4'd1;
                end
            end
            cnt <= cnt + {4'd0, fire} - {4'd0, rsp_valid};
        end
    end
endmodule

`default_nettype wire
