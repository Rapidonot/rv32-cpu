// What the shared data bus of several cores carries: counters read from
// rtl_mp/mp_bus.v by hierarchical reference, a line of them written to
// the file +mp_where=<file> every MPW_EVERY clock cycles (the counts of
// those cycles, not since reset). Included by tb/tb_soc.v only when
// MP_WHERE and SOC_MP are defined; nothing in the gate defines MP_WHERE,
// and nothing here drives a signal of the design. docs/OOO.md, "Several
// of this core", "Where the bus's cycles go".
//
// A line: the cycle it ends at, then for each core
//   r   reads the bus accepted from it
//   w   writes the bus accepted from it
//   wait  cycles it asked and was not served
//   lock  cycles it held the bus lock
//   snoop  writes of other cores it was shown
//   colour a b c d  its writes by bits 13:12 of the address: which quarter
//          of a direct-mapped cache of 16 KiB the word's page falls in
`define MPB tb_soc.soc.cores.bus
`ifndef MPW_EVERY
`define MPW_EVERY 1000000
`endif
    integer    mpw_f, mpw_i;
    reg [63:0] mpw_cyc;
    reg [31:0] mpw_r [0:`SOC_MP-1];
    reg [31:0] mpw_w [0:`SOC_MP-1];
    reg [31:0] mpw_wait [0:`SOC_MP-1];
    reg [31:0] mpw_lock [0:`SOC_MP-1];
    reg [31:0] mpw_snoop [0:`SOC_MP-1];
    reg [31:0] mpw_col [0:4*`SOC_MP-1];
    reg [1023:0] mpw_name;
    initial begin
        mpw_f = 0; mpw_cyc = 0;
        for (mpw_i = 0; mpw_i < `SOC_MP; mpw_i = mpw_i + 1) begin
            mpw_r[mpw_i] = 0; mpw_w[mpw_i] = 0; mpw_wait[mpw_i] = 0; mpw_lock[mpw_i] = 0; mpw_snoop[mpw_i] = 0;
        end
        for (mpw_i = 0; mpw_i < 4*`SOC_MP; mpw_i = mpw_i + 1) mpw_col[mpw_i] = 0;
        if ($value$plusargs("mp_where=%s", mpw_name)) mpw_f = $fopen(mpw_name, "w");
    end
    always @(posedge clk) if (mpw_f != 0 && !rst) begin
        mpw_cyc = mpw_cyc + 1;
        for (mpw_i = 0; mpw_i < `SOC_MP; mpw_i = mpw_i + 1) begin
            if (`MPB.c_req_valid[mpw_i] && `MPB.c_req_ready[mpw_i]) begin
                if (`MPB.c_req_wstrb[4*mpw_i +: 4] != 4'd0) begin
                    mpw_w[mpw_i] = mpw_w[mpw_i] + 1;
                    mpw_col[4*mpw_i + {30'd0, `MPB.c_req_addr[32*mpw_i + 12 +: 2]}] = mpw_col[4*mpw_i + {30'd0, `MPB.c_req_addr[32*mpw_i + 12 +: 2]}] + 1;
                end
                else mpw_r[mpw_i] = mpw_r[mpw_i] + 1;
            end
            if (`MPB.c_req_valid[mpw_i] && !`MPB.c_req_ready[mpw_i]) mpw_wait[mpw_i] = mpw_wait[mpw_i] + 1;
            if (`MPB.c_lock_grant[mpw_i]) mpw_lock[mpw_i] = mpw_lock[mpw_i] + 1;
            if (`MPB.c_snoop_valid[mpw_i]) mpw_snoop[mpw_i] = mpw_snoop[mpw_i] + 1;
        end
        if (mpw_cyc % `MPW_EVERY == 0) begin
            $fwrite(mpw_f, "%0d", mpw_cyc);
            for (mpw_i = 0; mpw_i < `SOC_MP; mpw_i = mpw_i + 1) begin
                $fwrite(mpw_f, "  core %0d: r %0d w %0d wait %0d lock %0d snoop %0d colour %0d %0d %0d %0d", mpw_i,
                        mpw_r[mpw_i], mpw_w[mpw_i], mpw_wait[mpw_i], mpw_lock[mpw_i], mpw_snoop[mpw_i],
                        mpw_col[4*mpw_i], mpw_col[4*mpw_i+1], mpw_col[4*mpw_i+2], mpw_col[4*mpw_i+3]);
                mpw_col[4*mpw_i] = 0; mpw_col[4*mpw_i+1] = 0; mpw_col[4*mpw_i+2] = 0; mpw_col[4*mpw_i+3] = 0;
                mpw_r[mpw_i] = 0; mpw_w[mpw_i] = 0; mpw_wait[mpw_i] = 0; mpw_lock[mpw_i] = 0; mpw_snoop[mpw_i] = 0;
            end
            $fwrite(mpw_f, "\n");
            $fflush(mpw_f);
        end
    end
`undef MPB
