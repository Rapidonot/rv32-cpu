# The chip (roadmap X3, and X6: the CPU with the GPU): how far it has got

X3 asks for the pipeline SoC taken through an open-source ASIC flow to a
layout on an open process, with a report of area, cells, clock frequency
and violations. `make chip` synthesizes the SoC to the standard cells of
GF180MCU and tests the netlist (below); **`make chip-layout` takes that
netlist to a routed layout** with OpenROAD and checks it with KLayout
("The layout", "Layout figures"). Nothing here has been or is to be
manufactured; the last section says what a submission would still need.
The second chip, with the GPU (X6, `make chip2`), has a section of its own:
"The second chip (X6)".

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
(`gf180mcu_fd_ip_sram`), but placing macros is a step this flow does not
take yet, and a
memory built from flip-flops costs about 160 um² per bit (the RAM alone is
4,096 of the chip's 6,508 flip-flops). With macros, the 32 KiB of the board
design would be the first change.

## Figures (from `make chip`, `build/chip/report.txt`)

| | |
|---|---|
| Process, cells | GF180MCU (gf180mcuC), `gf180mcu_fd_sc_mcu7t5v0`, 5 V |
| Cells | 40,139, of which 6,508 flip-flops (39,644 until 2026-12-14, when the pipeline got its ports for several cores, tied off here; the layout of 2026-12-10 was of the 39,644, the one of 2026-12-17 is of the 40,139) |
| Cell area | 1.048 mm² (1.040 before) (40% flip-flops). Not the die: a layout adds rows not fully used (typically 50 to 70% density), power rings and the pads |
| Worst path estimated before layout, typical (25 °C, 5.0 V) | 29.3 ns: at most **34.1 MHz** |
| Estimated, slow (125 °C, 4.5 V) | 50.9 ns: at most 19.7 MHz |
| Estimated, fast (−40 °C, 5.5 V) | 19.5 ns: at most 51.4 MHz |
| Violations | see "Layout figures" below |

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
process, not what a layout would achieve. What the layout achieves, timed
by OpenSTA inside OpenROAD on the extracted wires, is in "Layout figures".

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

## The layout: `make chip-layout`

    make chip-layout           # the chip: see "Layout figures" for how long it takes
    make chip-layout-selftest  # the flow on a small block, with faults (in make check, ~2 min)

Approved by the owner on 2026-12-10. The tools: OpenROAD 2.0 from conda
into `build/eda` (`scripts/chip_tools.py`, every package and its SHA-256 at
the end of this file), KLayout 0.28.16 from apt (`scripts/setup.sh`).
Magic 8.3.105 and Netgen 1.5.133 from apt were tried: that Magic cannot read
this PDK's technology file (errors in its `extract` section), so the
design-rule check and LVS use the PDK's KLayout decks instead.

What `scripts/chip_layout.py run` does, on the netlist of `make chip`
(everything in `build/chip_layout`):

1. **OpenROAD** ([`asic/layout.tcl`](../asic/layout.tcl)), with the
   settings of the PDK's own OpenLane configuration for these cells:
   a square floorplan at 30% utilisation (placement aiming at 32% density), rows of the 7-track site, well
   taps every 20 um and end caps; the pins on the edges; a power grid
   (Metal1 rails, Metal4 and Metal5 straps, a ring, whose top straps are
   the VDD and VSS pins); global placement, repair of slews, capacitances
   and fan-out, detailed placement; the clock tree (`clkbuf_16` at the
   root), then repair of setup and hold; global routing (Metal2 to Metal5,
   with 70% of Metal2's tracks and 80% of the others' offered to it),
   antenna diodes; detailed routing (at most 30 passes); filler and
   decoupling cells; extraction of the wires' resistance and capacitance
   (OpenRCX, the PDK's rules); timing after routing at three corners.
   The clock is 40 ns (25 MHz).
2. **KLayout** ([`asic/def2gds.py`](../asic/def2gds.py)): the GDS, with each
   cell's layout from the PDK in place of its abstract; pictures (see
   "Pictures of the layout").
3. **Design rules** (`scripts/chip_drc.py`): the PDK's KLayout deck, all its
   rule tables but antenna and density (as the PDK's own driver for
   gf180mcuC, variant C: 5 metal layers), on the chip without the deck's
   connectivity rules (`--no-connectivity`, as the driver's
   `--no_connectivity`), which did not finish in reasonable time on it;
   the self-test runs them on its small block. Antenna rules are OpenROAD's
   (`check_antennas`); density needs metal fill, which is not added.
4. **LVS** (`scripts/chip_lvs.py`): the schematic is the netlist OpenROAD
   wrote after routing (with power pins), over the PDK's transistor
   netlists of the cells; the PDK's KLayout deck extracts the transistors
   from the GDS. **One departure:** this deck extracts each n-well strip as
   a net of its own and the substrate as one global net (it does not join
   the well taps to the wells), so its own comparison can never match a
   schematic in which VNW is VDD and VPW is VSS. The verdict is therefore
   given by [`asic/lvs_compare.py`](../asic/lvs_compare.py), which compares
   the same two netlists with every transistor's body tied to its supply on
   both sides, and also requires the same pins by name (KLayout's comparer
   lets a pin that one side lacks pass). The antenna cell is dissolved on
   both sides, because the deck extracts its two diodes in the top cell
   (their other side is a well or the substrate), and the diodes' well and
   substrate sides are tied like the bodies. Every transistor and diode,
   its size, and every connection of gates, sources, drains and diode
   terminals are compared; **that the wells and substrate are tied to the
   supplies is not.** On the chip one comparison takes about an hour.
   **The second comparer, Netgen** (apt's `netgen-lvs` 1.5.133;
   `scripts/chip_lvs.py --comparer netgen`, which `make chip2-layout`
   uses): KLayout's comparer had not finished the second chip's top level
   (about 100,000 cells) after 2 h 20 min. `scripts/lvs_prepare.py`
   prepares the two netlists as `asic/lvs_compare.py` does, on the SPICE
   text (bodies tied, the antenna cell dissolved, pins that then connect
   nothing dropped from cells and their instances, empty cells dissolved,
   parallel devices combined; on the self-test's block the result has the
   same cells, pins and 345 transistors a side as KLayout's) and
   Netgen compares those, cell by cell and then the top: a transistor's
   source and drain may be exchanged, W and L must agree to one part in a
   thousand, areas and perimeters are not compared (the CDL has none).
   Netgen, like KLayout, lets a top-level pin that one side lacks pass
   ("altering" the pin lists); `chip_lvs.py` counts that as a mismatch.
5. The routed netlist (`chip_layout.v`, with the buffers, resized cells,
   clock tree and antenna diodes OpenROAD added) goes through the same two
   bootloader tests as the synthesized one (`sw/tiny` and `sw/chipcheck`),
   with cell models proven equal to the PDK's (`run_board.py --fallback
   chip_layout`). Zero delay: no timing in the simulation.

**That the checks can fail** (`make chip-layout-selftest`, in the gate):
`asic/selftest.v`, a block of 362 cells, goes through the same synthesis
steps, `asic/layout.tcl`, the GDS, DRC and LVS, which must come out clean
(no routing violations, no design-rule violations, LVS matching); then two
Metal2 shapes breaking the width and spacing rules are added to its GDS
(the DRC must report M2.1 and M2.2a), two inputs of one `nand2` are swapped
in its schematic (LVS must not match), and one routed Metal2 wire is cut out
of its GDS (LVS must not match). Before the pin-name check was added, the
cut wire, which left an output pin dangling, was not caught. Netgen is put
through the same three cases (match, no match, no match), and through four
faults put into the clean block's extracted netlist, each of which it must
report: two pins of one cell instance swapped, two nets joined, one pin
moved to a net of its own, one transistor made 20% wider. (Its first
version passed the cut wire: the clock pin had gone from the layout and
Netgen had altered the pin lists to match; that is what the pin check in
`chip_lvs.py` is for.) The preparation has tests of its own on small
hand-written netlists (`scripts/lvs_prepare_test.py`): an antenna cell in
the schematic against its diodes in the layout's top, a transistor drawn as
two fingers, well pins, a port cut off its wire, names differing only in
case; Netgen must match the clean pair and must not match a diode on
another net, a missing diode, a finger's gate on another net or the cut
port. Leaving out the combining of fingers, tying the well diode on the
wrong side, or not dissolving the antenna cell each fails it (tried
2026-12-14), and leaving out the tying of bodies or the dropping of pins
fails the self-test's clean block.

**How the flow got there** (each found by the self-test or the chip):
with the power straps not reaching the ring, the labelled VDD and VSS
were on an isolated ring and LVS saw unnamed supplies; with routing allowed
on Metal1, KLayout found Metal1 spacing violations (M1.2a) next to cells,
which the router, seeing only the cells' abstracts, did not; with the
global router offered 90% of every layer's tracks (and placement at 50%
utilisation aiming at 60% density), the full chip's global route had no
overflow but the detailed route still had about 64,000 shorts (mostly
Metal2) after three passes, with no sign of converging; offered 50% of
Metal2 and 70% of the others, the global route itself failed (congestion,
all of it in the left 55% of the die: placement aiming at utilisation plus
10% density had packed the cells there). Aiming at utilisation plus 2%
spreads them over the core: at 40% utilisation the detailed route started
from 37,000 violations and had 16,900 after its second pass; at 30%, from
31,200 to 13,000. 30% is what `make chip-layout` uses.

## Pictures of the layout

![The whole die: the routing layers](chip-layout.png)

**The whole die** (`docs/chip-layout.png`, 2400 x 2400 pixels, about
0.8 um a pixel): only the four routing layers, each in one colour (Metal2
yellow, Metal3 magenta, Metal4 cyan, Metal5 orange, in that order, so the
upper layers cover the lower), because every cell layer drawn at this
scale is a uniform wash. The power ring runs round the edge and the straps
of the power grid cross the die on Metal4 and Metal5. The block in the
upper half where Metal4 and Metal5 are dense is where the placer put the
most tightly connected logic (its wires climb to the upper layers to cross
it); the looser regions below are wired mostly on Metal2 and Metal3. The dark
margins are filler cells with no wiring over them.

![A close-up of 25 um at the centre of the die](chip-closeup.png)

**A close-up** (`docs/chip-closeup.png`, 25 x 25 um at the centre of the
die, 64 pixels a micrometre): every layer. The cells stand in rows 3.92 um
high between the horizontal Metal1 power rails (blue, solid), alternate
rows flipped so that neighbours share a rail; inside them the diffusion
(green), the polysilicon gates (red) and the cells' own Metal1 wiring
(blue). Over them the routed wires in outline: Metal2 (yellow, vertical),
Metal3 (magenta, horizontal), Metal4 (cyan, vertical), Metal5 (orange,
horizontal), with the vias between them and the contacts from Metal1 down
to diffusion and polysilicon in white. The short rows of three white vias
lined up on every other rail, a little right of the middle, are where a
vertical power strap of the grid comes down to the rails.

The pictures are generated, not drawn: `make chip-pictures` writes both
into `docs/` from the GDS that `make chip-layout` left in
`build/chip_layout` (KLayout running
[`asic/chip_pictures.py`](../asic/chip_pictures.py), a few seconds; the
same GDS gives the same files byte for byte). `make chip-layout` writes the
same two into `build/chip_layout`, beside `chip_full.png` and
`chip_corner.png` (the die and its lower left 80 um in the PDK's own
colours, which show little at either scale). The ones here are from the
GDS of 2026-12-17's run (md5 `a8512a6366f916849ae54640d3fa7480`; "Laid
out again on today's flow" below); until then they were of 2026-12-10's
(md5 `e433e38f240a969248d5ea47b43891f4`), whose dense block lay on the
left.

## Layout figures (`make chip-layout`, `build/chip_layout/report.txt`)

### Laid out again on today's flow (2026-12-17, twenty-fifth backup run): every corner met at 19.23 MHz

The flow (`asic/layout.tcl`) has changed since the layout of 2026-12-10
described further down: clock sink clusters of at most 10 and the repairs
after the clock tree (`3df31df`, 2026-12-15), among others. So the layout
`make chip-layout` makes today is not that one, and the earlier layout's
files are no longer on any machine of this project. This one, made by
`make chip-layout NPROC=4` on commit `7f0b2b4`'s tree (OpenROAD 10:47 to
11:04 UTC), replaces it: it is as good in every check the earlier one
passed, and these are now its figures and its pictures.

| | |
|---|---|
| Instances | 168,378: 42,465 logic cells (buffers, clock tree, antenna diodes) and 125,913 taps, end caps, fillers and decoupling cells |
| Die | **1,891.9 x 1,891.9 um = 3.579 mm²** (core at 30% utilisation, the power ring; no pads) |
| Cells' area | 1.541 mm², 44% of the core |
| Added by the layout | 492 buffers and 12,164 cells resized before the clock tree; a clock tree of 901 buffers (sink clusters of 10); after it 36 buffers, 682 cells resized and 3 hold buffers |
| Routing | Metal2 to Metal5, 7.6 m of wire; **0 violations** left by the detailed router |
| Timing after routing at 40 ns (`scripts/chip_layout.py sta --period 40`, a fresh session, 0 drivers unannotated) | typical +11.499 ns (at most 35.1 MHz), **slow −11.622 ns (at most 19.4 MHz)**, fast +21.799 ns (54.9 MHz); hold +0.558, +1.295, +0.234 ns |
| At 50 ns (20 MHz) | slow −1.622 ns: **not met**; the rest met |
| **At 52 ns (19.23 MHz)** | typical +23.499, **slow +0.378**, fast +33.799 ns setup; hold +0.558, +1.295, +0.234 ns: **timing met at every corner at 19.23 MHz** |
| Electrical rules (OpenROAD, as before) | no slew over its limit; 312 outputs drive more than 10 inputs (was 736); 4 over their load capacitance (was 1): known limits, not repaired |
| Antenna (OpenROAD's check after routing) | 208 nets over the ratios (was 189): a known limit, as before |
| Design rules (KLayout, the PDK's deck, variant C, without its connectivity rules) | **0 violations** in the 53 rule tables |
| LVS | **netlists match** (the deck's extraction, wells and substrate tie checked by `scripts/chip_lvs.py`; then Netgen, 174 s, on the extracted netlist with `--reuse-extraction --comparer netgen`). KLayout's comparer, which `make chip-layout` used for this chip until then, was still comparing after 70 minutes when the run's time limit stopped it; `make chip-layout` now uses Netgen for this chip too, as for the second chip and the engine (its faults are caught in the gate's self-test) |
| The routed netlist in simulation | `sw/tiny` (327,270 cycles) and `sw/chipcheck` (1,357,212 cycles) through the bootloader: as expected, the same cycle counts as before |
| Transistors (`scripts/chip_transistors.py --chip chip`) | **968,745 MOS** as drawn, 1,162 diodes (the two counts agree; "How many transistors" below) |

**The one line N2's timing asks for (ROADMAP):** the first chip meets
setup and hold at every corner at **19.23 MHz (52 ns)**; at 20 MHz the
slow corner misses by 1.6 ns. "Timing met at every corner at that
clock" is all it is: the antenna and fan-out limits above stay known
limits. (The earlier layout's −9.67 ns at 40 ns would have put it at
20.1 MHz; that layout cannot be timed again, its files being gone.)

### The layout of 2026-12-10 (replaced on 2026-12-17; its files are gone)

From the run of 2026-12-10 (backup run, Opus): OpenROAD's part took about
22 minutes on the cloud machine's four cores shared with the gate
(placement 2, clock tree 2, global routing 1, detailed routing 17 in six
passes), the GDS a minute, the design-rule check 24 minutes; the two simulations of the routed
netlist about 15 minutes with their build.

**Reproduced in one piece (2026-12-10, seventh backup run).** `make
chip-layout NPROC=2` in a fresh checkout of commit 843e815 (nothing under
`build/`: micromamba, OpenROAD and the PDK fetched, the SoC synthesized),
beside `make check`: exit 0, 10:48 to 12:26 UTC. OpenROAD 24 minutes
(detailed routing 18), the GDS under a minute, the design-rule check 22
minutes, LVS 46 (the deck's extraction 6, the comparison 40), the two
simulations 2. Every figure below came out the same as in the run before:
the flow is deterministic on this machine.

| | |
|---|---|
| Instances | 165,399: 41,303 logic cells (buffers, clock tree and antenna diodes included) and 124,096 taps, end caps, fillers and decoupling cells |
| Die | **1,885.7 x 1,885.7 um = 3.556 mm²**: core at 30% utilisation, margins of 12 um, the power ring; **no pads** (a pad ring of GF180 I/O cells would add some 0.4 mm on each side) |
| Rows | 473 rows of 3,323 sites (0.56 x 3.92 um) |
| Cells' area | 1.515 mm², 44% of the core after resizing and buffering (OpenROAD's `report_design_area`; fillers not counted) |
| Added by the layout | 22,331 well taps, 946 end caps, 425 buffers and 11,953 cells resized for slew and fan-out, a clock tree of 585 buffers (5 levels; 6,508 flip-flops), 606 antenna diodes, then filler and decoupling cells |
| Routing | Metal2 to Metal5, 7.2 m of wire; **0 violations** left by the detailed router (from 31,200 after its first pass) |
| Timing after routing (wires extracted with the PDK's OpenRCX rules, propagated clock, 0.25 ns uncertainty), clock 40 ns; **corrected 2026-12-11**, see "Timing after routing: the flow's own figures were wrong" below | worst setup slack **+12.76 ns typical** (25 °C, 5.0 V: **at most 36.7 MHz**), **−9.67 ns slow** (125 °C, 4.5 V: **not met at 25 MHz; at most 20.1 MHz**), +22.67 ns fast (−40 °C, 5.5 V: at most 57.7 MHz); worst hold slack +0.56, +1.30, +0.24 ns: hold met at all three corners. (`scripts/chip_layout.py sta --period 40`: a fresh OpenROAD session, every driver annotated from the SPEF. The figures published until 2026-12-11, +18.88 / +0.73 / +24.33 ns, "25 MHz met at every corner", came from the routing session and were mostly estimates) |
| Worst path | flip-flop to flip-flop in the pipeline core, 33 cells, at all three corners |
| Electrical rules | no slew over its limit (3 ns); **736 outputs drive more than 10 inputs** (the fan-out limit of the PDK's configuration, set in `asic/layout.tcl`; among them 465 leaf buffers of the clock tree, which drive up to 16 flip-flops each by design of the tree), and **1 output over its load capacitance** (0.45 pF against 0.42); OpenROAD repaired these before routing and did not get them all |
| Antenna (OpenROAD's check after routing) | **189 nets** (203 pins) over the PDK's antenna ratios: diodes were inserted after global routing only, not after detailed routing |
| Design rules (KLayout, the PDK's deck, variant C) | **0 violations** in the 53 rule tables (all but antenna and density), **without the deck's connectivity rules** (checks of wells and diffusions that follow nets): with them, KLayout was still building the whole chip's connectivity after 34 minutes on one core and was stopped; they run on the self-test's block |
| LVS | **netlists match**: 127 kinds of cell (2,046 transistors and diodes among them) and the top cell with its 41,303 logic cells, 11 pins and the supplies (`asic/lvs_compare.py`; the deck's extraction 5 minutes, the comparison about 45 minutes). The first full comparison failed on one thing only: the 606 antenna cells, whose diodes the deck extracts in the top cell while the schematic has them inside the cell; that cell is now dissolved on both sides. Not checked: that the wells and the substrate are tied to the supplies |
| The routed netlist in simulation | `sw/tiny` (327,270 cycles) and `sw/chipcheck` (1,357,212 cycles) through the bootloader: output and LEDs as the reference model's, the same cycle counts as the synthesized netlist (zero-delay simulation) |
| Density, metal fill | not checked, not added |

**Against the estimate before layout.** `scripts/chip_sta.py`, without
wires and with an ideal clock, said 29.3 ns typical and 50.9 ns slow. After
layout (corrected figures) the worst paths are 27.2 ns and 49.7 ns: a
little faster, OpenROAD having resized 11,953 cells and buffered the large
loads that the estimate's worst path suffered from, about as much as the
wires and the clock tree's latency added back.

**Timing after routing: the flow's own figures were wrong (found
2026-12-11, eleventh backup run).** The tenth run found that a fresh
OpenROAD session timing the routed second chip (`asic/sta.tcl`) disagreed
with the figures `asic/layout.tcl` printed in the session that routed it.
The same test on this chip's layout (rebuilt identically: same antenna
count, same router result) disagrees the same way: slow corner −9.67 ns
fresh against +0.73 ns in the flow. Why: in the routing session the
parasitics estimated before routing (`estimate_parasitics`) stay in force,
and this OpenROAD's `read_spef -corner` then changed only the last corner
read. Shown in a fresh session on this chip: timing with the placement
estimate gives tt +18.04, ss −0.21 ns; reading the SPEF for the three
corners after it leaves tt and ss **exactly** at those values and changes
only ff. In a fresh session without an estimate, reading the SPEF per
corner annotates every driver (`report_parasitic_annotation`: 0
unannotated; reading it for one corner only leaves 40,697 drivers of the
other two unannotated, which then time as without wires), and gives the
figures above. So the flow's typical and slow figures were essentially the
router's estimates, not the extracted wires. Since this run
`scripts/chip_layout.py run` takes the timing from a fresh session
(`asic/sta.tcl`, which must report 0 unannotated drivers), and
`asic/layout.tcl`'s own numbers are printed only for comparison, under
another name. The layout itself (placement, buffering, routing) is
unchanged; only the figures were wrong. **The first chip does not meet
25 MHz at the slow corner: at most 20.1 MHz there.**

**Antenna repair after detailed routing: tried, not kept (2026-12-10,
seventh backup run).** OpenROAD's own flow scripts follow `detailed_route`
with rounds of `check_antennas`, `repair_antennas` and `detailed_route`.
Tried in `asic/layout.tcl` on the self-test's block (`ANT_ITERS=3
scripts/chip_selftest.py`): the block has no antenna violations, so only
`check_antennas` ran, and yet KLayout then found **120 Metal2 minimum-area
violations (M2.3)** where the unchanged flow has none, twice in a row. The
DEFs differ in the routes: after `check_antennas` in the same session, the
router's small Metal2 patches (`RECT` shapes that bring a short piece of
wire up to the minimum area) are gone and the wires are rewritten as via
stacks. That is why the flow runs `check_antennas` only after the DEF and
netlists are written. Repairing antennas after detailed routing would need
either a newer OpenROAD or a separate session that reroutes from the
written DEF; neither was tried.


## The second chip (X6): the CPU and the GPU

Roadmap X6 asks for a larger chip with the pipeline core and the GPU side
by side, each in a region of its own, tested with a program that has the
GPU draw. State on 2026-12-11 (tenth backup run): **synthesized and tested
as RTL and as netlist (`make chip2`); laid out with each block in a region
of its own and routed with no router violations, now built for 20 MHz
(50 ns); timing after routing (corrected): met typical and fast, **not
met at the slow corner, at most 14.5 MHz there** (below, "The second chip's
timing"). Design rules and
LVS: see "Layout figures" below. `make chip2-layout` has still not been
run end to end in one piece (the machine restarted twice under the tenth
run; its parts were run one after another).

    make chip2          # about 10 minutes; not in make check
    make chip2-layout   # the layout: OpenROAD 49 minutes on two threads, then DRC and LVS (both run since: DRC 0, LVS matching; below)

### What it is

[`asic/chip2_top.v`](../asic/chip2_top.v): the first chip's SoC with the
GPU, connected as the simulation SoC connects it (`soc/rv32_soc.v`
compiled with `SOC_GPU`: the GPU reads RAM through the data port in the
cycles the processor leaves free and draws into the video device's
framebuffer), and the video outputs (four bits a colour, syncs, data
enable; 720 x 480 at 27 MHz). Memories are flip-flops and logic, so they
are small: **1 KiB of RAM, a framebuffer of 32 x 16 pixels** (shown four
times enlarged) **and a depth buffer of 32 x 16** inside the GPU. Nothing
in `rtl/`, `gpu/` or `soc/` is changed.

[`asic/synth2.ys`](../asic/synth2.ys) keeps four blocks as modules of
their own (the core, the GPU, the RAM, the video device), so that the
layout can give each a region and the die picture can name them from the
netlist; everything else (bus, ROM, UART, timer, GPIO, reset) is the top
level.

### The test: `sw/chip2gpu`

[`sw/chip2gpu`](../sw/chip2gpu/chip2gpu.S) (962 bytes, 992 with its data,
of the chip's 1,024) sets the palette, writes a texture and a sprite into RAM and has the GPU
draw a list ([`list.inc`](../sw/chip2gpu/list.inc), made with the driver's
triangle setup by [`gen/list.c`](../sw/chip2gpu/gen/list.c)): a fill with
depth, a shaded and dithered triangle that reaches past the framebuffer's
right edge, a textured one crossing it in depth, a flat one tested against
the depth buffer without writing it, a keyed blit and a keyed copy, a
triangle reading the same 16 texels as an 8 x 2 texture with v running
to 6, and one flat triangle drawn twice at the same depth (the second,
tested and not nearer, must not show). Then
the processor reads the 32 x 16 pixels back through the bus and prints
them. On the reference model (whose framebuffer is 160 x 120) it prints
the same pixels, found with the width that the video device's SIZE
register gives; `scripts/chip2_expected.py` checks the stored output
against the model every time (and that `list.inc` is what `gen/list.c`
prints). `make chip2` loads it through the bootloader at the UART's real
bit rate:

| | |
|---|---|
| RTL (Verilator) | output equal to the model's, 3,611,652 cycles |
| netlist after synthesis | `sw/tiny` (327,270 cycles) and `sw/chip2gpu`: equal to the model's, 3,611,652 cycles |

That the test can fail: with the depth test inverted in a copy of
`gpu/rtl/gpu.v` (`!(z < zq)` made `(z < zq)`), the RTL run fails at line 3
of the picture. Two milder bugs that the first scene (650 bytes, until the
tenth backup run) let through are caught since the last two triangles
were added, each injected in a copy of `gpu.v` and run on the chip's RTL:
the texture's height taken from its width (`<< lh` made `<< lw`: fails at
line 5) and `<` made `<=` in the depth test (fails at line 3); the
unchanged GPU passes the same run.
The test also caught a real fault (below).

### A synthesis fault found by the test

The first netlist drew different textured pixels from the RTL. A
testbench that runs the RTL GPU and the netlist's GPU side by side on the
same inputs found the first difference: two of the triangle's
accumulators (the texture coordinates) stepped by other amounts than the
RTL's from the first pixel on. By elimination: the generic netlist before
cell mapping is right; the GPU synthesized alone with the whole flow is
right; within the whole chip, mapping straight from yosys' memory is wrong
with ABC alone, without the project's ABC script, and with ABC run on one
module at a time. Writing the generic netlist out and reading it back
before mapping gives a GPU whose outputs equal the RTL's in every cycle of
the test, so that is what `asic/synth2.ys` does. The cause was not found.
The first chip's flow (one flat module) was not changed; its netlist
tests pass as before.

### Size (`make chip2`, `build/chip2/report.txt`)

| Block | Cells | Flip-flops | Cell area |
|---|---:|---:|---:|
| the core (RV32IMAC pipeline) | 17,216 | 2,626 | 0.455 mm² |
| the GPU, with its 32 x 16 x 16-bit depth buffer | 36,052 | 9,587 | 1.166 mm² |
| the RAM, 1 KiB | 31,326 | 8,256 | 1.193 mm² |
| the video device, with its 32 x 16 x 4-bit framebuffer | 10,685 | 2,343 | 0.327 mm² |
| the rest: bus, boot ROM, UART, timer, GPIO, reset | 2,360 | 315 | 0.056 mm² |
| **in all** | **97,639** | **23,127** | **3.197 mm²** |

2.5 times the first chip's cells (39,644) and 3.1 times its cell area;
three quarters of the flip-flops are memory (RAM, depth buffer,
framebuffer). A die at the first chip's 30% utilisation would be about
3.3 x 3.3 mm without pads.

Timing: `scripts/chip_sta.py` refuses the flat copy of this netlist (it
finds cells on combinational loops, the first chip's netlist has none,
the nets involved being the core's instruction-fetch request and its reset); the cause is not yet known, and
whether the loops are real or an artefact of flattening the kept modules
is for the layout's OpenSTA to say.

### The layout: regions

[`asic/regions2.tcl`](../asic/regions2.tcl) gives each block a region of
the core (left: the core above the RAM; right: the GPU above the video
device; between them a strip for the rest), sized from the blocks' cell
areas, and puts each block's cells into it by their hierarchical names.
OpenROAD's global placer in this version keeps a group of cells in its
region only when the group belongs to a power domain (tried first without:
every core cell landed outside its region), so each block's group is
attached to one (all on the one supply). With that, in a trial on this
netlist, global placement put all but 51, 64, 90 and 249 of the core's,
RAM's, GPU's and video device's cells (17,111, 31,103, 36,040 and 10,588)
inside their regions, and all 2,399 top-level cells in the strip; the
detailed placer then legalizes every cell into its region (it fails on a
cell in the wrong one). The target density had to be raised to 0.5 (the
placer's suggestion at 0.32 was 0.47). `scripts/chip_layout.py --chip
chip2` runs the first chip's flow with these settings into
`build/chip2_layout` and draws `docs/chip2-layout.png` with each region's
box and name taken from the boxes the placer was given (`regions.txt`) and
the core's edge from the routed DEF.

Two changes to the first chip's flow were needed for the regions (both
only when `REGIONS` is set): before each detailed placement, a cell the
layout added (a buffer, the clock tree's) joins the group of the region
it lies in (without this the detailed placer could not place the
buffers inside the blocks: DPL-0036); and before routing, once every cell
is placed, the regions are recorded and released, because with them in
place the antenna repair of global routing crashed the detailed placer
(DPL-0026, "legalPt called on fixed cell"). The report counts each
region's cells from that record at the end.

### Laid out again, 2026-12-14 (thirteenth backup run)

`make chip2` and `scripts/chip_layout.py --chip chip2 run --threads 2` on a
new machine (OpenROAD 18:04 to 18:52 UTC): **router 0 violations** (after
its fifth pass, not its sixth: the result is not the same as on the earlier
machine). Timing in a fresh session (`chip_layout.py --chip chip2 sta`):
at 50 ns typical +11.127 ns, fast +25.178 ns, slow −20.828 ns (at most
14.1 MHz); **at 72 ns (13.89 MHz) every corner is met**: typical +33.127,
**slow +1.172**, fast +47.178 ns setup, hold +0.388, +0.950, +0.140 ns.
The timing step now allows unannotated drivers only on nets without a
load (306 here, the core's unused trace outputs: no wire, nothing in the
SPEF) and checks that in the routed netlist. The routed netlist passes
`sw/tiny` (327,270 cycles) and `sw/chipcheck`'s successor `sw/chip2gpu`
(the model's picture, 3,611,652 cycles). The pictures in `docs/` are of
this layout. Design rules were not run again on it.

**LVS: still not established.** The deck's extraction took 21 minutes.
Then `asic/lvs_compare.py`'s preparation (both for KLayout's comparer and
for the Netgen dump) ran for 40 minutes without finishing; gdb showed it
inside KLayout's `Netlist.purge_nets()` (`db::Circuit::do_purge_nets`), not
in a comparison. So the earlier runs' "comparison that did not finish" was
very likely this step. Skipping the purge for Netgen was tried and is
wrong: Netgen then does not match even the self-test's clean block, so it
was taken back. *Fourteenth backup run:* the preparation is now done on
the SPICE text in Python (`scripts/lvs_prepare.py`, above), not in KLayout. On a
fresh layout of the same netlist (router clean, the same timing) the
deck's extraction took 1,220 s, the preparation seconds and Netgen 1,056
s: **LVS matches** (every cell, then the top: "Circuits match uniquely",
pin lists equivalent). Design rules on this layout: not yet run to the
end (stopped after 48 minutes with the run).

*Fifteenth backup run (2026-12-15):* laid out again on a new machine
(`make chip2-layout`; OpenROAD 43 minutes on four threads, router 0
violations) with the same timing to the picosecond as the thirteenth and
fourteenth runs' layouts (50 ns: typical +11.127, slow −20.828, fast
+25.178 ns; 72 ns: +33.127, +1.172, +47.178 ns setup, hold +0.388,
+0.950, +0.140 ns: **every corner met at 13.89 MHz**). **Design rules: 0
violations** in the 53 rule tables (KLayout, the GF180MCU deck, variant
C, without its connectivity rules, as for the first chip;
`scripts/chip_drc.py`, 57 minutes on four threads, alone). The flow's own
DRC had been stopped by a restart of the machine's worker, so DRC was run
by itself on the flow's GDS; LVS was not run again on this build (it
matched on the fourteenth run's build of the same netlist, whose timing
was identical). The routed netlist of this build passes `sw/tiny`
(327,270 cycles) and `sw/chip2gpu` (the model's picture, 3,611,652 cycles).

### Layout figures (2026-12-11, `scripts/chip_layout.py --chip chip2 run`, built for 20 MHz)

| | |
|---|---|
| Die | 3,288.5 x 3,288.5 um = **10.814 mm²** without pads, as before |
| Cells | 4.384 mm², 41% of the core |
| Regions | every cell of the core (17,831 with its buffers), RAM (34,658) and GPU (37,094) inside its region; 3 of the video device's 11,057 just outside |
| Router | **0 violations** left |
| Timing after routing at 50 ns (20 MHz), a fresh session (`chip_layout.py --chip chip2 sta --period 50`, every driver annotated) | typical: slack +11.58 ns (at most 26.0 MHz); fast: +25.17 ns (40.3 MHz); **slow (125 °C, 4.5 V): −19.07 ns, not met: at most 14.5 MHz**; hold met at all three (+0.51, +1.16, +0.22 ns). The routing session's own figures (+21.78, −1.61, +28.85 ns) were mostly estimates: see "The second chip's timing" |
| Electrical rules (`report_check_types`) | 141 pins over the maximum slew, 2,120 over the fan-out limit of 10, 9 over their load capacitance |
| Antenna (OpenROAD's check after routing) | 266 nets over the ratios |
| Design rules (KLayout, the GF180MCU deck, variant C, without its connectivity rules, as for the first chip) | **0 violations** in 53 rule tables (about 78 minutes on two threads) |
| LVS | **not established**: the deck's extraction ran (about 20 minutes); the comparison with the netlist (`asic/lvs_compare.py`, bodies tied to the supplies, one core) had not finished after 2 h 20 min when the tenth backup run ended, and was stopped. Tried again in the eleventh run on the rebuilt (identical) layout: stopped after 48 minutes to end the run. (The first chip's LVS, rerun in the same run on its rebuilt layout: netlists match.) For the first chip (a third of the area) the whole LVS took 46 minutes |
| Routed netlist (Verilator, cell models checked against the PDK's) | `sw/tiny`: 327,270 cycles; **`sw/chip2gpu` (the new scene): the model's picture, 3,611,652 cycles**, as RTL and synthesized netlist |

### The second chip's timing

At 25 MHz the first layout of this chip missed the slow corner, so
`scripts/chip_layout.py` builds it for 50 ns. The tenth backup run found
that a fresh OpenROAD session timing the routed design
(`scripts/chip_layout.py --chip chip2 sta --period NS`, `asic/sta.tcl`)
disagreed with the routing session's figures (slow corner −19.07 against
−1.61 ns). **Settled in the eleventh run:** the routing session's figures
mixed in the estimates made before routing (the first chip's section,
"Timing after routing: the flow's own figures were wrong", shows how), and
the fresh session's, with every driver annotated from the SPEF, are the
layout's timing. Rebuilt in this run (deterministic: the same router
result and the same in-session figures to the picosecond), the second chip
at 50 ns: typical +11.58 ns, fast +25.17 ns, **slow −19.07 ns: at most
14.5 MHz at the slow corner** (26.0 MHz typical). The worst path is in the
core. Building for a slower clock helped the routing session's estimate,
not the chip: timing repair works on the same estimates. To meet a clock at
the slow corner the layout would need its repair steps to see the real
wires (repair after routing, which this OpenROAD's flow does not do here)
or a clock of about 14 MHz; not tried yet.

### Layout figures (2026-12-10, at 25 MHz, the first layout of this chip; its timing row is the routing session's, mostly estimates)

| | |
|---|---|
| Die | 3,288.5 x 3,288.5 um = **10.814 mm²** without pads (core and power ring) |
| Cells | 4.399 mm², 41% of the core, after buffering and resizing; 104,551 logic cells (1,843 clock buffers and 1,167 antenna diodes among them) and 307,765 taps, end caps and fillers |
| Regions | every cell of the core (17,906 with its buffers), RAM (34,694) and GPU (37,094) inside its region; 1 of the video device's 11,057 just outside its edge |
| Router | **0 violations** left (76,749 after its first pass, 37 after the fifth optimisation pass, 0 after the sixth) |
| Timing after routing, wires extracted, at 25 MHz | typical (25 °C, 5.0 V): slack +14.75 ns, **at most 39.6 MHz**; slow (125 °C, 4.5 V): **slack −6.22 ns, not met: at most 21.6 MHz**; fast (−40 °C, 5.5 V): +20.82 ns, at most 52.1 MHz. Hold: met at all three (+0.36, +1.14, +0.19 ns) |
| Electrical rules (`report_check_types`) | 173 pins over the maximum slew, 2,109 over the fan-out limit of 10, 14 over their load capacitance |
| Antenna (OpenROAD's check after routing) | 312 nets over the ratios |
| Design rules, LVS | not run on this first layout (it was replaced by the later ones, on which DRC is 0 and LVS matches; below) |
| Routed netlist (Verilator, cell models checked against the PDK's) | `sw/tiny`: 327,270 cycles; **`sw/chip2gpu`: the model's picture, 2,880,664 cycles**, as before layout |

OpenSTA reports no combinational loop on the routed design; the loops
`scripts/chip_sta.py` finds in the flat copy of the synthesized netlist
are probably an artefact of that copy (not established). The pictures:
[`docs/chip2-layout.png`](chip2-layout.png) (the whole die, routing layers,
each region's box and name and its count of the netlist's cells drawn from
`regions.txt`) and [`docs/chip2-closeup.png`](chip2-closeup.png) (25 um at
the die's centre), written by `make chip2-pictures` from the GDS.

![The second chip: CPU, RAM, bus, GPU, video, each in its region](chip2-layout.png)



## The neural engine (N2): laid out with its 64 units as a grid

Roadmap N2 asks for the neural engine of N1 (`npu/npu.v`, read only) laid
out as a block of its own on GF180, its 64 multiply-accumulate units seen
as the grid they are. **State on 2026-12-17 (twenty-eighth backup run,
laid out again for "N2's timing"): laid out with every unit in a region
of its own, routed with 0 violations, the routed netlist passing the
engine's 21 cases, design rules 0 and LVS matching; setup and hold met
at every corner at 17.39 MHz (57.5 ns)**, hold at the fast corner by
3 ps; not met: the slow corner's setup at 20 MHz (17.5 MHz at most), and
1,023 nets over the antenna ratios (below). The layout of 2026-12-16
(twenty-first backup run) missed hold at the fast corner by 0.136 ns; it
is replaced. A die shot, not a chip ready to make. Its progress is in
[`docs/OPUS-LOG.md`](OPUS-LOG.md).

    make npu-chip          # synthesis and the netlist's tests, about 10 minutes
    make npu-chip-layout   # the layout, its routed netlist's cases, report, transistors
    make npu-pictures      # docs/npu-layout.png and docs/npu-closeup.png from the GDS

**What is synthesized.** [`asic/synth_npu.ys`](../asic/synth_npu.ys)
sets `npu/npu.v`'s parameters, the file unchanged: N = 8 (the grid of
N1) and memories made small, because here they are flip-flops: **A 32
words of 8 bytes (`AW_A = 5`), W 64 words of 8 bytes (`AW_W = 6`), O 8
words of 8 x 32 bits (`AW_O = 3`): 256 + 512 + 256 bytes, 1 KiB.** The
steps are the second chip's (`asic/synth2.ys`), flattened. Result:
**82,306 cells, 2.205 mm² of cell area, 13,207 flip-flops**, under the
120,000 cells the roadmap set before N = 4 would be needed.

**The netlist's test.** `scripts/npu_test.py --netlist` runs the engine's
own cases on a gate netlist, with the cells' models of
`scripts/chip_cells.py`, under Verilator, through
[`tb/npu_chip_shim.v`](../tb/npu_chip_shim.v): the directed cases (every
product of the extremes with every requantisation, sums that wrap, output
over input), 12 shape cases made to fit the small memories (one tile of
columns; checked against numpy as well as the reference model) and 6
random command sequences, each with the bus granting at once and refusing
about half. **21 of 21 pass.** A copy of the netlist with one bit of one
unit's sum held (its flip-flop's D tied to its Q) fails 5 of 17.

**The units in a flat netlist.** The units are a generate loop, not
modules, so synthesis cannot keep them whole.
[`scripts/npu_regions.py`](../scripts/npu_regions.py) finds them again:
flip-flops by the register named on their Q net (`pa[k]`, `pb[k]`,
`acc[k]` for unit k; `amem`, `wmem`, `omem` and their read registers for
the memories; the rest control), each logic cell by the flip-flops whose
inputs it reaches (one group only: that group's; several: control's), and
each row's readout (the multiplexer choosing one of the row's sums, and
the requantisation) by the units that reach it. 64 units of 610 to 664
cells (40,339 in all), eight readouts of about 700, memory A 6,548, W
12,951, O 5,932, control 10,886.

**Placement with regions: how it was made routable.** Each group in a
region of an 8 x 8 (+ readout) floorplan, the memories and control
beside the grid ([`asic/regions_npu.tcl`](../asic/regions_npu.tcl)).
Given to the global placer as the second chip's regions are (power
domains), the units converged but the memories and the control at the
core's edges never did (overflow stuck near 1.0). What works: **the whole
netlist placed flat by the global placer, then each group's cells moved
into its region by rank** (their order across and up the flat placement
kept), the regions used by detailed placement; the regions are released
before routing. Regions sized by cell area left the memories and control,
whose multiplexer trees are dense in wires, too congested to route; so
their regions are larger than their share (`NPU_ROOM` in
`scripts/chip_layout.py`: W x 1.7, A x 1.7, O x 1.4, control x 1.6) and
the core is at 25% utilisation (`NPU_UTIL`). With these the global route
ended in about 18 minutes (three threads), and the detailed router came
to **0 violations** after its seventeenth optimisation pass (66,256 after its first pass). The trials
that led here (seven of them) are in `docs/OPUS-LOG.md`, twentieth and
twenty-first runs. The same netlist placed flat without regions also
routes, and met 20 MHz at every corner (a trial); the regions cost speed
at the slow corner (below).

### Layout figures (2026-12-17, `make npu-chip-layout`, built for 20 MHz)

**What changed from the layout of 2026-12-16: one hold repair more.**
The repair after the clock tree sees only the placement's estimates of
the wires; with its margin of 0.1 ns the routed layout's fast corner
missed hold by 0.136 ns. A larger margin there (0.4 ns, twenty-seventh
backup run) found 8,268 endpoints and added 8,324 hold buffers, and the
global route had not ended 45 minutes later. Instead the hold is now
repaired once more right after the first global route, with its wires
in the delays (`--hold-grt-margin 0.15`, `asic/layout.tcl`): it found
**1 endpoint and added 1 buffer**, and the routed layout meets hold at
every corner (fast +0.003 ns). Nothing else of the flow, `npu/npu.v` or
the grid changed.

**One net's extraction is in pieces.** In the SPEF that OpenRCX wrote,
`net672` (a `buf_12` at (1,181, 1,911) um driving a copy of
`g_row[3].g_col[7].ain[4]` to one load beside it and 14 near (2,890,
890) um: about 2.7 mm of wire) reaches 1 of its 15 loads
from its driver: OpenSTA calls its driver "partially unannotated", and
`chip_layout.py sta` refuses such a layout. Its routed wires in the DEF
are one connected piece reaching all 16 pins, and LVS matches, so the
layout is connected and the fault is the extraction's. `sta
--partial-net net672` clears the net only if (1) its DEF wires are one
piece with a Metal1 via for each pin and (2) at every corner the worst
setup slack through it, less 5 x its whole R x C (1,179 ohm x 0.541 pF
= 0.637 ns, a bound on the wire delay left out), is still above the
design's worst; at the slow corner it is +8.548 against −7.044 ns. Both
rules were shown to fail: a copy of the DEF with one of the net's wires
removed gave "2 pieces, NOT cleared", and `net41`, on the slow corner's
worst path, "NOT cleared". Leaving wire delay out can only lower a hold
figure, and the hold through the net is +1.240 ns at the fast corner.

| | |
|---|---|
| Die | 2,993.9 x 2,993.9 um = **8.963 mm²** (core and power ring; no pads) |
| Cells | 3.157 mm², 36% of the core after buffering and resizing; 93,912 logic cells (buffers, 1,925 clock buffers, 6,820 antenna diodes and 1 hold buffer included) and 267,298 taps, end caps and fillers |
| Regions | 76 (64 units, 8 row readouts, memories A, W, O, control); after the layout's buffering each unit has 627 to 683 cells, of which 0 to 9 lie just outside its region; memories O, A, W: 0, 0 and 3 outside (`scripts/chip_layout.py --chip npu report`) |
| Clock tree | 13,207 flip-flops, 1,925 buffers, 7 to 8 in each path |
| Router | **0 violations** (67,335 after its first pass, 907 after the fourth optimisation pass, 38 after the tenth, 0 after the eighteenth); 1 hour of OpenROAD in all on four threads |
| Timing after routing at 50 ns, a fresh session (`chip_layout.py --chip npu sta --period 50 --partial-net net672`) | typical: +19.870 ns (at most 33.2 MHz); fast: +24.390 ns (39.0 MHz); **slow (125 °C, 4.5 V): −7.044 ns, not met: at most 17.5 MHz**. Hold: **met at all three**, +0.256, +0.843 and +0.003 ns. The flat trial met 20 MHz at every corner, so the regions' longer wires cost this |
| **At 57.5 ns (17.39 MHz)** (`sta --period 57.5 --partial-net net672`) | typical +26.120, **slow +0.456**, fast +28.890 ns setup; hold +0.256, +0.843, +0.003 ns: **timing met at every corner at 17.39 MHz** |
| Electrical rules (`report_check_types`) | 665 pins over the maximum slew, 691 over the fan-out limit of 10, 115 over their load capacitance |
| Antenna (OpenROAD's check after routing) | 1,023 nets (1,429 pins) over the ratios: diodes inserted after global routing only, as for the second chip |
| Design rules (KLayout, the GF180MCU deck, variant C, without its connectivity rules, as for the other chips) | **0 violations** in 53 rule tables (56 minutes on three threads) |
| LVS | **netlists match** (`scripts/chip_lvs.py --comparer netgen`: the deck's extraction about 20 minutes on one thread, Netgen 725 s): 127 kinds of cell and the top cell; every transistor's body on its supply, the substrate's 58,749 tap shapes all on VSS. The netlist has two output ports on one net (`m_addr[1:0]`, both 0, driven by one tie cell): the extraction names that net `m_addr[0]|m_addr[1]`, one pin, and `chip_lvs.py`, which refused such a netlist before, now names the schematic's net the same way (twenty-first backup run). That this joining can fail is shown on a small netlist in `scripts/lvs_prepare_test.py` (`make chip-layout-selftest`): two output ports joined by an assign become one pin `a|b`, which Netgen matches against a layout with that pin and does not match against a layout with the two ports apart; with the naming removed from `chip_lvs.py` its checks fail (twenty-second backup run) |
| Transistors | **2,350,104 MOS transistors** (1,172,993 n-channel, 1,177,111 p-channel) and 13,640 diodes, counted on the layout's extraction and agreeing with the routed netlist times the PDK's cell netlists (`scripts/chip_transistors.py --chip npu`; one clock buffer drawn with two devices merged). Of them 1,228,374 are decoupling capacitors (fillcap), so **1,121,730 that switch**: logic gates 564,258, flip-flops 344,230, buffers, inverters and clock tree 213,242. With the 1 KiB of memories as 6-transistor SRAM cells instead of flip-flops (an estimate): about 2,202,606 |
| Routed netlist (`npu_test.py --netlist`, Verilator, cell models checked against the PDK's) | **21 of 21 cases pass**: the directed cases, 12 shape cases, 6 random, each with the bus granting at once and refusing about half |

The pictures: [`docs/npu-layout.png`](npu-layout.png) (the whole die,
routing layers, each region's box with its name and its count of the
netlist's cells, from `regions.txt`) and
[`docs/npu-closeup.png`](npu-closeup.png) (25 um at the die's centre),
written by `make npu-pictures` from the GDS (again on 2026-12-17, from this layout). The layout pictured: router 0, design rules 0, LVS matching, the routed netlist 21 of 21 cases.

![The neural engine: 64 multiply-accumulate units as an 8 x 8 grid, each row's readout to its left, memories A, W, O and the control beside them; design rules 0, LVS matching](npu-layout.png)

## The pad ring (X7a done; X7b, the second chip in it, set aside)

Roadmap X7 asks for the chip of X6 made ready for a GF180 shuttle, the
first part being a ring of the PDK's own pad cells (`gf180mcu_fd_io`,
unpacked by `scripts/chip_pdk.py --io` from the package already in use).
State on 2026-12-15 (eighteenth backup run): **X7a done: on the
self-test block the padded flow is signed off by `make chip-padring-check`
(in check-long)**: router 0, antenna 0 after the diode rounds, no net over
10 logic loads (OpenSTA's fan-out check lists one pin, `padbuf_rst`, with
11 loads, 9 cells and 2 antenna diodes; `scripts/chip_fanout.py`),
LVS with the pads matching with the wells and the substrate's tie checked
(and failing on three faults), then metal fill and the PDK's DRC deck
with its connectivity rules, density deck and antenna deck, each 0 on the
filled layout. LVS with the pads found the core's supply not joined to
the pads' (mended: "The supply straps"). The second chip in the ring
(X7b) is set aside: what was reached is at the end of this section.

**How it is built** ([`scripts/chip_padring.py`](../scripts/chip_padring.py)):

- The synthesized core is wrapped as `chip_pads`: each input through an
  input pad (`in_c`: Schmitt trigger, no pull), each output through a
  bidirectional pad used as an output (`bi_t`: OE=1, IE=0, 4 mA, fast
  slew). The chip's pins keep the core's port names. The wrapper and the
  core are flattened into one netlist by yosys; the pads' constant control
  pins come from tie cells.
- **One 5 V supply.** The pad library has four supply rings (DVDD and DVSS
  for the pads' drivers, VDD and VSS for the core side). Its LEF shows
  that the DVDD supply pad (`dvdd`) has the VDD ring's tracks as part of
  its DVDD pin, and the DVSS pad (`dvss`) the VSS ring's as part of DVSS:
  with both kinds in the ring the four rings are two nets, VDD and VSS
  (the standard cells are 5 V cells too). Two of each on every side:
  sixteen supply pads.
- **The supply straps** (seventeenth backup run). The supply pads' only
  pins towards the core are six Metal2 fingers, about 10 um wide, at their
  core-side edge (LEF: DVDD of `dvdd` at y 345.3 to 350 um, DVSS of `dvss`
  at 349 to 350 um); their VDD and VSS bands lie deep inside the pad,
  between DVDD and DVSS bands on the same layers. The core's ring is on
  Metal4 and Metal5, and `add_pdn_ring -connect_to_pads` made no straps
  at all. DRC cannot see an open: **LVS with the pads found it** (the
  extracted core's VDD held the standard cells and nothing of the pads;
  the pads' supply was a net of its own). `connect_supply_pads` in
  `padring.tcl`, called by `asic/layout.tcl` right after `pdngen`, draws
  for each finger a Metal2 strap of its width from 1 um inside the finger
  across the gap to its own net's ring (under the other ring), and there
  single-cut vias on a 1 um grid up to the ring's layer (Via2, Via3, and
  Via4 where the ring is on Metal5), with Metal3/Metal4 plates. A finger
  whose plates would come within 1 um of another net's special wiring is
  left out: 78 of 96 straps on the self-test block, 96 of 96 on the
  second chip. With them LVS with the pads matches.
- `padring.tcl`, sourced by [`asic/layout.tcl`](../asic/layout.tcl) when
  `PADRING` is set (nothing changes for the other chips): I/O rows round
  the die, the pads spread evenly on the four sides with the supply pads at
  both ends of each, corner cells, the PDK's filler pads (10, 5 and 1 um)
  in every gap, the rings joined by abutment, the pads' bond openings as
  the chip's pins. The core's power ring is wider (10 um) and joined to
  the supply pads' pins on the core side (`add_pdn_ring -connect_to_pads`).
- Two things the PDK's files lack or get in the way of, and what is done:
  the sites the pad cells name (`GF_IO_Site`, `GF_COR_Site`) are defined
  nowhere in the package, so [`asic/io_sites.lef`](../asic/io_sites.lef)
  defines them (1 x 350 um, 355 x 355 um, from the cells' sizes); and the
  pads' signal pins are Metal2 strips reaching 86 um into the pad, under
  obstructions on every layer but a 1.6 um strip along the core-side edge,
  so the global router aimed at their middles, found no room and gave up
  (GRT-0119). The router is given a copy of the pads' LEF with those pins
  cut to their last 2 um at the edge; the layout and the checks use the
  PDK's own GDS of the pads, unchanged.
- **LVS with pads** (`scripts/chip_lvs.py --io --comparer netgen`;
  seventeenth backup run: **matches** on the self-test block). The pads'
  CDL is added to the cells', their DVDD and DVSS pins put on VDD and VSS.
  The pads' supply rails are sub-cells whose pieces of one net are joined
  only above the pad, which KLayout refuses ("must-connect nets ... not
  connected" in `5LM_METAL_RAIL_PAD_60`); so each kind of pad is
  flattened inside itself (the pads stay cells) and the pads' labels are
  removed (they label internal nets on pieces joined only through
  devices); the deck then extracts the padded layout (about a minute).
  Flattening every pad into the top made a GDS of 750 MB and an
  extraction that had not finished in 25 minutes. The comparison is
  Netgen's on the netlists `scripts/lvs_prepare.py` prepares, which now
  also: reads the pads' resistors and capacitors (CDL's `$[model]`,
  `$W=`, `$L=`; the extraction's value and model; a resistor's body,
  `$SUB=`, is not compared), applies multiplicities (`m=`: widths, areas
  and perimeters times m) and CDL's `AREA`/`PJ`, joins resistors in a
  chain through a net that joins only the two (the CDL and the
  extraction cut the pads' long resistors at different places), and
  dissolves the pad cells into the top on both sides (an extracted pad
  without labels has a pin for every piece of its rails: 40 for `dvdd`
  against 3 in its CDL). Netgen may exchange a resistor's or capacitor's
  two ends, and ignores the CDL-only properties (`dtemp`, `par`,
  `d_sab`, `s_sab`). **One exception, counted and printed: the pads' n+
  to substrate diodes (`diode_nd2ps_06v0`, 43 in the self-test block's
  pads) are left out of the schematic, because the deck extracts none of
  them from the pads' layouts**, although they carry the diode marker
  (115/5) and no exclusion layer the deck names (ESD 24/0, SAB, poly2,
  resistor, n-well) touches them. **The cause (eighteenth backup run):**
  the deck extracts `diode_nd2ps_06v0` between its n+ terminal and
  `lvpwell_con`, the LV p-well layer (204/0) (`diode_extraction.lvs`), so
  a diode needs LVPWELL under it; the pads' diodes sit in the plain
  p-substrate. Measured on the pad library's GDS (KLayout, the deck's own
  layer arithmetic): `bi_t` and `in_c` have 2 n+ terminals each under the
  marker, `dvdd` and `dvss` 4 each, and none of them inside LVPWELL. The
  deck has no device for an n+ to substrate diode, so they are not
  extracted, which is a limit of the deck, not a fault of the pads. The exception
  is refused if the layout has any such diode in its pads. Everything
  else matches device for device: on the self-test block (no diode
  rounds) Netgen's top has 5,698 devices after combining (2,283 p- and
  2,337 n-channel transistors, 216 + 216 of the DSS kind, 98 poly
  resistors, 25 MOS capacitors, 170 p+/n-well diodes, and the standard
  cells as subcircuits) and 2,491 nets on both sides. **That it fails:** the same layout before
  the supply straps, and the strapped layout with its VDD straps cut out
  of the DEF, do not match (`make chip-padring-check` does the second).
  Not compared: the resistors' bodies and the ESD diodes above.
- **The wells and the substrate in LVS** (seventeenth backup run; every
  chip, `scripts/chip_lvs.py`'s well check). The comparison ties each
  transistor's body to its supply, so it cannot see a well without a tap.
  So, before comparing, the extracted netlist is flattened and every
  p-channel transistor's body must be on VDD (its n-well reached VDD
  through a tap) and every n-channel one's on the substrate net; a well
  without a tap is a net of its own. On the padded self-test block:
  213,481 transistors, all tied. **That it fails:** the same GDS without
  its 5,908 well-tap cells still passes (each row's end cells carry taps
  too, so every well is still tied: a correct verdict); without the taps
  and the end cells, 101,579 bodies are on untied wells and LVS fails
  (`make chip-padring-check`). **The substrate's tie to VSS** (eighteenth
  backup run; every chip's LVS, `scripts/chip_subtie.py`): the deck keeps
  the substrate as a net of its own and does not join it to VSS through
  the p+ taps, so the GDS is traced apart from the deck: every substrate
  tap (p+ diffusion outside the n-wells and deep n-wells: the tap cells',
  the end cells' and the pads' guard rings') through contact, Metal1 to
  Metal5 and the vias to a net named by the top cell's labels. It passes
  when at least one tap is on VSS, none on another named net, none on an
  unnamed one. On the padded self-test block: 19,283 tap shapes, all on
  VSS (8 seconds); the self-test block without pads: 126, all on VSS.
  **That it fails:** the same GDS with every contact on a tap removed
  (`--fault cut`): none on VSS, it fails (`make chip-padring-check` does
  this). Not checked: the taps' spacing for latch-up beyond what the DRC
  deck's rules check.

**On the self-test block** (`asic/selftest.v`, 27 signal pads, a die of
1.8 mm; by hand, build/padproto): OpenROAD placed the ring and routed with
**0 violations**; the GDS has 54 kinds of cell; **DRC: 0 violations** in
the 53 rule tables with the connectivity rules (18 minutes on two
threads); **the density deck: 0 violations** (every metal already above
its 30%: the pads carry a lot of metal); **the antenna deck: 8
violations**, all ANT.16_ii_ANT.3 (Metal2 side area over 400 times the
gate area it reaches), on wires of 400 to 850 um between the pads and the
core. OpenROAD's own check after routing finds the same 8 nets; its
repair, which works on the global route, found none (`GRT-0012 Found 0
antenna violations`), with a margin of 20% and of 75% alike.

**Antenna: what was tried** (the self-test block, by hand):

- A buffer between each pad and the core, moved to the core's edge in
  front of its pad after global placement (`place_pad_buffers` in
  `padring.tcl`), so that the long wire is a net between standard cells:
  **8 nets down to 5** (kept). The 5 left are ordinary nets inside the
  core (the block is spread thin over a core far larger than it needs),
  and the global route's estimate still finds none of them.
- Repair after detailed routing, as OpenROAD's own flow scripts do it
  (`check_antennas`, `repair_antennas`, route again): **fails in this
  OpenROAD build** with `GRT-0221 Cannot create wire for net _000_`, a
  net from a tie cell to a pad's OE pin that ends on the pad's pin.
  Not kept.
- **Diodes of our own, then the flow again** (`asic/layout.tcl`,
  `ANT_DIODES` and `ANT_LIST`; kept): if OpenROAD's check after routing
  finds violated gates, it appends each (instance, pin) to a list and the
  run stops; `scripts/chip_layout.py` runs the whole flow again from the
  netlist, which puts an antenna diode cell beside each listed gate on its
  pin's net right after placement, before the clock tree and routing (a
  gate listed twice gets two); at most three rounds. **On the self-test
  block: 5 nets -> 0 in one round** (with the pad buffers; without them 8
  -> 5 -> 0 in two), router 0 violations, **the PDK's antenna deck 0**.
  **But KLayout's DRC is not clean after it: 197 violations** with the
  pad buffers (M2.3 187, M2.1 4, M2.2a 4, M3.3 2) and **228** without
  them (M2.3 216, M3.3 6, M2.1 3, M2.2a 3), where the same block laid
  out once without diodes had 0. The M2.3 (minimum Metal2 area) shapes
  are bare via landings, 0.28 x 0.38 um, most of them at the core's
  north-east corner (x 1,366 to 1,377 um, y 1,364 to 1,380 um), not at
  the diodes; the router reports none of them. That corner holds a clump
  of the tie cells that give the pads' control pins their constants (one
  tie cell for each such pin). The same block laid out by the same
  flow without the diode rounds (build/padproto6, 05:17) is **DRC 0**:
  so the diodes bring them, though not at their own places.
  **Found and mended in the seventeenth backup run:** in the antenna
  rounds `check_antennas` ran before `write_def`, and OpenROAD's antenna
  checker reorders the routed wires and loses the patches the router
  adds for Metal2's minimum area (the DEF's `RECT`s in the nets: 252 of
  them in the layout without diodes, 0 in the one with). The M2.3
  shapes were the via landings those patches had covered. `check_antennas`
  now runs only at sign-off, after everything is written, and lists the
  gates for the next round from there. The block with one diode round:
  router 0 violations, antenna check 0, 0 Metal2 shapes under the
  minimum area (a KLayout count), DRC below.
- What did not work on the way: re-routing in a fresh OpenROAD session
  that reads the routed design back (this OpenROAD's detailed router
  fails when run twice in one session, `vector::_M_range_check`): it
  reached 0 antenna violations, with 189 DRC violations of the same kinds
  as above (so the session was not their cause); and routing only the
  diodes' nets in such a session, keeping the other wires: the router
  refuses kept wires that end on a pad's pin (`DRT-1010 Unsupported
  non-orthogonal wire`).

**Metal fill** ([`asic/fill.py`](../asic/fill.py), KLayout): squares of
3 um on a 4.5 um grid on each metal's dummy datatype (34/4, 36/4, 42/4,
46/4, 81/4, which the decks count with the drawn metal), at least 2 um
from every drawn shape and blockage of that metal and outside the pads.
On the self-test block: Metal1 38.3 -> 41.6%, Metal2 33.2 -> 45.2%,
Metal3 47.7 -> 61.0%, Metal4 49.4 -> 63.0%, Metal5 50.3 -> 64.0% of the
die. **The filled layout: DRC 0 violations** (the 53 rule tables with
the connectivity rules) **and the density deck 0 violations**. That the
check would see a bad fill: the same block filled with the squares 0.15
um from the wiring (`-rd keep=-0.6`, less the squares' half gap of 0.75
um) gives **129,653 violations** (M1.2a 119,309, M1.1 6,652, M2.2a 1,599,
M3.2a 966, MT.2a 748, MT.2b 226, M2.1 75, M3.1 58) against 20 for the
block without fill (NW.2b_MV, both without the connectivity rules, under
which that well rule is checked without knowing the wells' nets).

**Load and fan-out** (seventeenth backup run; `drv.rpt` of the layout,
`report_check_types -max_slew -max_capacitance -max_fanout`). The
constraints of the chips without pads model each input as driven by the
library's smallest inverter and each output as loading one gate input
(0.073 pF): right for a block whose pins meet other logic, wrong for pad
terminals that meet a board. On the padded self-test block that gave 9
input pins with edges of 87 ns into the input pads' 3.1 pF, and 9 ports
over the inverter's 0.24 pF: 27 violations, all at the PAD terminals,
none inside the core. With pads (`PADRING` in `asic/layout.tcl`, `IO` in
`asic/sta.tcl`) the inputs now arrive with edges of 0.5 ns and each output
pad drives 5 pF (a board trace and one CMOS input; assumed, not taken from
any board). With the pads' drive pins tied for 8 mA
(`PDRV0` 1, `PDRV1` 0) the 17 output pads' edges into 5 pF were 1.93 ns;
**the strongest drive (`PDRV0` and `PDRV1` both 1, eighteenth backup run)
gives 1.13 ns, still over the 1 ns `max_transition`** that the pad library
gives every pin of the cell. That limit cannot be met at the PAD pin with
much of a board load: the same library lets PAD drive 30 pF
(`max_capacitance`), and its own table for the strongest drive (typical
corner, rising) gives 1.08 ns at 14.8 pF and 2.26 ns at 32.8 pF; the
1.13 ns is the worst of the three corners. So 17 slew violations remain, all at output pads' PAD
terminals, whose real edge is set by the board, not the chip; nothing
inside the core is over a limit. A smaller assumed load was not used: it
would only be chosen to pass. Fan-out: no violations (limit 10) on the
self-test block; on chip3 the clock tree had 2,174 (leaf buffers driving
up to about 25 flip-flops), so `clock_tree_synthesis` now makes clusters
of at most 10 sinks and `repair_clock_nets` and `repair_design` run again
after the clock tree (eighteenth backup run).

**Which shuttle's rules, and what stands between this and a submission**
(seventeenth backup run; nothing has been submitted anywhere). The
checks here are the PDK's own: KLayout's GF180MCU DRC deck (all 53 rule
tables, with its connectivity rules), its antenna deck and its density
deck, and LVS by its extraction deck; OpenROAD's own antenna check.
They have not been run against any shuttle's own check. The open GF180
shuttle current in 2026 is wafer.space's (runs 1 to 3); a web search on
2026-12-15 found that its pages ask for a local run of its
`gf180mcu-precheck` tool ("the same DRC check" its submission platform
runs), sign-off DRC, LVS, ERC and antenna checks, its pad and ESD
guidelines, and a padframe from its project template sized to its slots
(four slot sizes in run 3; the sizes changed between runs). Its pages
could not be read from this machine (the session's network does not
reach crowdsupply.com) and its precheck tool and template are not
installed here (the owner's approval covers the PDK and OpenROAD only).
So, still between this layout and a submission: (1) the shuttle's
padframe and slot size in place of this ring of the PDK's pads; (2) its
precheck, and ERC, neither run here; (3) the second chip through the
whole padded flow (below); (4) the open items above: the output pads'
edges (1.13 ns, see above), the ESD diodes the LVS deck has no device for. Sources: crowdsupply.com/wafer-space/gf180mcu-run-1,
gf180mcu-run-2, gf180mcu-run-3 (search results' summaries, not read in
full).

**The second chip in the ring** (`python3 scripts/chip_layout.py --chip
chip3 --rounds 0 run`, after `make chip2`): `chip2_top` inside 26 signal
pads and 16 supply pads on a die of 4.13 mm (4,130 um: chip2's core of
3,290 um and 420 um a side for the pads), built for 72 ns. **Laid out
in the seventeenth backup run** (from 122a2c7's flow; OpenROAD 06:09
to 06:53 beside other jobs, 3 threads): all 96 supply straps made;
**detailed route 0 violations**; **timing after routing, every corner
met at 13.89 MHz** (typical +32.303 ns setup, at most 25.2 MHz; slow
+0.262 ns, at most 13.9 MHz; fast +46.478 ns; hold +0.438, +1.033,
+0.172 ns); GDS of 210 MB, 144 kinds of cell. **Antenna: 329 nets over
the ratios** (352 gates listed for a diode round; this pass had none).
Load and fan-out (`drv.rpt`, with the pad constraints above): **2,174
pins over the fan-out limit of 10** (the clock tree's buffers drive
about 20 each, and the like), **82 over the slew limit** (3 ns: e.g. the
long wires to the output pads' buffers, which on this chip are not moved
to the core's edge, 6.48 ns) **and 22 over a capacitance limit**: not
fixed yet. Two false starts first: one begun
before the supply straps (stopped), one that failed in detailed
placement (the pad buffers moved into the blocks' regions, DPL-0036;
on a chip with regions they now stay where global placement puts them).
DRC and LVS of that layout: **not finished** (the DRC, without the connectivity rules, 4 threads, was still running after 80 minutes when the run ended; the machine's build is not kept).

**Eighteenth backup run** (OpenROAD 2.0 from the same flow with this
run's changes: clock sink clusters of 10, `repair_clock_nets` and
`repair_design` after CTS, the antenna diodes placed after CTS and
adopted by their regions): the first pass (09:05 to 09:43) routed with
**0 violations** and met timing at every corner (in-session slack at
13.89 MHz: typical +45.5 ns, slow +23.2 ns, fast +49.5 ns; hold +0.36,
+1.06, +0.15 ns); **348 nets over the antenna ratios**, whose 378 gates are
now kept in `asic/chip3_antenna.txt` (`chip_layout.py --antenna-list`
starts the next pass from them on a fresh machine). Load and fan-out
(`drv.rpt`): **595 fan-out violations**, which `scripts/chip_fanout.py`
sorts as **93 clock-tree buffers** (11 to 22 loads, from 2,174 with the
default clusters) and **502 that count antenna diodes as loads**; **none
has more than 10 logic loads**; 74 slew violations (most in the video
device's block, 3.69 ns against 3 ns, and the output pads') and 3
capacitance (0.10 pF against 0.09). The pass with the diodes failed in
detailed placement at first (170 of the 378 diodes outside their
regions' cells; mended: they join their region) and was started again
at the lowest priority beside the merge gate; its figures, if it
finished, are in docs/OPUS-LOG.md. Set aside as X7b (ROADMAP.md): a pass
of the flow, the whole chip's DRC and its LVS need about five hours,
more than one run on a fresh machine.

![The second chip inside its ring of pads](chip3-layout.png)

![25 um at the second chip's centre, in the ring](chip3-closeup.png)

## The clock at which every corner is met (ROADMAP, "N2's timing")

Setup and hold at the typical, slow and fast corners, from
`scripts/chip_layout.py [--chip ...] sta --period <ns>` on each routed
layout (a fresh OpenROAD session, the wires extracted). "Timing met at
every corner at that clock" is all it says: the antenna, fan-out and slew
limits listed with each layout stay known limits.

- **First chip (X3): 19.23 MHz (52 ns)**, slow corner +0.378 ns, hold
  +0.558, +1.295, +0.234 ns (the layout of 2026-12-17; at 20 MHz the slow
  corner misses by 1.622 ns).
- **Second chip (X6): 13.89 MHz (72 ns)**, slow corner +1.172 ns, hold
  +0.388, +0.950, +0.140 ns ("Laid out again, 2026-12-14" above).
- **Neural engine (N2): 17.39 MHz (57.5 ns)**, slow corner +0.456 ns,
  hold +0.256, +0.843, +0.003 ns (the layout of 2026-12-17, with the hold
  repaired again after the global route; `net672` cleared by
  `--partial-net`, above; at 20 MHz the slow corner misses by 7.044 ns).
  The layout before it missed hold at the fast corner by 0.136 ns at any
  clock.

## How many transistors (`make chip-transistors`)

Counted on 2026-12-11 (eleventh backup run; the first chip's column again on 2026-12-17, on its layout of that day) by
[`scripts/chip_transistors.py`](../scripts/chip_transistors.py), two
independent ways that must agree:

1. **From the layout:** the transistor netlist the PDK's KLayout LVS deck
   extracts from the GDS (`build/<chip>_layout/lvs/<top>_extracted.cir`,
   written by `scripts/chip_lvs.py`), each cell's devices counted once per
   placed instance.
2. **From the routed netlist:** every cell instance of the netlist OpenROAD
   wrote after routing, plus the cells only in the routed DEF, times the
   devices in that cell's netlist in the PDK
   (`libs.ref/gf180mcu_fd_sc_mcu7t5v0/spice`; the script also checks that
   the PDK's CDL, which LVS uses, says the same of every cell).

The two are accepted as agreeing only if the layout places exactly the
netlist's cells, each kind as often, and every difference in devices is a
cell whose PDK netlist writes as several transistors in parallel what its
layout draws as one gate (then the PDK's devices, merged in parallel with
their widths added, must be exactly the layout's, kind, length and width).
That is so for one cell, `clkbuf_1`: the PDK's netlists split its input
stage's p-channel transistor (1.05 um wide) into two of 0.525 um, which
the layout draws as one. So the figures below are **the chip as drawn**,
from its own extraction. That the check can fail: a copy of the first
chip's extraction with one transistor taken out of the `nand2_1` cell, and
another with one flip-flop taken out of the top cell, are both refused
(exit 1). Diodes are the antenna-protection diodes (two in each antenna
cell); "decoupling capacitors" are the `fillcap` cells the layout puts in
empty space, MOS transistors used as capacitors between the supplies, which
switch nothing but are transistors on the die.

| | first chip (X3) | second chip (X6) |
|---|---|---|
| **MOS transistors, as drawn** | **968,745** (483,353 n-channel, 485,392 p-channel) | **2,957,709** (1,476,685 n-channel, 1,481,024 p-channel) |
| **diodes** | **1,162** | **2,338** |
| from the routed netlist times the PDK's cells | 968,778 MOS, 1,162 diodes: 33 more, the 33 `clkbuf_1` above | 2,957,749 MOS, 2,338 diodes: 40 more, its 40 `clkbuf_1` |
| of which decoupling capacitors | 409,268 | 1,355,278 |
| without them (the transistors that switch) | 559,477 | 1,602,431 |
| flip-flops and latches | 159,744 | 559,546 |
| logic gates | 294,414 | 806,328 |
| buffers, inverters, clock tree | 105,319 | 236,557 |
| memories in flip-flops | RAM 4,096 bits: 99,904 | RAM 8,192 bits: 196,612; framebuffer 2,048 bits: 49,368; depth buffer 8,192 bits: 196,608; together 442,588 |
| **estimate with the memories as 6-transistor SRAM** | **about 893,000** (968,745 − 99,904 + 4,096 × 6 = 893,417); without the decoupling capacitors about 484,000 (484,149) | **about 2,626,000** (2,957,709 − 442,588 + 18,432 × 6 = 2,625,713); without the decoupling capacitors about 1,270,000 (1,270,435) |

**The SRAM estimate is an estimate**, not a measurement: it takes off each
memory's storage flip-flops (found by the register's name on their Q
pins, and checked to number exactly the memory's bits), counted from the
PDK's netlists, and adds 6 transistors per bit. Everything else stays as
laid out, including the memories' read multiplexers and write-enable
decoding, which stand in for an SRAM's address decoders and sense
amplifiers; those are not modelled, nor would the decoupling capacitors
stay the same on a smaller die.

### Beside well-known processors

| processor | year | transistors | source |
|---|---|---|---|
| Intel 4004 | 1971 | 2,300 | Intel, "The Story of the Intel 4004" (intel.com, Intel Museum) |
| Intel 8086 | 1978 | 29,000 | Intel, Microprocessor Quick Reference Guide (intel.com press kit) |
| Intel386 DX | 1985 | 275,000 | the same |
| Intel486 DX | 1989 | 1,200,000 (Intel's rounding) | the same |
| Pentium (P5, 60/66 MHz) | 1993 | 3,100,000 | the same |
| this project's first chip (X3) | 2026 | 968,745 MOS (559,477 without decoupling capacitors) + 1,162 diodes | `make chip-transistors`, above |
| this project's second chip (X6) | 2026 | 2,957,709 MOS (1,602,431 without decoupling capacitors) + 2,338 diodes | `make chip-transistors`, above |
| this project's neural engine (N2) | 2026 | 2,350,104 MOS (1,121,730 without decoupling capacitors) + 13,640 diodes | `scripts/chip_transistors.py --chip npu`, N2's table above |

The published figures are Intel's own, as Intel rounds them; they were
not fetched again in this run (the cloud machine's network policy allows
only the package hosts the owner approved), so they are quoted as
published, not checked here. They are not like for like: Intel's chips
were hand-drawn and full-custom, with no decoupling-capacitor fill, their
memories in dense custom cells (the 486 and Pentium have on-chip caches);
this project's are standard cells, with every memory in flip-flops. The
first chip's core (32-bit RISC-V with multiply, divide and compressed
instructions, 512 bytes of RAM) comes to about twice the 386's count
without its decoupling capacitors, and the second (the same core, the GPU,
2.25 KiB of memories in flip-flops) to between the 486 and the Pentium.
Much of the difference is storage: a standard-cell flip-flop costs 24 to
32 transistors (`dffq_1` to `dffq_4`) where an SRAM bit takes 6, which is
what the SRAM estimate above takes out for the memories (the register file
and other registers stay in flip-flops).


## What a fabrication submission would still need

1. **The layout's remaining violations fixed**: the 189 nets over the
   antenna ratios (diodes after detailed routing too, or jumpers to upper
   metal; see the note below), the fan-out and capacitance violations; metal fill and the
   density rules; the deck's connectivity rules on the whole chip (given
   the hours they need); a sign-off timing check by an independent tool at
   more corners (and with extraction per corner: here one nominal
   extraction is used for all three).
2. **Physical verification beyond this flow's**: that the wells and the
   substrate are tied to the supplies (the KLayout deck used here does not
   join the well taps; Magic and Netgen, which the PDK's own flow uses for
   LVS, need a newer Magic than apt's); the foundry's full rule deck as the
   shuttle requires it.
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
   the bootloader test (the routed netlist passes it here, without delays),
   and the checks of `make check` that make sense on a netlist.

## The tools: versions and checksums

Fetched by `scripts/chip_tools.py` and `scripts/chip_pdk.py`, which check
the SHA-256 of the two pinned packages (micromamba, OpenROAD) and of the PDK
before using them; micromamba resolves OpenROAD's libraries from the `main`
channel on conda.anaconda.org, and the list below is what it installed on
2026-12-10 (written by `chip_tools.py` to `build/eda/packages.txt` every
time, so a later install that differs can be seen).

- micromamba 2.10.0 (conda-forge, `micromamba-2.10.0-0.tar.bz2`), SHA-256
  `9a97976244929bbae28fb1fae504e74a3e7e6d1932870e3a03321f01b7fbd07b`; only
  its `bin/micromamba` is used, from `build/eda/mm`.
- OpenROAD `2.0_12381_g01bba3695`, build `20240223_100318_py310`
  (litex-hub), SHA-256
  `5f591c092468e4787b2e8683c51a149058ad83e446eae78c2b19e78f539c6322`.
- The PDK: open_pdks 1.0.471 for gf180mcuC (litex-hub,
  `open_pdks.gf180mcuc-1.0.471_1_gd8bfd6f-20240223_100318.tar.bz2`), SHA-256
  `677c4d9b19543e8eacbc33c63f0d2e36191673acdb40fc4e0d09d532f83e1451`.
- KLayout 0.28.16 (Ubuntu 24.04 apt, `0.28.16-0ubuntu0.24.04.1`).
- Not used: Magic 8.3.105 (`8.3.105+ds.1-1.1`) and Netgen 1.5.133
  (`1.5.133-1.2`) from apt, installed to try them (see above).

| package | version | build | channel | SHA-256 |
|---|---|---|---|---|
| _libgcc_mutex | 0.1 | main | main | `476626712f60e5ef0fe04c354727152b1ee5285d57ccd3575c7be930122bd051` |
| _openmp_mutex | 5.1 | 52_gnu | main | `2f2c16a33f51ba032e8d4929b4d2e9173d81931d8d280a4a4a85a2412e8bdaf0` |
| bzip2 | 1.0.8 | h5eee18b_6 | main | `235f266d5f9c3c61748bb1af0eff21bc7ed2a2a356b97ff28d9c1135039b08b0` |
| ca-certificates | 2026.11.5 | h59cdc77_0 | main | `9ef98b182fb749f7f7682758c0f361a35a3e733a559006b0ddb7dafb82a0e233` |
| dbus | 1.16.4 | h5098361_0 | main | `f58ddd7a77d5ecb05b2bc42885132c85177edbd83a7a23aa4aa33c76c1037cb3` |
| expat | 2.10.0 | h7354ed3_0 | main | `b814b7a4a5676db31c3061d931ab862689e7857d1ecd1ff85552e9ee6b91961e` |
| fmt | 8.1.1 | hd09550d_1 | main | `976435d5c6327a9c25228c65c861aea26faf22727849e6691567b6de90e48aa0` |
| fontconfig | 2.13.0 | h9420a91_0 | main | `ffe86ebaaefc301ebb5c79cbd278bbcdd0df0b895a909650c9e234cd32c44117` |
| freetype | 2.14.1 | hf5b9546_0 | main | `f037be7ebf39d52add8d10679174b3a5af68cad2b0db8a6de5ea69d0adde98c8` |
| glib | 2.86.3 | h617169b_3 | main | `afd4fe44a3c453aa2bd9e16f6d3ff11ed1f5d5a7d929d921f811a96340bc6028` |
| glib-tools | 2.86.3 | h9fad118_3 | main | `88134ff665feaa34fe27b2bec9d48fa0a5331d97575c2dc333b98ea6ba7b9423` |
| gst-plugins-base | 1.14.1 | h6a678d5_1 | main | `e81dae03d17db2d5dbf9eb822fb15efe8dc0c5d768b499668a499114073369d8` |
| gstreamer | 1.14.1 | h5eee18b_1 | main | `dfd5bd5d2dfdc796e42b1b79bde009eb4727da5a7aa2a027f20ba8b52daa60e0` |
| icu | 58.2 | he6710b0_3 | main | `fdf7a480fcb598d164cbd28d3ce015d7de52db30f76faf7a15fbb8bbc7b8c5af` |
| jpeg | 9f | he7e78df_1 | main | `0cc3bc4f9e6f65ea460d8be4b2704439e817739d57c4c91e10e11184131e67f6` |
| ld_impl_linux-64 | 2.44 | h9e0c5a2_3 | main | `4a4875ab4354d4a1bf1695850efad8787d7063387ed6b5aec5ecb659869e2590` |
| libboost | 1.73.0 | h28710b8_12 | main | `a50ab136dc48182339fdd96887b9a8c1e4967a0377d4d4ed16bea2538ef63ec3` |
| libexpat | 2.10.0 | h7354ed3_0 | main | `1d29ff2965eae93da3520725b14f98e6c726b87cacbab817afe3c311c6a4f16b` |
| libffi | 3.4.8 | h06d3fd0_3 | main | `d000d5d1843f472c7c8f750af2113013c74e9dcdcbe58220568d9d37df5a8607` |
| libgcc | 15.2.0 | h69a1729_8 | main | `10fbca6e0cc0da1018f82f3c92e3841e734e704dbfee5df88ae652a49d8b402f` |
| libgcc-ng | 15.2.0 | h166f726_8 | main | `3b4b734309a58b3ded42e01aecfbb91b029ad22d768a4c9f0f4f0006a3172203` |
| libglib | 2.86.3 | h8b17d9a_0 | main | `081bbe82ef09200d431c4e6740ec73ead45625b6d98ec7fc9e4ad54d3691b851` |
| libiconv | 1.18 | h75a1612_0 | main | `8852881ce7522ad4b9eb45ba94cd353f6b381ffd3f9fb5d31426ce2abd8c3ab0` |
| libpng | 1.6.54 | hee55ce4_0 | main | `6001fb2090a105b4ac117e910dc5164c0622e0dc650f67c90b985b5c3a3a2a4c` |
| libstdcxx | 15.2.0 | h39759b7_8 | main | `30b7a96c0f1f527d16ec9ec7f80404f34d4b916332cca0634111ed077d7fc870` |
| libstdcxx-ng | 15.2.0 | hc03a8fd_8 | main | `35c3aff92b054a79655da09d4435faefcd7b23303d225b327065db9d263766ed` |
| libuuid | 1.41.5 | h5eee18b_0 | main | `2a401aafabac51b7736cfe12d2ab205d29052640ea8183253c9d0a8e7ed0d49a` |
| libxcb | 1.17.0 | h9b100fa_0 | main | `f9cd1564fc83261ddba7496404f18143d4f8fda52e42c040005c1b1ad3e47f56` |
| libxml2 | 2.9.9 | 20220706_155948 | litex-hub | `186e479218d15be776c4ba150be5e7e6a67668bb9fa1c80febd68f8140b03ce2` |
| lz4-c | 1.9.4 | h7354ed3_5 | main | `1dbe45752d84df4b5bf0d565667b25af47b2e5f71dac48a94005b01685e675ef` |
| ncurses | 6.6 | hfaaeb4e_0 | main | `a080cfac9b51bb62dcd54823622e602cd8cd8d67406c76cbbdfc0602f9e822b8` |
| openroad | 2.0_12381_g01bba3695 | 20240223_100318_py310 | litex-hub | `5f591c092468e4787b2e8683c51a149058ad83e446eae78c2b19e78f539c6322` |
| openssl | 1.1.1w | h7f8727e_0 | main | `4e659c1be67de22803c1ddc269b6b74fdbdcb56a4fa18ab689891b35a6b644b5` |
| packaging | 26.3 | py310h06a4308_0 | main | `e278a9e89d5f93933fb12627f4b15a53caf6225817f59a5b2718622ccc2e0588` |
| pcre2 | 10.46 | hf426167_0 | main | `c817569288774a61a8081a9e3aa13de5b24f2fd7c971618c7593c4f1764ad0f8` |
| pip | 26.2.2 | pyhc872135_0 | main | `b795a5520306bf54aa8d0ae86531c6035881f31169a35066b3e0fb1eb9ca8740` |
| pthread-stubs | 0.3 | h47b2149_2 | main | `f9ccf45615a75712116b79a4b02fbc69e681b4e82d65a0dd11430fac3244623c` |
| python | 3.10.13 | h7a1cb2a_0 | main | `d1e383233d8bd6e0a65b4659c3eeec754df7df60c1b872619e12e9f707edd619` |
| qt | 5.9.7 | h5867ecd_1 | main | `5085610d80131ae721bd206af12857acaa4bc1b7b0eda6bc07c52f2277e9db25` |
| readline | 8.3 | hc2a1206_0 | main | `0a438fa74f2776bde137017d6c18214b5da65b557f6a59f877fa4e091582f789` |
| setuptools | 84.2.1 | py310h06a4308_0 | main | `bddf14cce21fbcb4781ee8d0fad58d83ddad1e30a16db570839f7bc110e02bdb` |
| spdlog | 1.9.2 | hd09550d_0 | main | `a2589af6a377a3047e7bd292d24f84116b2746eecd9726dc52a36eb1314cb0b1` |
| sqlite | 3.51.1 | he0a8d7e_0 | main | `7f5ed30f1fd5a9affaf7ea4e0c6b173ee1336138d8a9e4d6ac86908dc0577acb` |
| tk | 8.6.15 | h54e0aa7_0 | main | `a3bcd301ddd0bdb2f52f9bd3274fabe3c33d43ed61e58ee657efeac01b4be157` |
| tzdata | 2026c | he532380_0 | main | `52adc4b0a9cce2ffb8ad319d54b7c940ae7961f7caf7ce6851eec4b3f542c368` |
| wheel | 0.48.0 | py310h06a4308_0 | main | `2f663d83d594aa9d29895d446d8119c3720a85e2de6d02fd0a9e79ae2735e63f` |
| xorg-libx11 | 1.8.14 | h65de747_0 | main | `bfa0f3f6232453ef46663209af0d5f59f179f609e39ba8c36c8afaabd61473b1` |
| xorg-libxau | 1.0.12 | h9b100fa_0 | main | `68acf87da69a0237d5083798a9cc9b89d2887a84a5323aa740006b53cd5159ef` |
| xorg-libxdmcp | 1.1.5 | h9b100fa_0 | main | `459c8497d1c22b020404b481fa12011abeb27d8eefde37dd4ac9f5a443fd5ac7` |
| xorg-xorgproto | 2025.1 | h47b2149_0 | main | `1fc1b37830927279255d31775497f8abf5b872e924ed48fedab129ee6a75657a` |
| xz | 5.8.4 | h140a991_0 | main | `d9383d80b09c9cbb3b1b689f173e84d6e75a4a61ecd4eebee6dae0adc6441793` |
| zlib | 1.2.13 | hd233ad5_2 | main | `36041c32ac8079a784cc09b1ad6f623554196933cec2b79b5ed9b3c33e6a1abe` |
| zstd | 1.5.6 | hc292b87_0 | main | `a4fedef6613211d1d647efbafb0154764d351c713a6e775c43ec1dcf71754317` |
