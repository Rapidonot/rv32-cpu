// tb_gpu.v - testbench for the GPU alone (gpu/rtl/gpu.v).
//
// It is the GPU's surroundings: a memory with the command lists and
// textures, the framebuffer, and a processor that does nothing but start
// lists. After each list it writes the registers, the framebuffer and the
// depth buffer to a file in the format of the reference model's program
// (gpu/model/gpu_main.c), for scripts/gpu_test.py to compare.
//
//   +mem=<file>     the memory at 0x8000_0000 (and again at 0), hex words
//   +steps=<file>   one line a list: "<address in hex> <stop>". With a
//                   nonzero stop the GPU is stopped that many cycles after
//                   the start and only that is reported
//   +out=<file>     the report
//   +words=<file>   GPU v2 only (gpu/rtl/gpu2.v, compiled with GPU_V2
//                   defined): for every TRI_VERTS or TRI_PERSP of a list
//                   that is not stopped, the 26 words it was set up as
//                   (29 for TRI_PERSP, with q's plane; "T ...") or
//                   "E" for nothing to draw, as gpu/model/gpu_main.c writes
//   +pokes=<file>   words written into the memory between lists: a line
//                   "<step> <address in hex> <word in hex>" is written
//                   before the list of that step starts (lines in the
//                   order of their steps). For textures that change.
//   +stall=<n>      0: the memory answers in the cycle after a request;
//                   otherwise it waits a pseudo-random 0 to 3 cycles more,
//                   n being the seed
//
// Forty cycles after every start the testbench writes "start" again, with
// LIST pointing somewhere else, which a busy GPU has to ignore; and twenty
// cycles after it, "stop" into the three high bytes of CTRL, which is not a
// stop.
//
// Counted for each list and in all (GPU v2's texture cache is judged by
// them): texels, the textured pixels whose texel was got; texreq, the
// requests for a texel's word on the memory bus that were answered; and
// texwait, the cycles such a request waited for its answer.
`default_nettype none

module tb_gpu (
    input wire clk,
    input wire rst
);
    localparam MEM_WORDS = 65536;
    localparam FB_W = 160, FB_H = 120;
    localparam [31:0] TIMEOUT = 32'd40_000_000;

    reg         reg_sel;
    reg  [1:0]  reg_addr;
    reg         reg_we;
    reg         reg_high;           // a write of the three high bytes only
    reg  [31:0] reg_wdata;
    wire [31:0] reg_rdata;
    wire        m_valid;
    wire [31:0] m_addr;
    reg         m_ready, m_err;
    reg  [31:0] m_rdata;
    wire [14:0] fb_addr;
    wire        fb_we;
    wire [3:0]  fb_wdata;
    reg  [3:0]  fb_rdata;
    wire        busy;

    gpu dut (
        .clk(clk), .rst(rst),
        .reg_sel(reg_sel), .reg_addr(reg_addr), .reg_wstrb(reg_high ? 4'b1110 : {4{reg_we}}),
        .reg_wdata(reg_wdata), .reg_rdata(reg_rdata),
        .m_valid(m_valid), .m_addr(m_addr), .m_ready(m_ready), .m_err(m_err),
        .m_rdata(m_rdata),
        .fb_addr(fb_addr), .fb_we(fb_we), .fb_wdata(fb_wdata), .fb_rdata(fb_rdata),
        .busy(busy)
    );

    // ------------------------------------------------------------- memory
    // Like the SoC's RAM, it answers no sooner than the cycle after the
    // request; the address has to stay while the request does.
    reg [31:0] mem [0:MEM_WORDS-1];
    reg [31:0] lfsr;
    reg [1:0]  waits;
    integer    stall;
    // The same memory is also at address 0, so that addresses with small
    // numbers in both halves can be tried.
    wire       in_mem = m_addr[31:18] == 14'h2000 || m_addr[31:18] == 14'h0000;
    always @(posedge clk) begin
        m_ready <= 1'b0;
        if (rst) begin
            lfsr  <= stall[31:0] * 32'd2654435761 + 32'd1;
            waits <= 2'd0;
        end else if (m_valid && !m_ready) begin
            if (waits != 2'd0) begin
                waits <= waits - 2'd1;
            end else begin
                m_ready <= 1'b1;
                m_err   <= !in_mem;
                m_rdata <= in_mem ? mem[m_addr[17:2]] : 32'hdeadbeef;
                lfsr    <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
                waits   <= stall != 0 ? lfsr[5:4] & lfsr[9:8] : 2'd0;
            end
        end
    end

    // The bus' rule (gpu.v's header): a request is held, its address the
    // same, until it is answered. Only a stop may end one early. Nothing
    // else here would notice a request taken back: this memory answers it
    // all the same, into the air.
    reg        was_valid, was_ready;
    reg [31:0] was_addr;
    always @(posedge clk) begin
        was_valid <= !rst && m_valid;
        was_ready <= m_ready;
        was_addr  <= m_addr;
        if (!rst && was_valid && !was_ready && busy && (!m_valid || m_addr != was_addr)) begin
            $display("tb_gpu: a request on the memory bus (%08x) was taken back or moved before its answer", was_addr);
            $finish;
        end
        // And a GPU that says it is not busy asks for nothing: a request
        // left on the bus when a list has ended (in an error, say) would
        // be answered into the next list, or move when that list starts.
        if (!rst && !busy && m_valid) begin
            $display("tb_gpu: a request on the memory bus (%08x) with the GPU not busy", m_addr);
            $finish;
        end
    end

    // -------------------------------------------------------- framebuffer
    reg [3:0] fbm [0:FB_W*FB_H-1];
    always @(posedge clk) begin
        if (fb_we)
            fbm[fb_addr] <= fb_wdata;
        fb_rdata <= fbm[fb_addr];
    end

    // ------------------------------------------------------ the processor
    // 1024 characters each: with 128 the gate failed from a deep directory
    // (the thirty-first run), the names cut short and nothing saying so.
    reg [8191:0] mem_file, steps_file, out_file;
    integer steps_fd, out_fd, step, i, x, y, got;
    integer list_addr, stop_at;
    reg [31:0] cycles, total;
    reg [2:0]  phase;
    localparam [2:0] P_NEXT = 3'd0, P_LIST = 3'd1, P_START = 3'd2, P_RUN = 3'd3, P_PC = 3'd4,
                     P_COUNT = 3'd5;
    reg [31:0] r_ctrl, r_pc;

    reg [8191:0] pokes_file;
    integer      pokes_fd, poke_got, poke_step;
    reg [31:0]   poke_addr, poke_data;
    initial begin
        pokes_fd = 0;
        poke_got = 0;
        if ($value$plusargs("pokes=%s", pokes_file)) begin
            pokes_fd = $fopen(pokes_file, "r");
            if (pokes_fd != 0)
                poke_got = $fscanf(pokes_fd, "%d %h %h", poke_step, poke_addr, poke_data);
        end
    end

    // S_TRI_TEX is state 9 in gpu.v and in gpu2.v.
`ifdef GPU_MC
    wire in_tex = 1'b0;
`else
    wire in_tex = dut.state == 4'd9;
`endif
    reg [31:0] texels, texreq, texwait, all_texels, all_texreq, all_texwait;
    initial begin
        all_texels = 32'd0; all_texreq = 32'd0; all_texwait = 32'd0;
    end
    always @(posedge clk) begin
        if (phase == P_START) begin
            texels <= 32'd0; texreq <= 32'd0; texwait <= 32'd0;
        end else if (!rst && in_tex) begin
`ifndef GPU_MC
            if (dut.m_ok) begin
                texels <= texels + 32'd1;  all_texels <= all_texels + 32'd1;
            end
`endif
            if (m_valid && m_ready) begin
                texreq <= texreq + 32'd1;  all_texreq <= all_texreq + 32'd1;
            end
            if (m_valid && !m_ready) begin
                texwait <= texwait + 32'd1;  all_texwait <= all_texwait + 32'd1;
            end
        end
    end

`ifdef GPU_MC
    // Several cores (gpu/rtl/gpu_mc.v, compiled with GPU_MC and GPU_CORES;
    // GPU_C2 with two cores or four, GPU_C4 with four): the depth buffer is
    // in the cores' banks, and the pixel's depth is asked of the bank that
    // has it. The set-up's words and the counts of texels are not looked
    // at here: they are the one core's business (the same file).
    function [15:0] zword;
        input integer zx, zy;
        reg [1:0]  o;
        reg [15:0] a;
        begin
            o = dut.owner(zx[15:0], zy[15:0]);
            a = dut.bank_addr(zx[15:0], zy[15:0]);
            case (o)
                2'd0:    zword = dut.core[0].zmem[a];
`ifdef GPU_C2
                2'd1:    zword = dut.core[1].zmem[a];
`endif
`ifdef GPU_C4
                2'd2:    zword = dut.core[2].zmem[a];
                2'd3:    zword = dut.core[3].zmem[a];
`endif
                default: zword = 16'hxxxx;
            endcase
        end
    endfunction
    integer words_fd, zc;
    initial begin
        words_fd = 0;
        for (zc = 0; zc < dut.BANK_N; zc = zc + 1) begin
            dut.core[0].zmem[zc] = 16'd0;
`ifdef GPU_C2
            dut.core[1].zmem[zc] = 16'd0;
`endif
`ifdef GPU_C4
            dut.core[2].zmem[zc] = 16'd0;
            dut.core[3].zmem[zc] = 16'd0;
`endif
        end
    end
`elsif GPU_V2
    // The set-up's words, the cycle after gpu_setup says it has finished.
    reg [8191:0] words_file;
    integer      words_fd, wi;
    reg          setup_made;
    initial begin
        words_fd = 0;
        setup_made = 1'b0;
        if ($value$plusargs("words=%s", words_file))
            words_fd = $fopen(words_file, "w");
    end
    always @(posedge clk) begin
        if (!rst && words_fd != 0) begin
            setup_made <= dut.v_setup && dut.su_done && !dut.su_empty && stop_at == 0;
            if (dut.v_setup && dut.su_done && dut.su_empty && stop_at == 0)
                $fdisplay(words_fd, "E");
            if (setup_made) begin
                $fwrite(words_fd, "T");
                for (wi = 0; wi < 26; wi = wi + 1)
                    $fwrite(words_fd, " %08x", dut.cw[wi]);
                // TRI_PERSP: and the three of q's plane.
                if (dut.persp)
                    for (wi = 0; wi < 3; wi = wi + 1)
                        $fwrite(words_fd, " %08x", dut.cq[wi]);
                $fwrite(words_fd, "\n");
            end
        end
    end
`else
    integer words_fd;
    initial words_fd = 0;
`endif

    initial begin
        if (!$value$plusargs("mem=%s", mem_file) || !$value$plusargs("steps=%s", steps_file) ||
            !$value$plusargs("out=%s", out_file)) begin
            $display("tb_gpu: +mem, +steps and +out are needed");
            $finish;
        end
        if (!$value$plusargs("stall=%d", stall))
            stall = 0;
        for (i = 0; i < MEM_WORDS; i = i + 1)
            mem[i] = 32'd0;
        $readmemh(mem_file, mem);
        // A real depth buffer and framebuffer hold anything at power-on;
        // here both start as the model's do.
        for (i = 0; i < FB_W * FB_H; i = i + 1) begin
            fbm[i] = 4'd0;
`ifndef GPU_MC
            dut.zmem[i] = 16'd0;
`endif
        end
        steps_fd = $fopen(steps_file, "r");
        out_fd   = $fopen(out_file, "w");
        if (steps_fd == 0 || out_fd == 0) begin
            $display("tb_gpu: cannot open the steps or the output file");
            $display("  steps: %0s", steps_file);
            $display("  out:   %0s", out_file);
            $finish;
        end
        step  = 0;
        phase = P_NEXT;
        total = 32'd0;
        reg_sel = 1'b0; reg_we = 1'b0; reg_high = 1'b0; reg_addr = 2'd0; reg_wdata = 32'd0;
    end

    always @(posedge clk) begin
        if (!rst) begin
            reg_sel  <= 1'b0;
            reg_we   <= 1'b0;
            reg_high <= 1'b0;
            total    <= total + 32'd1;
            case (phase)
                P_NEXT: begin
                    while (poke_got == 3 && poke_step == step) begin
                        mem[poke_addr[17:2]] = poke_data;
                        poke_got = $fscanf(pokes_fd, "%d %h %h", poke_step, poke_addr, poke_data);
                    end
                    got = $fscanf(steps_fd, "%h %d", list_addr, stop_at);
                    if (got != 2) begin
                        $fclose(out_fd);
                        if (words_fd != 0)
                            $fclose(words_fd);
                        $display("RESULT gpu steps=%0d cycles=%0d texels=%0d texreq=%0d texwait=%0d", step, total,
                                 all_texels, all_texreq, all_texwait);
                        $finish;
                    end else begin
                        reg_sel <= 1'b1; reg_we <= 1'b1; reg_addr <= 2'd1; reg_wdata <= list_addr;
                        phase <= P_LIST;
                    end
                end
                P_LIST: begin
                    reg_sel <= 1'b1; reg_we <= 1'b1; reg_addr <= 2'd0; reg_wdata <= 32'd1;
                    phase <= P_START;
                end
                P_START: begin
                    reg_addr <= 2'd0;
                    cycles   <= 32'd0;
                    phase    <= P_RUN;
                end
                P_RUN: begin
                    cycles <= cycles + 32'd1;
                    if (cycles == 32'd20) begin
                        // "Stop", but not in CTRL's low byte: nothing.
                        reg_sel <= 1'b1; reg_high <= 1'b1; reg_addr <= 2'd0; reg_wdata <= 32'd2;
                    end
                    if (cycles == 32'd38) begin
                        // LIST moves; a busy GPU must not follow it.
                        reg_sel <= 1'b1; reg_we <= 1'b1; reg_addr <= 2'd1; reg_wdata <= 32'h8000_0000;
                    end
                    if (cycles == 32'd39) begin
                        reg_sel <= 1'b1; reg_we <= 1'b1; reg_addr <= 2'd0; reg_wdata <= 32'd1;
                    end
                    if (stop_at != 0 && cycles == stop_at) begin
                        reg_sel <= 1'b1; reg_we <= 1'b1; reg_addr <= 2'd0; reg_wdata <= 32'd2;
                    end
                    if (cycles > TIMEOUT) begin
                        $display("tb_gpu: step %0d does not end", step);
                        $fclose(out_fd);
                        $finish;
                    end
                    // reg_addr is 0 here unless a write is on its way.
                    if (!busy && !reg_sel && cycles > 32'd1 && cycles != 32'd20 &&
                        cycles != 32'd38 && cycles != 32'd39 && !(stop_at != 0 && cycles == stop_at)) begin
                        r_ctrl   <= reg_rdata;
                        reg_addr <= 2'd2;
                        phase    <= P_PC;
                    end
                end
                P_PC: begin
                    r_pc     <= reg_rdata;
                    reg_addr <= 2'd3;
                    phase    <= P_COUNT;
                end
                P_COUNT: begin
                    if (stop_at != 0) begin
                        if (r_ctrl != 32'd4)
                            $fdisplay(out_fd, "S %0d not stopped: ctrl=%0x", step, r_ctrl);
                        else
                            $fdisplay(out_fd, "S %0d stopped", step);
                    end else begin
                        $fdisplay(out_fd, "S %0d ctrl=%0x pc=%08x count=%0d", step, r_ctrl, r_pc, reg_rdata);
                        for (y = 0; y < FB_H; y = y + 1) begin
                            for (x = 0; x < FB_W; x = x + 1)
                                $fwrite(out_fd, "%x", fbm[y * FB_W + x]);
                            $fwrite(out_fd, "\n");
                        end
                        for (y = 0; y < FB_H; y = y + 1) begin
                            for (x = 0; x < FB_W; x = x + 1)
`ifdef GPU_MC
                                $fwrite(out_fd, "%04x", zword(x, y));
`else
                                $fwrite(out_fd, "%04x", dut.zmem[y * FB_W + x]);
`endif
                            $fwrite(out_fd, "\n");
                        end
                    end
                    $display("STEP %0d cycles=%0d count=%0d texels=%0d texreq=%0d texwait=%0d", step, cycles, reg_rdata,
                             texels, texreq, texwait);
                    step     = step + 1;
                    reg_addr <= 2'd0;
                    phase    <= P_NEXT;
                end
                default: phase <= P_NEXT;
            endcase
        end
    end
endmodule
