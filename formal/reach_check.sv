// Not part of riscv-formal: this project's check that an instruction check
// is not empty.
//
// riscv-formal's instruction check for X says: IF the instruction retired in
// the check cycle is an X, THEN its effects are those of the ISA. If the core
// could never retire an X in that cycle (too few cycles since reset, or a
// decoder that rejects X), the check would pass without having looked at
// anything. So for every X this module is put in the checker's place with
// the same model, the same wrapper and the same check cycle, and asserts the
// opposite: "no X retires without a trap in the check cycle". That assertion
// must FAIL; the counterexample the solver finds is a run of the core that
// does retire an X there. scripts/formal.py requires the failure.
module rv32_reach_check (
	input clock, reset, check,
	`RVFI_INPUTS
);
	wire spec_valid, spec_trap;
	wire [4:0]  spec_rs1_addr, spec_rs2_addr, spec_rd_addr;
	wire [31:0] spec_rd_wdata, spec_pc_wdata, spec_mem_addr, spec_mem_wdata;
	wire [3:0]  spec_mem_rmask, spec_mem_wmask;

	`RISCV_FORMAL_INSN_MODEL insn_spec (
		.rvfi_valid     (!reset && rvfi_valid[0]),
		.rvfi_insn      (rvfi_insn[31:0]),
		.rvfi_pc_rdata  (rvfi_pc_rdata[31:0]),
		.rvfi_rs1_rdata (rvfi_rs1_rdata[31:0]),
		.rvfi_rs2_rdata (rvfi_rs2_rdata[31:0]),
		.rvfi_mem_rdata (rvfi_mem_rdata[31:0]),
		.spec_valid     (spec_valid),
		.spec_trap      (spec_trap),
		.spec_rs1_addr  (spec_rs1_addr),
		.spec_rs2_addr  (spec_rs2_addr),
		.spec_rd_addr   (spec_rd_addr),
		.spec_rd_wdata  (spec_rd_wdata),
		.spec_pc_wdata  (spec_pc_wdata),
		.spec_mem_addr  (spec_mem_addr),
		.spec_mem_rmask (spec_mem_rmask),
		.spec_mem_wmask (spec_mem_wmask),
		.spec_mem_wdata (spec_mem_wdata)
	);

	always @* begin
		if (!reset && check)
			assert (!(spec_valid && !spec_trap && !rvfi_trap[0]));
	end
endmodule
