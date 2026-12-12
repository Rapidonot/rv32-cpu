// Where the out-of-order core's cycles go: counters read from the core by
// hierarchical reference, printed when the simulation ends. Included by
// tb/tb_soc.v only when OOO_WHERE is defined (make ooo-where); nothing in
// the gate defines it, and nothing here drives a signal of the design.
// For Verilator only (a `final` block). docs/OOO.md, "Where the cycles go".
//
// Every counter is a count of clock cycles since reset.
//
//   renamed n      the group renamed in the cycle had n instructions
//   short: ...     why slot n, the first not taken, was not (one reason a
//                  cycle, the first that applies, in the order printed)
//   retired n      n entries left the reorder buffer
//   stuck: ...     what the oldest entry that did not retire was
//   port: ...      the memory port and the second load
`define W tb_soc.soc.core

    reg [63:0] w_cyc, w_occ, w_iqocc, w_flush;
    reg [63:0] w_nd [0:4];
    reg [63:0] w_why [0:9];
    reg [63:0] w_ret [0:4];
    reg [63:0] w_stuck [0:9];
    reg [63:0] w_port [0:15];
    reg [63:0] w_fv [0:4];
    reg [63:0] w_sub [0:15];
    reg [63:0] w_left [0:4];
    integer    wi;
    initial begin
        w_cyc = 0; w_occ = 0; w_iqocc = 0; w_flush = 0;
        for (wi = 0; wi < 5; wi = wi + 1) begin w_nd[wi] = 0; w_ret[wi] = 0; w_fv[wi] = 0; end
        for (wi = 0; wi < 10; wi = wi + 1) begin w_why[wi] = 0; w_stuck[wi] = 0; end
        for (wi = 0; wi < 5; wi = wi + 1) w_left[wi] = 0;
        for (wi = 0; wi < 16; wi = wi + 1) begin w_port[wi] = 0; w_sub[wi] = 0; end
    end

    // Slot n of the group: what the group logic saw there.
    reg        ws_open, ws_valid, ws_ok, ws_2ndctl, ws_rob, ws_fl, ws_iq, ws_prev_head;
    reg [2:0]  ws_n;
    reg [3:0]  ws_why;
    always @* begin
        ws_n = `W.nd;
        ws_open = 1'b0; ws_prev_head = 1'b0;
        case (ws_n)
            3'd0: begin ws_open = `W.grp[0].open; end
            3'd1: begin ws_open = `W.grp[1].open; ws_prev_head = `W.s_athead[0]; end
            3'd2: begin ws_open = `W.grp[2].open; ws_prev_head = `W.s_athead[1]; end
            3'd3: begin ws_open = `W.grp[3].open; ws_prev_head = `W.s_athead[2]; end
            default: ;
        endcase
        ws_valid  = `W.f_valid[ws_n[1:0]];
        ws_ok     = `W.s_ok[ws_n[1:0]];
        ws_2ndctl = `W.s_isctl[ws_n[1:0]] && `W.kc != ws_n[1:0];
        ws_rob    = !({1'b0, `W.count} + {{(`W.RB-1){1'b0}}, ws_n} < `W.NR);
        // (As many registers and queue entries as slots before it, at
        // most: the exact test is the core's; this one says "none left
        // even if every slot before took one", or the exact one for slot 0.)
        ws_fl     = `W.s_dest[ws_n[1:0]] &&
                    !({{(`W.PB-2){1'b0}}, ws_n == 3'd0 ? 3'd0 : ws_n == 3'd1 ? `W.grp[1].dst : ws_n == 3'd2 ? `W.grp[2].dst : `W.grp[3].dst} < `W.fl_free);
        ws_iq     = !`W.s_athead[ws_n[1:0]] &&
                    !(`W.iq_n + {{(`W.QB-2){1'b0}}, ws_n == 3'd0 ? 3'd0 : ws_n == 3'd1 ? `W.grp[1].iq : ws_n == 3'd2 ? `W.grp[2].iq : `W.grp[3].iq} < `W.IQ_SIZE);
        ws_why = (`W.flush || `W.halt) ? 4'd0 :      // dropping, or halted
                 !ws_open && ws_prev_head ? 4'd1 :   // behind one done at the head
                 !ws_open ? 4'd2 :                   // behind a jump or a branch predicted taken
                 !ws_valid ? 4'd3 :                  // the fetch unit had no more
                 !ws_ok ? 4'd4 :                     // a trap: slot 0 only
                 ws_2ndctl ? 4'd5 :                  // a second branch or jump
                 ws_rob ? 4'd6 :                     // the reorder buffer is full
                 ws_fl ? 4'd7 :                      // no free register
                 ws_iq ? 4'd8 : 4'd9;                // the issue queue is full; none of these
    end

    // The oldest entry that does not retire in this cycle.
    reg [`W.RB-1:0] we;
    reg [3:0]       we_why;
    reg [2:0]       wr_n;
    always @* begin
        wr_n = (`W.n_ret > 4'd4) ? 3'd4 : `W.n_ret[2:0];
        we   = `W.head + `W.n_ret_w[`W.RB-1:0];
        we_why = ({1'b0, `W.count} == {{(`W.RB-2){1'b0}}, `W.n_ret}) ? 4'd0 :   // nothing left in the buffer
                 `W.r_trap[we] ? 4'd1 :                                 // a trap (head only)
                 (!`W.r_done[we] && `W.r_load[we]) ? 4'd2 :             // a load not yet answered
                 (`W.r_load[we] && `W.r_slow[we]) ? 4'd3 :              // a load to be made at the head
                 (`W.r_store[we] && !`W.r_cap[we] && !`W.r_aknown[we]) ? 4'd4 :  // a store whose address is not taken
                 (`W.r_store[we] && !`W.r_cap[we]) ? 4'd5 :             // a store whose data is not taken
                 (`W.r_store[we] && `W.n_ret != 4'd0) ? 4'd6 :          // a ready store, not at the head
                 `W.r_store[we] ? 4'd7 :                                // a ready store at the head, not written
                 !`W.r_done[we] ? 4'd8 : 4'd9;                          // not executed; anything else
    end

    // That entry in the issue queue, if it is there: waiting for an
    // operand, ready and not taken, set aside (a load whose word is on
    // its way); or not there: taken, and under way.
    reg [1:0] wk;          // 0 operand, 1 ready, 2 set aside, 3 not in the queue
    reg       wk_md;       // a multiplication or division (known only in the queue)
    reg       wk_d;        // its second operand is there (a store's data)
    reg       wk_sel;      // it is the one its unit takes in this cycle
    reg [`W.QB:0] wk_i;
    integer   wj;
    always @* begin
        wk = 2'd3; wk_md = 1'b0; wk_d = 1'b0; wk_sel = 1'b0; wk_i = 0;
        for (wj = 0; wj < `W.IQ_SIZE; wj = wj + 1)
            if (`W.q_v[wj] && `W.q_rob[wj] == we) begin
                wk_md = `W.q_k[wj] == 2'd1;
                wk_d  = `W.q_r2[wj];
                wk_i  = wj[`W.QB:0];
                // (Chosen by the selection; whether the unit then goes
                // is the unit's business: a load chosen may still wait.)
                wk_sel = (`W.q_k[wj] == 2'd0) ? ((`W.sel_alu_v && `W.sel_alu == wk_i) ||
                                                 (`W.sel_x_v[0] && `W.sel_x[`W.QB:0] == wk_i) ||
                                                 (`W.sel_x_v[1] && `W.sel_x[2*`W.QB+1:`W.QB+1] == wk_i)) :
                         (`W.q_k[wj] == 2'd1) ? ((`W.sel_md_v && `W.sel_md == wk_i) || (`W.sel_mp_v && `W.sel_mp == wk_i)) :
                         (`W.q_k[wj] == 2'd2) ? ((`W.go_mem && `W.sel_mem_v && `W.sel_mem == wk_i) ||
                                                 (`W.go_m2 && `W.sel_m2 == wk_i)) :
                                                ((`W.m_turn && `W.sel_mem_v && `W.sel_mem == wk_i) ||
                                                 (`W.sel_sd_v && `W.sel_sd == wk_i));
                wk    = `W.q_pk[wj] ? 2'd2 :
                        (`W.q_r1[wj] && (`W.q_r2[wj] || `W.q_k[wj] == 2'd3)) ? 2'd1 : 2'd0;
            end
    end

    // Ready for the memory port, in the issue queue.
    reg [4:0] wq_ld, wq_sa;
    integer   wq;
    always @* begin
        wq_ld = 5'd0; wq_sa = 5'd0;
        for (wq = 0; wq < `W.IQ_SIZE; wq = wq + 1) begin
            if (`W.q_v[wq] && `W.q_r1[wq] && `W.q_r2[wq] && `W.q_k[wq] == 2'd2 && !`W.q_pk[wq]) wq_ld = wq_ld + 5'd1;
            if (`W.q_v[wq] && `W.q_r1[wq] && `W.q_k[wq] == 2'd3 && !`W.q_ad[wq]) wq_sa = wq_sa + 5'd1;
        end
    end
    wire [2:0] w_nfv = {2'd0, `W.f_valid[0]} + {2'd0, `W.f_valid[1]} + {2'd0, `W.f_valid[2]} + {2'd0, `W.f_valid[3]};

    always @(posedge clk) if (!rst) begin
        w_cyc   <= w_cyc + 64'd1;
        w_occ   <= w_occ + {{(63-`W.RB){1'b0}}, `W.count};
        w_iqocc <= w_iqocc + {{(63-`W.QB){1'b0}}, `W.iq_n};
        if (`W.flush) w_flush <= w_flush + 64'd1;
        w_nd[ws_n] <= w_nd[ws_n] + 64'd1;
        w_fv[w_nfv] <= w_fv[w_nfv] + 64'd1;
        if (ws_n != 3'd4) w_why[ws_why] <= w_why[ws_why] + 64'd1;
        w_ret[wr_n] <= w_ret[wr_n] + 64'd1;
        if (wr_n != 3'd4) w_stuck[we_why] <= w_stuck[we_why] + 64'd1;
        if (wr_n != 3'd4 && (we_why == 4'd2 || we_why == 4'd4 || we_why == 4'd5 || we_why == 4'd8) &&
            wk == 2'd1 && !wk_sel)
            w_left[we_why == 4'd2 ? 0 : we_why == 4'd4 ? 1 : we_why == 4'd5 ? 2 : wk_md ? 4 : 3] <=
                w_left[we_why == 4'd2 ? 0 : we_why == 4'd4 ? 1 : we_why == 4'd5 ? 2 : wk_md ? 4 : 3] + 64'd1;
        if (wr_n != 3'd4 && we_why == 4'd2) w_sub[{2'd0, wk}] <= w_sub[{2'd0, wk}] + 64'd1;
        if (wr_n != 3'd4 && we_why == 4'd8) w_sub[{1'b1, wk_md, wk}] <= w_sub[{1'b1, wk_md, wk}] + 64'd1;
        if (wr_n != 3'd4 && we_why == 4'd4) w_sub[{2'd1, wk}] <= w_sub[{2'd1, wk}] + 64'd1;
        if (wr_n != 3'd4 && we_why == 4'd5) begin
            if (wk == 2'd3)       w_sub[6]  <= w_sub[6]  + 64'd1;   // not in the queue
            else if (wk_d)        w_sub[7]  <= w_sub[7]  + 64'd1;   // its data is ready
            else                  w_sub[10] <= w_sub[10] + 64'd1;   // waiting for what makes its data
        end
        // The memory port.
        if (`W.sel_mem_v)               w_port[0] <= w_port[0] + 64'd1;   // something for the port
        if (`W.sel_mem_v && !`W.m_turn) w_port[1] <= w_port[1] + 64'd1;   // ... and the head has the ports
        if (`W.sel_m2_v)                w_port[2] <= w_port[2] + 64'd1;   // a second load is ready
        if (`W.go_m2)                   w_port[3] <= w_port[3] + 64'd1;   // ... and is answered
        if (`W.sel_m2_v && !`W.go_m2) begin
            if (!`W.m2_easy)                         w_port[4] <= w_port[4] + 64'd1;  // two words, other page, not plain memory
            else if (`W.o2_unknown)                  w_port[5] <= w_port[5] + 64'd1;  // behind a store it must wait for
            else if (`W.o2_hit)                      w_port[6] <= w_port[6] + 64'd1;  // an older store has part of it
            else                                     w_port[7] <= w_port[7] + 64'd1;  // not in the cache: the bus
        end
        if (wq_ld >= 5'd3)                    w_port[8]  <= w_port[8]  + 64'd1;       // three loads ready
        if (wq_sa >= 5'd1)                    w_port[9]  <= w_port[9]  + 64'd1;       // a store's address ready
        if (wq_sa >= 5'd2)                    w_port[10] <= w_port[10] + 64'd1;       // two stores' addresses ready
        if (wq_sa >= 5'd1 && wq_ld >= 5'd1)   w_port[11] <= w_port[11] + 64'd1;       // a store's address and a load
        if (wq_sa + wq_ld >= 5'd2 && !(wq_sa == 5'd0 && wq_ld == 5'd2 && `W.go_m2))
                                              w_port[12] <= w_port[12] + 64'd1;       // one of them is left waiting
        if (`W.sel_sd_v)                      w_port[13] <= w_port[13] + 64'd1;       // a store's data is taken
    end

    // Printed each time a read of mcycle retires (the benchmarks read it
    // at both ends of what they time: scripts/ooo_where.py takes the two
    // readings furthest apart) and when the simulation ends.
    task w_dump;
        begin
        $display("\nWHERE cycles %0d flush %0d rob_sum %0d iq_sum %0d", w_cyc, w_flush, w_occ, w_iqocc);
        $display("WHERE renamed %0d %0d %0d %0d %0d", w_nd[0], w_nd[1], w_nd[2], w_nd[3], w_nd[4]);
        $display("WHERE offered %0d %0d %0d %0d %0d", w_fv[0], w_fv[1], w_fv[2], w_fv[3], w_fv[4]);
        $display("WHERE short flush %0d athead %0d taken %0d nofetch %0d trap %0d ctl2 %0d rob %0d freelist %0d iq %0d other %0d",
                 w_why[0], w_why[1], w_why[2], w_why[3], w_why[4], w_why[5], w_why[6], w_why[7], w_why[8], w_why[9]);
        $display("WHERE retired %0d %0d %0d %0d %0d", w_ret[0], w_ret[1], w_ret[2], w_ret[3], w_ret[4]);
        $display("WHERE stuck empty %0d trap %0d load_wait %0d load_head %0d store_noaddr %0d store_nodata %0d store_behind %0d store_head %0d notdone %0d other %0d",
                 w_stuck[0], w_stuck[1], w_stuck[2], w_stuck[3], w_stuck[4], w_stuck[5], w_stuck[6], w_stuck[7], w_stuck[8], w_stuck[9]);
        $display("WHERE sub load_operand %0d load_ready %0d load_aside %0d load_underway %0d sa_operand %0d sa_ready %0d",
                 w_sub[0], w_sub[1], w_sub[2], w_sub[3], w_sub[4], w_sub[5]);
        $display("WHERE sub sd_gone %0d sd_ready %0d sd_operand %0d", w_sub[6], w_sub[7], w_sub[10]);
        $display("WHERE sub alu_operand %0d alu_ready %0d underway %0d md_operand %0d md_ready %0d",
                 w_sub[8], w_sub[9], w_sub[11] + w_sub[15], w_sub[12], w_sub[13]);
        $display("WHERE left load %0d store_addr %0d store_data %0d alu %0d md %0d",
                 w_left[0], w_left[1], w_left[2], w_left[3], w_left[4]);
        $display("WHERE port any %0d head_has %0d ld2_ready %0d ld2_done %0d ld2_hard %0d ld2_store_wait %0d ld2_store_part %0d ld2_miss %0d",
                 w_port[0], w_port[1], w_port[2], w_port[3], w_port[4], w_port[5], w_port[6], w_port[7]);
        $display("WHERE port ld3 %0d sa %0d sa2 %0d sa_and_ld %0d left_waiting %0d sdata %0d",
                 w_port[8], w_port[9], w_port[10], w_port[11], w_port[12], w_port[13]);
        end
    endtask
    always @(posedge clk)
        if (!rst && `W.commit && `W.r_csr[`W.head] && `W.r_insn[`W.head][6:0] == 7'h73 &&
            `W.r_insn[`W.head][31:20] == 12'hB00) w_dump;
    final w_dump;
`undef W
