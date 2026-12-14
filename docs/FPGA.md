# The Tang Nano 9K build

`fpga/tangnano9k/` puts the SoC (`docs/SOC.md`) on a Sipeed Tang Nano 9K:
Gowin GW1NR-9, part number GW1NR-LV9QN88PC6/I5. Everything here was built
and tested with open-source tools and in simulation. **Nobody has loaded it
onto a board yet**: the agent that wrote it has no hardware. What has and
has not been shown is spelled out under "What is proven and what is not".

**With a board in hand, start with `january/START_HERE.md`**, not here: it
goes up a ladder of prebuilt bitstreams, simplest first, so that a failure
says where it is, and it needs neither the FPGA tools nor a compiler.
"First power-on" below is the same thing for the plain design alone, from
a bitstream you build yourself; this file is the reference for how the
designs are made and why.

## What is on the board

| | |
|---|---|
| Core | RV32IMAC, machine mode, static branch prediction, iterative multiplier (four bits per cycle), no PMP |
| Clock | the board's 27 MHz oscillator, directly; no PLL |
| RAM | 32 KiB at `0x8000_0000`, in 16 of the 26 block RAMs |
| Boot ROM | 1 KiB at `0x0001_0000` with the UART bootloader (`sw/boot/boot.S`, 324 bytes), in 2 block RAMs; the core starts there |
| UART | on the board's USB serial bridge, 115200 baud, 8N1 (27 MHz / 234 = 115,385 baud, 0.16% fast) |
| LEDs | the six LEDs are GPIO outputs 5:0 (a 1 lights the LED) |
| Buttons | one resets the SoC and brings the bootloader back; the other is GPIO input bit 0 (reads 1 when released, 0 when pressed). GPIO input bit 1 is the reset button's pin, so a running program reads it as 1 |

The top level is `fpga/tangnano9k/tn9k_top.v`, the pins are in
`fpga/tangnano9k/tn9k.cst`. A second design adds a picture on the HDMI
connector: see "Video".

## Size and speed

**Since 2026-12-14 the bitstreams in `january/` are of a later build than
the tables below describe**: the core gained ports for several cores
(`docs/MP.md`), tied off on the board, and `make january` rebuilt every
design. That build (`january/bitstreams/MANIFEST.txt`): plain 6,170 LUT
sites, 1,487 flip-flops, 18 block RAMs, fmax 39.33 MHz; with HDMI 6,758,
1,670, 23, 39.82 MHz; the demo 6,144, 1,487, 16, 33.46 MHz. The tables'
breakdowns and the rows about seeds were not measured again.

From `make synth` (yosys 0.71 `synth_gowin -nowidelut`, nextpnr-himbaechel
0.11.1, Apicula 0.32; the full report is `build/fpga/summary.txt`):

| | Used | Available | |
|---|---|---|---|
| LUT sites | 6,168 | 8,640 | 71.4%; 28.6% spare. 4,754 LUTs, 1,158 adder cells, and 32 LUT-RAM cells (the register file) which take 8 sites each |
| Flip-flops | 1,487 | 6,480 | 22.9% |
| Block RAMs | 18 | 26 | 16 RAM, 2 boot ROM |
| fmax | 31.17 MHz | 27 MHz needed | 15.4% margin, nextpnr seed 1. The build before this one had 38.14 MHz and 23 fewer LUT sites; what changed is the SoC's address decoding (the disk's size register and the unused disk ports of roadmap S2). It is the lowest figure this design has had, and whether the decoding or the placement cost the 7 MHz has not been separated: the figure has moved by as much between builds of the same logic |

`make synth` fails if less than 15% of the LUT sites are spare, if timing
is not met at 27 MHz, or if the memories are not block RAM in the
configuration described below.

Two things to know about these figures:

- **fmax depends on the placement nextpnr happens to find.** The same
  design, placed with other seeds, gave the figures in the table under
  "Other configurations". Treat the margin as "comfortably above 27 MHz",
  not as a number.
- **`-nowidelut` matters.** Without it yosys builds wide functions from
  LUT4s joined by the fabric's multiplexers (MUX2_LUT5 to 8). On this
  design that used 7,021 LUT sites (81%) and reached 25.8 and 26.5 MHz on
  two seeds: it did not meet timing. With it: 6,162 sites and 33.8 to 38.5
  MHz.

### Other configurations

One place-and-route run each (`scripts/synth.py --param NAME=VALUE`, or
`--seed N`), to inform the decisions that were waiting for real figures.
The first row is the build.

| Configuration | LUT sites | Flip-flops | fmax | |
|---|---|---|---|---|
| the build (seed 1) | 6,168 (71.4%) | 1,487 | 31.17 MHz | the build before it, without the disk's size register, had 6,145 sites and 38.14 MHz. The rows below were measured on the version of the fifth run, which had 6,162 sites and 38.49 MHz on seed 1. Changes since then that leave the logic as it was (reset registers, unused video ports, the memory's place in the hierarchy) moved the size by up to 24 sites and fmax between 34.26 and 40.47 MHz: the same kind of variation as between seeds |
| the same, seed 2 | 6,162 | 1,487 | 36.00 MHz | |
| the same, seed 3 | 6,162 | 1,487 | 36.42 MHz | an earlier run of the same design with nextpnr's default seed: 33.78 MHz |
| without C (`RVC=0`) | 5,956 (68.9%) | 1,469 | 35.62 MHz | the C extension costs 206 LUT sites: kept |
| without branch prediction (`BPRED=0`) | 6,084 (70.4%) | 1,486 | 35.07 MHz | prediction costs 78 LUT sites: kept |
| single-cycle multiplier (`MUL_FAST=1`) | 5,952 (68.9%) | 1,485 | 32.07 MHz | yosys puts the multiply into one of the device's five 36 x 36 DSP blocks, and the design gets *smaller* by 210 LUT sites. Not the build yet: see below |
| four PMP entries (`PMP_ENTRIES=4`) | 7,205 (83.4%) | 1,669 | 23.71 MHz | does not meet timing and leaves less than 15% spare. PMP costs 1,043 LUT sites as it is |

What follows from them:

- **C stays on, prediction stays on.** Both are cheap.
- **The single-cycle multiplier is the obvious next step** (CoreMark 2.885
  instead of 2.541 iterations/s per MHz in simulation, and fewer LUTs), but
  it is not switched on in this first build: it adds a DSP block, a kind of
  cell that nothing here has simulated after synthesis (yosys has no model
  of it either) and whose timing rests on nextpnr's figures alone. First
  the plain build should be seen working on a board.
- **PMP does not fit as it is.** That matters for the operating system
  (stretch goal S0), which wants user mode and PMP: the PMP check will need
  the changes listed in `docs/ARCHITECTURE.md` ("Decisions to revisit")
  before it can go on the board.
- **The critical path** is the same on all three seeds
  (`build/fpga/report.json`): in the execute stage, from the forwarding
  comparison through the branch decision and the flush into the fetch
  unit's restart logic, 26 to 28 ns of the 37 ns cycle. This is the
  "redirect path" of `docs/ARCHITECTURE.md`; it does not need registering
  at 27 MHz. The two speed-ups postponed from M7, forwarding load data into
  the execute stage and dynamic branch prediction, would both lengthen
  paths that end where this one does. With 9 ns of slack they may fit, but
  neither is built: the first build that goes onto a board should be the
  one that has been simulated most, and M10 needs LUTs and block RAM for
  video first.

## Video

A second design, `fpga/tangnano9k/tn9k_video_top.v` with
`tn9k_video.cst`, is the one above plus a picture on the HDMI connector:
the SoC's framebuffer (`docs/SOC.md`, "Video"; 160 x 120 pixels of sixteen
colours) shown four times enlarged in 720x480p at 59.94 Hz, sent as DVI.
`make synth` builds both designs; this one goes to `build/fpga-video/`.
**It has not been on a board either.**

| | Used | Available | |
|---|---|---|---|
| LUT sites | 6,751 | 8,640 | 78.1%; 21.9% spare (needed: 15%) |
| Flip-flops | 1,670 | 6,480 | |
| Block RAMs | 23 | 26 | 16 RAM, 2 boot ROM, 5 framebuffer |
| fmax | 33.37 MHz (45.79 and 36.68 in the two builds before) | 27 MHz needed | the pixel clock, which is also the processor's |

How it works, and why it is built this way:

- **The mode is chosen for the oscillator.** 720x480p has a pixel clock of
  exactly 27 MHz, the board's oscillator, so the SoC keeps the clock
  frequency it was built and timed for, and the UART divider is unchanged.
  It is a standard mode of CEA-861 (number 2 or 3, "480p"); the timing is
  the one in the Linux kernel's table of those modes. The more familiar
  640x480 at 60 Hz needs 25.175 MHz, which the oscillator cannot give
  without a PLL in the processor's clock.
- **Clocks.** DVI sends ten bits per pixel per wire pair. The PLL (`rPLL`)
  makes 135 MHz from the 27 MHz; the serialisers (`OSER10`) send a bit on
  each edge of it; a divider (`CLKDIV`, by 5) makes the pixel clock back
  from the 135 MHz so that the two are in step, and **the whole SoC runs
  on that divided clock**, not on the oscillator directly. The reset is
  held until the PLL reports lock. PLL settings are from Apicula's
  `gowin_pll` for this device (27 MHz x 5, VCO at 540 MHz).
- **The signal.** `fpga/tangnano9k/tmds_encoder.v` is the encoder of the
  DVI 1.0 specification, one per colour; blue's channel carries the sync
  bits between pixels. A fourth serialiser sends the clock pattern, so that
  the clock pair leaves the chip the same way as the data. The outputs are
  `ELVDS_OBUF` on the pins of Sipeed's HDMI example, with the I/O type
  `LVDS25E` that Apicula's own DVI example for this board uses. It is plain
  DVI: no audio, no HDMI info frames.
- **Memory.** The framebuffer is one memory of 19,200 x 4 bits with one
  pixel per word address, so that it needs a single write enable; yosys
  builds it from 5 true dual-port blocks of 4,096 x 4, never disabled, the
  processor's port in "no change" mode: the same rules as the RAM (see
  "Block RAM"), and `make synth` checks them. The palette is 16 x 12 bits
  of LUT RAM.
- **Vendor cells** are only in `tn9k_video_top.v`: `rPLL`, `CLKDIV`, four
  `OSER10`, four `ELVDS_OBUF`. Nothing under `rtl/` or `soc/` has any.

To see the demo on a monitor (after "First power-on" has worked with the
plain design, which has fewer things that can go wrong):

```
make synth                                          # both designs
openFPGALoader -b tangnano9k -m build/fpga-video/tn9k.fs
SW_CFLAGS=-DDEMO_FOREVER scripts/upload.py PORT demo
```

Expected: `boot` on the serial port as before and LED 0 lit; the monitor
shows a 720x480 signal, with random colours or black until a program sets
the palette (the framebuffer and palette are not cleared); after the
upload, a Mandelbrot set drawn line by line, sixteen pictures zooming in,
then the spinning cube, then the same again; one round takes about 50
seconds (`make demo` counts 1.3 thousand million clock cycles for it, and
the board does 27 million a second). `scripts/upload.py PORT fbtest` shows a
test pattern with a frame of one colour around the edge of the picture,
then the same in other colours with a diagonal line. Without
`-DDEMO_FOREVER` the demo runs once and the bootloader does not come back
until reset.

What simulation has shown about it (`make check`):

- `make video-test`: `sw/fbtest` on the SoC, with the video signals
  recorded as a monitor would see them; every sync edge of two frames is
  where 720x480p puts it and every one of the 345,600 pixels is what a
  separate model of the test picture says, on Verilator; on both
  simulators in a tiny mode, with identical recordings.
- `make demo-quick`, `make demo`: the demo's pictures, recorded the same
  way, equal the same C source compiled and run on the host.
- `make board-test`: the board design with HDMI as RTL. The testbench
  (`tb/tb_vboard.v`) loads `sw/fbtest` through the bootloader and has a DVI
  receiver on the four wire pairs (`tb/tmds_monitor.v`): it finds the word
  boundary from the signal, decodes with the specification's decode rule,
  and the same two frames must come out, with the same timing. It also
  requires each pair to be differential, the clock pair to be five bits
  high and five low in a fixed position, the three channels to agree on
  where the picture is, and each channel to stay DC balanced.
- `make board-gate`: the same on the netlist after synthesis.
- Bugs injected into the framebuffer, the timing, the encoder and the top
  level are each caught (`tests/mutants.txt`, `video_*`; PROGRESS.md,
  2026-12-07).

What it has not shown, in the order I would suspect them on a board:

1. **The PLL, the divider and the serialisers are simulated with this
   project's own models** (`tb/gowin_video_sim.v`), which say what the
   design needs of them, not what the silicon does. Whether the PLL locks
   with these settings, whether `CLKDIV`'s output is usable as the clock of
   the whole SoC (nextpnr reports one clock, `clk_pix`, and times the
   design on it), and the serialiser's reset and latency are untested. Apicula's DVI example for this board uses the same cells in
   the same arrangement, except that its logic is far smaller.
2. **If the PLL does not lock, nothing runs**: not even the bootloader,
   because the SoC's clock comes from it. The plain design
   (`build/fpga/tn9k.fs`) has no PLL and tells the two cases apart.
3. **nextpnr does not time the 135 MHz clock.** It drives only the four
   serialisers; the hand-over from the pixel clock to it happens inside
   them.
4. **The electrical side**: the outputs are the FPGA's emulated LVDS
   (`LVDS25E`), as in Apicula's example for this board. Whether a given
   monitor accepts the levels, or the mode, only a monitor can say.
   If it shows "no signal" while `boot` appears on the serial port, the
   digital side is alive and this is where to look; a different monitor or
   a television is the first experiment.
5. **4-bit-wide dual-port block RAM**, like the 2-bit-wide RAM, is a width
   Apicula's hardware tests do not cover for this cell type.

## Block RAM

The open-source Gowin tools do not handle every block RAM configuration
correctly on this device, and without a board nothing here could be tried
on hardware. So the memories are written to land in configurations that
the Apicula project's own hardware tests report as working on a Tang Nano
9K, and to stay away from what they report as broken. The source is
YosysHQ/apicula at commit b392773 (2026-12-01): `examples/Makefile`
(`HIL_BROKEN_tangnano9k`), `examples/hil.v` and `doc/agent/bsram.md`.

| Reported there | What this design does |
|---|---|
| Byte enables do not work (tests `bsram-sp`, `bsram-dp16`, `bsram-sdp` are in the broken list for this board, "byte enables, #652") | RAM is four separate memories, one per byte lane, each with a single write enable (`soc/soc_ram.v`). No block RAM byte enable is used |
| Block RAMs narrower than 16 bits do not hold their output while their clock enable is low (dual-port ones are worked around by nextpnr) | Nothing is ever disabled: both RAM ports and the ROM read in every cycle, and the clock enables are tied high. The core takes read data only in the cycle after its request, which was already its bus rule |
| 32- and 36-bit ROMs can read part of word 0 wrongly | The boot ROM is two memories of 16-bit words (`soc/soc_bootrom.v`) |
| True dual-port blocks of 8 and 9 bits pass in every read and write mode tried (test `bsram-dp`) | RAM is true dual-port: the instruction bus reads on one port, the data bus reads and writes on the other |

What synthesis makes of it, and `make synth` checks on every run:

- RAM: 16 `DPB` cells, each 8,192 x 2 bits (yosys prefers four deep, narrow
  blocks per lane to four 2,048 x 8 blocks and a multiplexer). No output
  register. The data port is in "no change" write mode: a lane that is
  being written keeps its previous read data, which is also how
  `soc_ram.v` behaves in simulation.
- Boot ROM: 2 `SPX9` cells in 18-bit mode, never written.
- All clock enables tied high.

Three things about this that are **not** covered by the reports above and
are therefore open until a board says otherwise:

1. The reports are for widths 8 and 9 on dual-port blocks; this design's
   are 2 bits wide. (Width 2 is tested there on the simple dual-port type
   only.)
2. The ROM is a single-port RAM cell that is never written, 18 bits wide.
   The tests of read-only 16- and 18-bit blocks pass there, but on the
   `pROM` cell type; the 18-bit single-port test that fails does so on
   byte-enabled writes, which a ROM does not do.
3. If the instruction port reads a word in the very cycle in which the data
   port writes it, the read data is undefined on the FPGA. `soc_ram.v`
   declares that (`no_rw_check`; without it yosys builds every lane twice,
   32 blocks, which does not fit), and in simulation such a read returns
   the complement of the old data so that anything depending on it would
   fail. A program can only be affected if it executes an instruction in
   the same cycle in which it stores to it, which the architecture does not
   allow without a `FENCE.I` in between; the bootloader writes RAM while
   executing from ROM.

If RAM misbehaves on the board, the fallback designs below are the next
thing to try.

## Fallbacks

Three variants of the plain design for a board on which it does not work,
each built, simulated as RTL and as netlist, and shipped as a bitstream in
`january/bitstreams/` (`fpga/tangnano9k/tn9k_fallbacks.v`;
`scripts/synth.py --design banks|lut|slow`; `january/START_HERE.md` says
when to try which). Same pins, same bootloader, same `scripts/upload.py`.

| Design | What is different | Size and speed | Runs |
|---|---|---|---|
| `tn9k_banks` | RAM as blocks of 2,048 x 8 bits instead of 8,192 x 2: each byte lane is split into four banks, each a memory of its own (`soc/soc_ram_banks.v`), which yosys builds as 16 dual-port blocks of the 9-bit-wide type. 8 and 9 bits are the widths Apicula's hardware tests cover for dual-port blocks | 6,372 LUT sites (73.8%), 1,491 flip-flops, 18 block RAMs, fmax 30.07 MHz | everything the plain design runs |
| `tn9k_lut` | no block RAM at all: 512 bytes of RAM in LUT RAM (`soc/soc_ram_lut.v`; the FPGA has 270 LUT RAM cells, this uses 128 and the processor's registers 32) and the boot ROM in LUTs (`soc/soc_bootrom_logic.v`). Its bootloader is built for 512 bytes | 7,866 LUT sites (91.0%), 2,350 flip-flops, no block RAM, 160 of the 270 LUT RAM cells, fmax 32.41 MHz | programs up to 512 bytes: `sw/tiny` |
| `tn9k_slow` | the plain design on half the clock: a flip-flop divides the oscillator to 13.5 MHz, the UART divider is halved | 6,182 LUT sites (71.6%), 1,488 flip-flops, 18 block RAMs, fmax 31.32 MHz for a clock of 13.5 MHz | everything, at half speed |

What they are for: `tn9k_banks` if step 3 of the ladder reports RAM
failures (a different, better tested block RAM shape); `tn9k_lut` if block
RAM fails in every shape or its initial contents do not arrive (the
processor then still runs, which separates "the processor is broken" from
"the memory is broken"); `tn9k_slow` if the plain design behaves erratically
(timing: nextpnr's report is the only evidence that 27 MHz is met).

The 15% of spare LUT sites that `make synth` demands of the two main
designs is not demanded of the fallbacks: they only have to fit and meet
timing. In `tn9k_slow` the divided clock comes from a flip-flop, not from a
clock primitive; nextpnr reports and times both clocks.

## Building

```
scripts/setup.sh      # installs the tools, including yosys, nextpnr and gowin_pack from PyPI into build/fpga-venv
make synth            # about nine minutes; writes build/fpga/tn9k.fs and build/fpga-video/tn9k.fs and prints the reports
```

`make synth` runs `scripts/synth.py`: it assembles the bootloader into the
ROM's contents, synthesizes with yosys, places and routes with
nextpnr-himbaechel for `GW1NR-LV9QN88PC6/I5` (family `GW1N-9C`), and packs
the bitstream with Apicula's `gowin_pack`. Logs are in `build/fpga/`.

## First power-on

You need [openFPGALoader](https://github.com/trabucayre/openFPGALoader)
(`brew install openfpgaloader`, or `apt install openfpgaloader`) and the
board on USB.

1. **Load the bitstream into the FPGA** (lost at power-off, nothing is
   overwritten):

   ```
   openFPGALoader -b tangnano9k -m build/fpga/tn9k.fs
   ```

   LED 0 should light: the bootloader sets it while it waits. (If instead
   five LEDs light and one is dark, the LED polarity is the other way round
   than Sipeed's example suggests; see "Where the board facts come from".)

2. **Find the serial port.** The board's USB bridge provides JTAG and a
   UART; the UART usually appears as the second of two devices, for example
   `/dev/ttyUSB1` on Linux or `/dev/cu.usbserial-<something>1` on macOS.
   (Which of the two it is has not been checked; try the other if nothing
   answers.) With any terminal program at 115200 baud, 8N1, pressing the
   reset button prints `boot`.

3. **Load Hello World:**

   ```
   scripts/upload.py /dev/ttyUSB1 hello
   ```

   This compiles `sw/hello` for the board, sends it to the bootloader,
   and prints what the program sends back. Expected: the text in
   `sw/hello/expected.txt`, except that the line `leds = 2a, buttons = 2`
   reads `buttons = 3` unless you hold the user button down, and LEDs 0,
   2 and 4 lit at the end (`0x15`).

4. Other programs: `scripts/upload.py PORT echo` (type lines, it answers),
   `dhrystone`, `coremark`, `strtest`, or `--bin FILE` for your own binary
   linked at `0x8000_0000` (use `sw/common/link.ld` with
   `--defsym=__ram_size=32768`). To load another program, press the reset
   button first. A reportable CoreMark score needs the benchmark's
   iteration count raised so that it runs at least ten seconds; that has
   not been set up.

5. **To keep the design across power cycles**, write it to the board's
   flash instead: `openFPGALoader -b tangnano9k -f build/fpga/tn9k.fs`.
   This replaces whatever the board was shipped with. (openFPGALoader's
   board table lists flash as supported for this board; its Gowin page
   does not name the board under `-f`. Not tried.)

If step 1 shows nothing at all, or step 2 prints nothing, go to
`january/START_HERE.md`: its first three steps are designs without a
processor that tell a board, pin or tool problem from a design problem.

## If nothing works

`make blinky` builds a second bitstream, `build/fpga-blinky/blinky.fs`,
from `fpga/tangnano9k/tn9k_blinky.v`: no processor, no block RAM, 125 LUTs,
the same pins. Load it the same way (`openFPGALoader -b tangnano9k -m
build/fpga-blinky/blinky.fs`). It should show:

- LED 0 blinking, about once every 1.2 s (0.6 s on, 0.6 s off);
- LED 1 lit while the reset button is held, LED 2 while the user button is;
- the letter `U` about six times a second on the serial port (115200 8N1);
- LED 3 changing each time you type a character into the terminal.

If the blinky works and the processor design does not, the fault is in the
design or in how the tools build its block RAM, and "Block RAM" above lists
the suspects. If the blinky does not work either, it is the tools, the pin
file or the loading. If LEDs are lit where they should be dark, the LED
polarity is inverted. Any of these is worth a note in the repository; the
agent can act on it.

## The bootloader

`sw/boot/boot.S`, in the boot ROM. After reset it prints `boot`, lights LED
0 and waits for a frame: the four bytes `RV32`, the program's length (32
bits, low byte first), the program, and the sum of its bytes (32 bits). It
stores the program from `0x8000_0000`, answers with one letter and a
newline, and on `K` jumps to the program with all LEDs off:

| Answer | Meaning |
|---|---|
| `K` | loaded and started |
| `S` | length zero, or more than the RAM holds |
| `C` | the sum does not match |
| `T` | no byte for about 0.4 s in the middle of a frame |

After `S`, `C` and `T` it waits for the next frame; bytes in front of
`RV32` are ignored. LEDs 0 and 1 are lit while a program arrives. The ROM
can be executed but not read as data, and the loader uses no RAM of its
own, so a program gets all 32 KiB.

## What is proven and what is not

Proven in simulation, by `make check`:

- **The RTL of the board design boots and loads programs over its UART**
  (`make board-test`). The testbench (`tb/tb_board.v`) touches only the
  pins: clock, buttons, the two serial lines at the real 234 clock cycles
  per bit, and the LEDs. It sends noise, a frame with a wrong sum, one of
  length zero, one too long, one that stops in the middle, and then a good
  one; presses the reset button; and loads `sw/hello`, whose output and
  LEDs must be exactly as expected. On Verilator; Icarus runs a short
  version (one small program), with the same cycle count.
- **The synthesized netlist does the same** (`make board-gate`): the
  identical test on what yosys wrote (`build/fpga/tn9k_synth.v`: LUTs,
  flip-flops, adders, LUT RAM and block RAMs with the bootloader in their
  initial contents), which is what place and route turns into the
  bitstream. It takes exactly as many clock cycles as the RTL.
- **The design fits and meets timing** according to nextpnr (`make synth`).
- **`scripts/upload.py` talks the bootloader's protocol**: its frames come
  from the same function as the testbench's, and the program is run against
  a stand-in for the board on a pseudo-terminal (`scripts/test_upload.py`).
- **These tests can fail.** Bugs were injected into the boot ROM, the SoC's
  address decoding, the bootloader, the top level and the netlist, and each
  was caught; the list is in `PROGRESS.md`, 2026-12-07.
- **The diagnostic design** (`tn9k_blinky.v`) does what "If nothing works"
  says, checked by `tb/tb_blinky.v` on Icarus (in `make board-test`).

Not proven:

- **Anything after synthesis.** Place and route, the bitstream and the
  FPGA itself are not simulated. The netlist simulation shows that
  synthesis kept the design's behaviour; it cannot show that nextpnr and
  `gowin_pack` built that netlist correctly, or that the timing model is
  right.
- **The block RAM models in the netlist simulation are this project's
  own** (`tb/gowin_bsram_sim.v`), written from Gowin's documentation and
  yosys' mapping: yosys ships none. They have not been compared with
  Gowin's simulation library or with hardware. The points under "Block
  RAM" are exactly the ones a model cannot settle.
- **The board facts** below.

## Where the board facts come from

Nothing here is from memory. Sources: Sipeed's example projects,
<https://github.com/sipeed/TangNano-9K-example> at commit c3b7957, and
`examples/tangnano9k.cst` in YosysHQ/apicula at commit b392773.

| Fact | Source |
|---|---|
| Part GW1NR-LV9QN88PC6/I5, device GW1NR-9C | Sipeed `uart/src/top.cst` header and `uart/uart.gprj` |
| Clock on pin 52 | Sipeed `led/src/9K_LED_project.cst`, `uart/src/top.cst`; Apicula |
| 27 MHz | `CLAUDE.md` (the owner); not stated in the files above |
| LEDs on pins 10, 11, 13, 14, 15, 16 | Sipeed `led/src/9K_LED_project.cst`; Apicula |
| LEDs light when driven low | inferred: Sipeed's `led/src/led.v` rotates a single 0 through `6'b111110`. Not stated anywhere read |
| Buttons on pins 3 and 4, pulled up | Sipeed uses 4 as reset in the LED example and 3 in the UART example; Apicula names 3 `key_i` and 4 `rst_i`. This design: 4 resets, 3 is the user button. Which is printed S1 and which S2 on the board was not found |
| Buttons read low when pressed | inferred from the names `sys_rst_n`, `rst_n` and the pull-ups |
| UART: FPGA transmits on pin 17, receives on 18 | Sipeed `uart/src/top.cst` (`uart_tx` 17, `uart_rx` 18); Apicula (`TXD` 17, `RXD` 18) |
| I/O standards: LEDs and buttons 1.8 V, clock and UART 3.3 V | Apicula `examples/tangnano9k.cst` |
| HDMI data pairs on pins 71/70, 73/72, 75/74, clock pair on 69/68 (positive/negative) | Sipeed `hdmi/src/hdmi.cst`; Apicula `examples/tangnano9k.cst` (section "DVI") |
| HDMI outputs as `ELVDS_OBUF` with I/O type `LVDS25E`, `OSER10` serialisers, `rPLL` and `CLKDIV` by 5 | Apicula `examples/DVI/dvi-example.v`, `dvi_top.v` and `examples/tangnano9k.cst`, the open tools' own DVI example, which its Makefile builds for this board |
| PLL settings for 135 MHz from 27 MHz (`IDIV_SEL` 0, `FBDIV_SEL` 4, `ODIV_SEL` 4) | Apicula's `gowin_pll -d "GW1NR-9 C6/I5" -i 27 -o 135` (version 0.32), which lists that device as tested on this board |
| 720x480p: 27 MHz, 858 x 525 total, sync 736 to 798 and 489 to 495, both negative | Linux `drivers/gpu/drm/drm_edid.c` (master, 2026-12-07), `edid_cea_modes_1`, modes 2 and 3 |
| DVI encoding (control codes, encode and decode rules) | written from the DVI 1.0 specification as remembered, not from a copy of it. What checks it: the testbench's receiver (`tb/tmds_monitor.v`) is written separately from the encoder, recovers every pixel of the test pictures, rejects words that are not legal codes, and fails if a channel's surplus of ones or zeros within a line exceeds 16 bits. Apicula's `examples/DVI/tmds_encoder.v` has the same control codes and the same first stage; its second stage chooses differently, and in a one-off comparison (PROGRESS.md, 2026-12-07) its output was not DC balanced, so it could not serve as a reference |
| 8,640 LUTs, 6,480 flip-flops, 26 block RAMs | nextpnr's device database for GW1N-9C, as printed in its report |
| openFPGALoader's board name `tangnano9k`, `-m` for loading into the FPGA | openFPGALoader at commit ea44bb1: `src/board.hpp`, `doc/boards.yml` ("Sipeed Tang Nano 9K", memory OK, flash IF/EF), `doc/vendors/gowin.rst` |
| The USB bridge looks like an FT2232 (two interfaces: JTAG, then UART) | openFPGALoader `src/board.hpp` gives the cable as `ft2232`; that the UART is the second interface is an inference, and the device names in step 2 are the usual ones for such a bridge, not checked |
