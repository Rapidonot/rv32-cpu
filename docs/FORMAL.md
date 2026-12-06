# Formal verification

`make formal` (part of `make check`) runs [YosysHQ riscv-formal] on the core.
This page says what that proves, what it does not, and how the run is put
together, because it is not the usual SymbiYosys flow.

[YosysHQ riscv-formal]: https://github.com/YosysHQ/riscv-formal

## What is proved

For the core as the SoC builds it, except for the multiplier (`RVC = 1`,
`BPRED = 1`, `PMP_ENTRIES = 0`, `MUL_FAST = 0`, `MUL_BITS = 4`), with both
buses and the three interrupt inputs left entirely to the solver: every
instruction stream, every sequence of load data, every pattern of wait
states and every arrival of interrupts that fits in the number of cycles
given.

| Check | Cycles after reset | What it says |
|---|---|---|
| `insn_<name>`, 62 of them | 20 | If the instruction retired in cycle 20 is `<name>`, then its register result, next pc, memory address, masks and data, and which registers it read, are what riscv-formal's model of the ISA says, and it trapped exactly if the model says so. One check for each instruction of RV32I and each of RV32C. |
| `reach_<name>`, 62 | 20 | This project's addition (`formal/reach_check.sv`): the core *can* retire a `<name>` in cycle 20. Without this an instruction check could pass because the case never arises. The job asserts the opposite and must fail. It replaces riscv-formal's own `cover` job. |
| `reg` | 15 to 22 | A source-register value reported at retirement is the value last written to that register by an earlier retirement. This is the check of forwarding, the load-use stall and the register file. |
| `pc_fwd` | 10 to 14 | The pc of each retired instruction is the next-pc of the one before it, except for the first instruction of a trap handler. |
| `pc_bwd` | 10 to 22 | The same, looking backwards from the later instruction. |
| `unique` | 1, 10 to 22 | No instruction is retired twice (`rvfi_order` values are unique). |
| `causal` | 10 to 22 | An instruction that reads a register retires after the one that wrote it. |

"Cycles after reset" is the bound: the proof covers every run of that many
clock cycles from reset. The pipeline retires its first instruction in
cycle 6, so twenty cycles hold up to about fifteen instructions, with every
stage full and every forwarding path in use, but nothing that needs longer
to set up. In particular:

- **The bound is not a proof for all time.** There is no induction. A bug
  that needs more than twenty cycles to arrange (a counter that wraps, the
  divider's 33 steps followed by something) is outside it. The simulation
  tests are what covers long runs.
- **M and A are not in the instruction checks.** riscv-formal has models
  for multiply and divide, but comparing them with a real multiplier is
  beyond a SAT solver at this size, and its usual way round that
  (`RISCV_FORMAL_ALTOPS`: the core computes something simpler when built
  for the proof) would mean a core that behaves differently under test,
  which this project does not allow. It has no models for the A extension.
  Those instructions still take part in `reg`, `pc_*`, `unique` and
  `causal`. Their results are tested in simulation only (`rv32um`,
  `rv32ua`, the directed tests, the random programs).
- **No CSR checks and no check of what a trap does.** riscv-formal's
  instruction models cover the unprivileged instructions. That an illegal
  instruction traps to `mtvec` with the right `mcause` is tested in
  simulation.
- **Not the path between the data bus and the retire port.** The
  instruction checks compare a load's result with the read data *as the
  retire port reports it*, and a store with the write data reported
  there. That the port reports what was on the bus is not proved
  (riscv-formal has bus checks for that; they need the bus described to
  it, which is not set up). In simulation the testbench compares every
  retired access with the bus requests, and the reference model has its
  own memory. An injected bug of this kind (`split_load_high`) passes
  `insn_lw`.
- **No bus errors, no PMP.** The wrapper answers every request without
  error and the core is built with `PMP_ENTRIES = 0`: the models know
  nothing of access faults. Both are tested in simulation.
- **`pc_fwd` stops at 14 cycles.** At 14 it takes about 45 seconds, at 17
  more than four and a half minutes, and it did not finish at 22 in ten.
  14 still has the pipeline full.
- **No liveness check** (that the core always retires something
  eventually): the iterative divider needs more cycles than the bound.

## What it found

- The operands a *trapping* instruction reported were not always the
  register values: an instruction already known to trap in ID is not held
  back by the load-use stall, so what EX holds for it may be stale. It has
  no effect in the core (the instruction does nothing), but the retire port
  claimed a read that did not happen that way. `reg` failed in cycle 22.
  The port now reports no source registers for a trapped instruction.
- Nothing in the instructions themselves: all 62 passed at the first full
  run.

## How the run is put together

`scripts/formal.py`:

1. copies `formal/wrapper.sv`, `formal/checks.cfg` and `rtl/*.v` into
   `cores/rv32cpu/` of a riscv-formal checkout (`build/formal/riscv-formal`,
   which `scripts/setup.sh` fetches at the commit named in the script;
   nothing in it is modified) and runs riscv-formal's own
   `checks/genchecks.py` there. That writes one SymbiYosys job file per
   check, containing the list of sources, the defines and the depth;
2. for each job runs `yosys` with the job's own script followed by the
   commands SymbiYosys uses to prepare a design for its ABC engine, ending
   in `write_aiger`; then `yosys-abc` with `read_aiger; fold; strash;
   bmc3 -F <depth>`, the command of that engine;
3. reads ABC's verdict: "No output asserted in N frames" is a pass,
   "Output ... was asserted in frame N" a failure;
4. runs each instruction job a second time with `rv32_reach_check` in place
   of `rvfi_insn_check`, and requires that one to fail.

A stamp (`build/formal/passed.stamp`) records a hash of the RTL, `formal/`,
the script and the riscv-formal commit after a run in which everything
passed. With the same inputs the next `make formal` only says so; `make
formal` after `rm -rf build/formal/passed.stamp`, or `scripts/formal.py
--force`, runs everything again. A full run is 129 jobs and takes about
eight minutes on four cores, most of it in yosys.

### Why not SymbiYosys

The roadmap asked for yosys, SymbiYosys and a solver. On the machines the
scheduled runs use (2026-12-06):

| Tried | Result |
|---|---|
| oss-cad-suite release tarball | downloads from GitHub releases are refused (HTTP 403 from the proxy) |
| SymbiYosys and Yices 2 from source | cloning works, but building and installing them is not permitted in that environment |
| conda-forge | reachable, but has no Yices 2 or Boolector for linux-64 |
| `apt`: `boolector` | version 1.5 of 2012, too old for yosys-smtbmc |
| `pip install yowasp-yosys` (yosys 0.71 and sby as WebAssembly) with `apt install z3` | works; one instruction check (`insn_add`, 20 cycles) had not finished after ten minutes |
| the same sby with `abc bmc3` and Ubuntu's `yosys-abc` | sby rejects riscv-formal's `skip` option for that engine, and without it stops with `KeyError: 'asserts'` while reading ABC's output |
| ABC called directly on the model that sby had built | `insn_add` in under three seconds |

So the last row is what `scripts/formal.py` does, with the yosys that
Ubuntu packages (0.33, which has every command the recipe needs). If
SymbiYosys with Yices or Boolector is available (the owner's Mac with
oss-cad-suite, for instance), the standard flow works on the same files:

```
cp -r formal <riscv-formal>/cores/rv32cpu && cp -r rtl <riscv-formal>/cores/rv32cpu/
cd <riscv-formal>/cores/rv32cpu
sed -i 's/^solver bmc3/solver boolector/' checks.cfg
python3 ../../checks/genchecks.py && make -C checks -j8
```

That has not been run by this project; it is the documented riscv-formal
procedure applied to these files.

### The wrapper

`formal/wrapper.sv` is riscv-formal's `rvfi_wrapper`. It instantiates the
core, drives the two buses by the rules of `docs/ARCHITECTURE.md` ("Bus
protocol") with solver-chosen readiness, response times and data, and maps
the core's retire port to RVFI:

- an instruction that was interrupted (the core reports it as a trap with
  bit 31 of the cause set; it has not executed and will run after the
  handler) is not an RVFI retirement;
- `rvfi_intr` marks the first instruction retired after any trap;
- `rvfi_order` counts the retirements reported; `rvfi_mode` is 3,
  `rvfi_ixl` 1;
- memory accesses are reported as riscv-formal expects without
  `RISCV_FORMAL_ALIGNED_MEM`: the byte address, a mask of the bytes used
  counted from that address, and data aligned the same way. This core
  supports misaligned loads and stores, and the models then do not expect
  a trap.

## Can it fail?

`scripts/formal_mutants.py` (about five minutes, not in the gate) injects
bugs from `tests/mutants.txt` into a copy of the RTL and runs the checks
that ought to notice each. On 2026-12-06:

| Injected bug | Caught by |
|---|---|
| SUB computes ADD | `insn_sub`, `insn_c_sub` |
| arithmetic right shifts do not sign-extend | `insn_sra`, `insn_srai`, `insn_c_srai` |
| BLT compares unsigned | `insn_blt` |
| JALR does not clear bit 0 of the target | `insn_jalr` |
| LB zero-extends | `insn_lb` |
| branch offset bit 11 from the wrong place | `insn_beq`, `insn_bne` |
| x0 can be written | `insn_addi`, `reg` |
| no forwarding from WB | `reg` |
| WB preferred over MEM when both write the register | `reg` |
| no load-use stall | `reg` |
| a JALR does not wait for the load of its target register | `reg` |
| the instruction behind a taken branch is not discarded | `pc_fwd` |

And three that are expected to pass, each for a reason given under "What is
proved": ECALL and EBREAK reporting each other's cause (no CSR checks);
forward branches predicted taken (costs cycles, changes no result: the
cycle budgets of `make bench` catch it); a split load reading zeros from
its second word (the bus side of the retire port). The script fails if
any of the fifteen comes out the other way.
