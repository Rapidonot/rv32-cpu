// rvfi_wrapper for YosysHQ riscv-formal: the core, its two buses driven by
// the solver, and the core's retire port translated to RVFI.
//
// The buses follow docs/ARCHITECTURE.md, "Bus protocol": the solver decides
// in every cycle whether a request is accepted, when the response to an
// accepted request comes (at least one cycle later), and what it carries.
// So every interleaving of wait states is covered, and every instruction
// stream and every sequence of load data. Bus errors are not modelled
// (rsp_err = 0): riscv-formal's instruction models know nothing of access
// faults; those are tested in simulation (tests/directed/buserr_*.S).
// The three interrupt inputs are free as well.
//
// With RISCV_FORMAL_FAIRNESS (the liveness check) no request waits more
// than two cycles to be accepted or answered: without a bound the solver
// would simply never answer.
//
// Translation of the retire port (docs/ARCHITECTURE.md, "Retire port"):
//   * An interrupted instruction appears on the core's port as a trap with
//     bit 31 of the cause set; it has not executed and will be executed
//     after the handler. In RVFI terms it was not retired: no rvfi_valid.
//   * rvfi_intr marks the first instruction of a handler: the one retired
//     after any trap, exception or interrupt.
//   * rvfi_order counts the instructions that are reported.
//   * Machine mode only: rvfi_mode = 3, rvfi_ixl = 1 (32 bits).
// Everything else is the core's own signal, unchanged.
module rvfi_wrapper (
	input clock,
	input reset,
	`RVFI_OUTPUTS
);
	(* keep *) `rvformal_rand_reg        i_ready;
	(* keep *) `rvformal_rand_reg        i_answer;
	(* keep *) `rvformal_rand_reg [31:0] i_rdata;
	(* keep *) `rvformal_rand_reg        d_ready;
	(* keep *) `rvformal_rand_reg        d_answer;
	(* keep *) `rvformal_rand_reg [31:0] d_rdata;
	(* keep *) `rvformal_rand_reg [2:0]  irq;

	(* keep *) wire        i_req_valid, d_req_valid;
	(* keep *) wire [31:0] i_req_addr, d_req_addr, d_req_wdata;
	(* keep *) wire [3:0]  d_req_wstrb;

	// One request outstanding per bus; its response when the solver says so.
	reg i_pending = 0, d_pending = 0;
	wire i_rsp_valid = i_pending && i_answer;
	wire d_rsp_valid = d_pending && d_answer;
	always @(posedge clock) begin
		if (reset) begin
			i_pending <= 0;
			d_pending <= 0;
		end else begin
			if (i_rsp_valid) i_pending <= 0;
			if (d_rsp_valid) d_pending <= 0;
			if (i_req_valid && i_ready) i_pending <= 1;
			if (d_req_valid && d_ready) d_pending <= 1;
		end
	end

`ifdef RISCV_FORMAL_FAIRNESS
	reg [1:0] i_req_age = 0, i_rsp_age = 0, d_req_age = 0, d_rsp_age = 0;
	always @(posedge clock) begin
		i_req_age <= (i_req_valid && !i_ready) ? i_req_age + 1 : 0;
		d_req_age <= (d_req_valid && !d_ready) ? d_req_age + 1 : 0;
		i_rsp_age <= (i_pending && !i_rsp_valid) ? i_rsp_age + 1 : 0;
		d_rsp_age <= (d_pending && !d_rsp_valid) ? d_rsp_age + 1 : 0;
	end
	always @* begin
		assume (i_req_age < 2);
		assume (d_req_age < 2);
		assume (i_rsp_age < 2);
		assume (d_rsp_age < 2);
	end
`endif

	(* keep *) wire        c_valid, c_trap;
	(* keep *) wire [31:0] c_cause;

	rv32_core #(
		.RESET_PC    (32'h8000_0000),
		.PMP_ENTRIES (`RV32_FORMAL_PMP),
		.MUL_FAST    (0),
		.MUL_BITS    (4),
		.RVC         (1),
		.BPRED       (1)
	) uut (
		.clk            (clock),
		.rst            (reset),
		.ibus_req_valid (i_req_valid),
		.ibus_req_ready (i_ready),
		.ibus_req_addr  (i_req_addr),
		.ibus_rsp_valid (i_rsp_valid),
		.ibus_rsp_err   (1'b0),
		.ibus_rsp_rdata (i_rdata),
		.dbus_req_valid (d_req_valid),
		.dbus_req_ready (d_ready),
		.dbus_req_addr  (d_req_addr),
		.dbus_req_wdata (d_req_wdata),
		.dbus_req_wstrb (d_req_wstrb),
		.dbus_rsp_valid (d_rsp_valid),
		.dbus_rsp_err   (1'b0),
		.dbus_rsp_rdata (d_rdata),
		.mp_lock_req    (),
		.mp_lock_grant  (1'b1),
		.mp_snoop_valid (1'b0),
		.mp_snoop_word  (30'd0),
		.irq_software   (irq[0]),
		.irq_timer      (irq[1]),
		.irq_external   (irq[2]),
		.rvfi_valid     (c_valid),
		.rvfi_trap      (c_trap),
		.rvfi_cause     (c_cause),
		.rvfi_tval      (),
		.rvfi_csr_wen   (),
		.rvfi_csr_addr  (),
		.rvfi_csr_wdata (),
		.rvfi_insn      (rvfi_insn),
		.rvfi_pc_rdata  (rvfi_pc_rdata),
		.rvfi_pc_wdata  (rvfi_pc_wdata),
		.rvfi_rs1_addr  (rvfi_rs1_addr),
		.rvfi_rs2_addr  (rvfi_rs2_addr),
		.rvfi_rs1_rdata (rvfi_rs1_rdata),
		.rvfi_rs2_rdata (rvfi_rs2_rdata),
		.rvfi_rd_addr   (rvfi_rd_addr),
		.rvfi_rd_wdata  (rvfi_rd_wdata),
		.rvfi_mem_addr  (rvfi_mem_addr),
		.rvfi_mem_rmask (rvfi_mem_rmask),
		.rvfi_mem_wmask (rvfi_mem_wmask),
		.rvfi_mem_rdata (rvfi_mem_rdata),
		.rvfi_mem_wdata (rvfi_mem_wdata),
		.dbus_req_ptw   (),
		.rvfi_mem_pword1 (),
		.rvfi_mem_pword2 ()
	);

	wire interrupted = c_trap && c_cause[31];
	reg        after_trap = 0;
	reg [63:0] order = 0;
	always @(posedge clock) begin
		if (reset) begin
			after_trap <= 0;
			order      <= 0;
		end else if (c_valid) begin
			after_trap <= c_trap;
			if (!interrupted)
				order <= order + 1;
		end
	end

	assign rvfi_valid = c_valid && !interrupted;
	assign rvfi_order = order;
	assign rvfi_trap  = c_trap;
	assign rvfi_halt  = 1'b0;
	assign rvfi_intr  = after_trap;
	assign rvfi_mode  = 2'd3;
	assign rvfi_ixl   = 2'd1;
endmodule
