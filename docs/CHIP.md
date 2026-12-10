# The chip (roadmap X3): how far it has got

X3 asks for the pipeline SoC taken through an open-source ASIC flow to a
layout on an open process, with a report of area, cells, clock frequency
and violations. **It is not done.** The synthesis half is: the SoC is
synthesized to the standard cells of an open process, the netlist runs the
board's bootloader test, and its timing is estimated. The layout half
(floorplan, placement, clock tree, routing, design-rule checks) needs
OpenROAD, which could not be run on the cloud machines (PROGRESS.md,
Blocked). Nothing here has been or is to be manufactured.

## What `make chip` does

    make chip         # about 2 minutes; fetches the PDK the first time (150 MB)

1. `scripts/chip_pdk.py` fetches the GF180MCU process design kit
   (open_pdks 1.0.471, variant `gf180mcuC`, the 5 V standard cells
   `gf180mcu_fd_sc_mcu7t5v0`) from the litex-hub channel on
   conda.anaconda.org at a fixed version, checks its SHA-256, and keeps the
   Liberty files of three corners, the cells' Verilog models and the LEF
   abstracts. Nothing in the kit is executed.
2. yosys (the same 0.71 as the FPGA flow) synthesizes
   [`asic/chip_top.v`](../asic/chip_top.v) with
   [`asic/synth.ys`](../asic/synth.ys): generic synthesis, flip-flops
   mapped to the library's, then ABC ([`asic/abc.script`](../asic/abc.script))
   maps the logic, buffers nets with a large fan-out and sizes gates for a
   target delay of 20 ns, at the typical corner.
3. `scripts/chip_cells.py` writes Verilog models of the cells the netlist
   uses from the Liberty file's `function` and `ff` descriptions, and proves
   each equal to the PDK's own model under Icarus Verilog (every input
   combination of each combinational cell; 400 random clocked steps of each
   flip-flop). The PDK's models are built from user-defined primitives,
   which Verilator does not simulate, and Icarus is too slow for the test
   that follows.
4. The netlist goes where `tb/tb_board.v` expects the board's fallback
   without block RAM (`tb/chip_shim.v`), and `scripts/run_board.py --sim
   gate --fallback chip` runs two tests on it, each through the bootloader
   in the netlist's ROM at the UART's real bit rate: `--test quick` sends
   `sw/tiny`, which prints and sets the LEDs (327,270 clock cycles); `--test
   load --prog chipcheck` sends [`sw/chipcheck`](../sw/chipcheck/chipcheck.S),
   476 bytes that fill the chip's RAM with a buffer of 32: 48 rounds of a
   signature through every kind of RV32IMAC instruction (compressed ones
   among them), shifts by varying amounts, every branch, loads of every
   width at every byte offset (misaligned ones too), a CSR, and in every
   fourth round an `ecall` and a load from nowhere, whose trap handler adds
   `mcause`, `mepc` and `mtval` to the signature (1,357,212 clock cycles).
   Its printout and LEDs must equal the reference model's
   (`scripts/chip_expected.py` checks the stored ones against the model
   every time); the RTL of the same SoC gives the same.
5. `scripts/chip_sta.py` estimates the timing at the typical, slow and fast
   corners, and `scripts/chip_report.py` writes `build/chip/report.txt`.

## What the chip is

The SoC of the board's fallback without block RAM (`tn9k_lut` in
`fpga/tangnano9k/tn9k_fallbacks.v`), with the same parameters: the pipeline
core (RV32IMAC, machine mode, no PMP, iterative multiplier, branch
prediction), **512 bytes of RAM and the bootloader's ROM, both built from
flip-flops and logic**, the UART, timer and GPIO. Nothing in `rtl/` or
`soc/` is changed; `asic/chip_top.v` only replaces the board's top level,
because a chip's flip-flops have no initial values: its reset button (or a
power-on reset on the board) must be held low after power-up.

Why so little memory: the open GF180 kit has SRAM macros
(`gf180mcu_fd_ip_sram`), but placing macros is OpenROAD's work, and a
memory built from flip-flops costs about 160 um² per bit (the RAM alone is
4,096 of the chip's 6,508 flip-flops). With macros, the 32 KiB of the board
design would be the first change.

## Figures (from `make chip`, `build/chip/report.txt`)

| | |
|---|---|
| Process, cells | GF180MCU (gf180mcuC), `gf180mcu_fd_sc_mcu7t5v0`, 5 V |
| Cells | 39,644, of which 6,508 flip-flops |
| Cell area | 1.040 mm² (40% flip-flops). Not the die: a layout adds rows not fully used (typically 50 to 70% density), power rings and the pads |
| Worst path, typical (25 °C, 5.0 V) | 29.3 ns: at most **34.1 MHz** |
| Worst path, slow (125 °C, 4.5 V) | 50.9 ns: at most 19.7 MHz |
| Worst path, fast (−40 °C, 5.5 V) | 19.5 ns: at most 51.4 MHz |
| Violations | not known: there is no layout to check |

**How far to trust the timing.** `scripts/chip_sta.py` is this project's
own small static timing analysis over the Liberty tables (NLDM delay and
transition tables, each net's load the sum of the input capacitances it
drives, the capturing flip-flop's setup time). It leaves out wires, which
on a placed design add a good part of the delay, so its figures are
optimistic; it takes the worse of the rising and falling edge at every
arc, which is pessimistic; the clock is ideal (no skew, no tree). And ABC
does not buffer the outputs of flip-flops: the worst path above starts at a
flip-flop with a clock-to-output delay of 17.4 ns because it drives a large
load directly; a placement tool's repair of such nets would remove most of
that. So the figures say the logic is in the range of 20 to 50 MHz on this
process, not what a layout would achieve. It has not been compared with
OpenSTA.

## What is checked, and that the checks can fail

- The cell models equal the PDK's: three faults put into the generated
  models (an `and2` made an `or2`, a flip-flop storing the inverse, an
  `oai21` made an `and`) were each caught by `chip_cells.py --check`.
- The netlist test: `scripts/chip_faults.py` (not in the gate, about three
  minutes a fault) replaces one gate of the netlist by a gate of another
  function with the same pins, chosen with a fixed seed, and runs both
  tests. With `--count 10`: **5 of 10 caught.** The five survivors each
  feed one or a few flip-flops whose value matters only for some data:
  one bit of the load result (`mem_result[25]`), one of an operand
  register (`ex_rs1v[14]`), one of the RAM's instruction read port, bit 9
  of the fetch buffer's last two entries, and a decode of the fetched word.
  The first version of `sw/chipcheck` (without `mtval`, the access fault and
  the loads at every offset) had let the first three of these through, one
  of which fed only `mtval` and is caught now; the bootloader test alone
  caught 1 of 6 tried by hand. So the netlist test shows
  that synthesis kept the design working, not that every gate is right: a
  program that fits in 512 bytes and runs for a million cycles reaches
  only part of the logic. The design itself is tested far more widely as
  RTL; what would close the gap for the netlist is a formal equivalence
  check between it and the RTL, which nothing here does yet.

## What a fabrication submission would still need

1. **A layout**: floorplan with a die size, I/O placement, power grid,
   placement, clock-tree synthesis, resizing and buffering on the placed
   design, routing, and filler and tap cells: OpenROAD (as in OpenLane 2 or
   the OpenROAD flow scripts). Then parasitic extraction and sign-off timing
   with OpenSTA at all corners, including hold times, which nothing here
   checks.
2. **Physical verification**: design-rule checks (Magic and KLayout decks
   are in the kit, `libs.tech`), layout-versus-schematic (Netgen), antenna
   checks.
3. **Memories**: SRAM macros for the RAM instead of flip-flops, with the
   SoC's RAM module replaced by a wrapper around them (and a model of that
   wrapper in the tests).
4. **Pads and a frame**: I/O cells (`gf180mcu_fd_io`), a pad ring, or the
   harness of a shuttle programme (for GF180, the shuttles that used
   Caravel), with its own rules for size, pins and power.
5. **Test**: a reset that does not depend on a button (power-on reset), and
   some way to test a die: scan chains (the library has scan flip-flops,
   which this flow keeps out) or at least a test mode.
6. **Gate-level simulation with timing** (SDF from the layout) of at least
   the bootloader test, and the checks of `make check` that make sense on a
   netlist.

## What was tried for the layout

See PROGRESS.md, Blocked: OpenROAD 2.0 (a litex-hub build of February 2024)
was installed from conda into a scratch directory, but running it was
refused by the session's permission system, as running the solvers for
the formal checks was before; it was removed again. The kit itself (a data
package) is what `make chip` uses. What the owner could do: install
OpenROAD (and, for the checks, Magic, KLayout and Netgen) in the
environment's setup script, or allow it to be run; then the steps above
can be scripted on the netlist `make chip` writes.
