# Start here: bringing up the Tang Nano 9K

This directory is for the day the board arrives. It assumes you remember
nothing about the project. Everything in it was built and simulated without
a board: **no file here has ever been loaded into an FPGA.** So expect
something not to work, go up the ladder one step at a time, and stop at the
first step that fails: the step before it passed, and that says where to
look.

You do not need the FPGA tools or a RISC-V compiler for any of this. The
bitstreams are in `january/bitstreams/` and the programs in
`january/programs/`, prebuilt; `MANIFEST.txt` in each says what they were
built from.

What is in the kit (`PROGRESS.md` has the detail):

| Part | State |
|---|---|
| Steps 1 to 6 of the ladder, with bitstreams | here |
| Prebuilt programs for steps 4 and 5, and the monitor (something to show) | here |
| Three fallbacks for step 4: RAM in other block RAMs, no block RAM at all, half the clock | here, see "If step 4 fails" |
| The operating system and Linux | not on the board: they need supervisor mode and far more memory than the board's block RAM (see "Something to show someone") |

## What you need

- The Sipeed Tang Nano 9K and a USB-C cable that carries data.
- A Mac (Linux works the same way; the commands say where it differs).
- For step 5: an HDMI cable and a monitor or television.
- Two programs:

  ```
  brew install openfpgaloader python3
  ```

  `openFPGALoader` loads a bitstream into the FPGA over USB. `python3` runs
  `scripts/upload.py`, which sends a program to the board over its serial
  port; it uses nothing outside Python's standard library.

- This repository, cloned into a path without spaces:

  ```
  git clone https://github.com/rapidonot/rv32-cpu && cd rv32-cpu
  ```

Every command below is run from the repository's top directory.

## Two things to know first

**Loading is harmless.** `openFPGALoader -b tangnano9k -m FILE` puts a design
into the FPGA's memory. It is gone at power-off, and whatever the board was
shipped with (in its flash) is untouched and comes back when you unplug and
replug. Nothing in this ladder writes the flash.

**The serial port.** The board's USB bridge shows up as two serial devices;
the UART is usually the second:

```
ls /dev/cu.usbserial*          # macOS; on Linux: ls /dev/ttyUSB*
```

Below, `PORT` stands for that device (for example
`/dev/cu.usbserial-1234561`). If nothing answers on one, try the other:
which of the two it is has not been checked on a real board. To watch a
port:

```
screen PORT 115200             # leave with Ctrl-A then K, then y
```

Only one program can have the port open. Leave `screen` before you run
`scripts/upload.py`.

## The ladder

### Step 1: one LED blinks

```
openFPGALoader -b tangnano9k -m january/bitstreams/step1_blink.fs
```

**You should see:** one of the six LEDs blinking, on for 0.6 s and off for
0.6 s. The other five stay dark.

The design is a 25-bit counter and nothing else (`january/src/step1_blink.v`).

| If | Likely cause, and where to look |
|---|---|
| `openFPGALoader` cannot find the board | Cable without data lines; board not powered. `openFPGALoader --scan-usb` lists what it sees. The board name `tangnano9k` is from openFPGALoader's own board list |
| It reports an error while loading | Note the message. The bitstream is for part `GW1NR-LV9QN88PC6/I5` (family `GW1N-9C`); check the marking on the chip. If the board is a different revision, `scripts/synth.py` has `DEVICE` and `FAMILY` |
| It loads, no LED does anything | Clock pin or LED pins wrong, or the bitstream is not what the tools think. `fpga/tangnano9k/tn9k.cst` has the pins (clock 52, LEDs 10 11 13 14 15 16) and `docs/FPGA.md`, "Where the board facts come from", where each was copied from. Compare with the board's schematic |
| Five LEDs lit, one blinking dark | The LEDs light on a 1, not on a 0 as Sipeed's example suggests. Harmless; every LED description in this file is then inverted. Fix: remove the inversion of `led_n` in the top-level files |
| It blinks, but much faster or slower | The oscillator is not 27 MHz. The UART steps will then fail too; the divider is `DIV` (clock cycles per bit) in the step sources and `UART_DIV` in `fpga/tangnano9k/tn9k_top.v` |
| A different LED blinks than you expected | The order of the LED pins. Cosmetic |

### Step 2: the serial port, both ways

```
openFPGALoader -b tangnano9k -m january/bitstreams/step2_uart.fs
screen PORT 115200
```

**You should see:** the line `step2 uart: type something` about every 2.5
seconds, until you type. Then every key you press appears (the board sends
it back), and a second LED changes with each key. The first LED blinks as
in step 1.

| If | Likely cause, and where to look |
|---|---|
| Nothing appears | Wrong one of the two serial devices: try the other. Then: the board's transmit pin (17 in `tn9k.cst`, named `uart_tx`: the FPGA sends on it) |
| Garbage appears | Bit rate. The design sends at 27 MHz / 234 = 115,385 baud; if step 1 blinked at the right pace the clock is fine and the terminal's setting is the suspect |
| The line appears but typing shows nothing and the second LED never changes | The receive pin (18, `uart_rx`), or the terminal is not sending (flow control should be off) |
| Typed characters appear twice | The terminal has local echo on. Not a fault |

### Step 3: block RAM

```
openFPGALoader -b tangnano9k -m january/bitstreams/step3_bram.fs
screen PORT 115200
```

**You should see:** about three lines a second, all like this, with the
number after `step3` counting up:

```
step3 0000 RAM=ok   p=- a=0000 g=00000000 w=00000000 FB=ok   p=- a=0000 g=0 w=0 ROM=ok   g=eb0807b7 w=eb0807b7
```

and three LEDs lit steadily next to one that changes about once a second.
(The two numbers after `ROM=ok` are the sum of the ROM's contents as read
and as expected; they are equal, and may differ from the ones printed here
if the bootloader has changed since this was written. `MANIFEST.txt` does
not record them; any pair that is equal is right.)

This is the step most likely to fail. The design has no processor: a state
machine writes patterns into the processor design's own memories and reads
them back, over and over (`january/src/step3_bram.v`; its header describes
the passes). `RAM` is the 32 KiB main memory (16 block RAMs, 2 bits wide),
`FB` the framebuffer (5 block RAMs, 4 bits wide), `ROM` the boot ROM (2
block RAMs with fixed contents).

A failure looks like `RAM=FAIL p=D a=0123 g=... w=...`: `p` is the phase
(below), `a` the address of the first wrong word in this pass, `g` what was
read and `w` what should have been. A sixth LED lights and stays lit once
anything has failed.

| `p` | What went wrong | Points to |
|---|---|---|
| `B` | a word written whole reads back wrong on the port that wrote it | the block RAM's basic write or read; compare `g` and `w` bit by bit: a pattern in the wrong bits (always the same two? every second word?) says whether it is width, address or data wiring |
| `b` | right on the writing port, wrong on the other port | the second port of the dual-port block: the processor fetches instructions through it |
| `D`, `d` | after writing a single byte lane: that lane did not change, or another one did | write enables. The design avoids the block RAM's own byte enables because the open tools are reported to get them wrong on this chip; this is the check that the workaround holds |
| `F`, `f` | the same as `B`, `b` for the framebuffer | the 4-bit-wide blocks |
| `ROM=FAIL` | the sum of the ROM is wrong | initial contents from the bitstream, or the 18-bit-wide block. `g` = 00000000 means it reads as empty |

`docs/FPGA.md`, "Block RAM", lists what is known to be shaky about block
RAM with these tools on this chip, and what the design does about each
point. Whatever fails here, go on to "If step 4 fails": the fallbacks there
exist for exactly these cases (`RAM` fails: `fallback_banks`, then
`fallback_lut`; `ROM` fails: `fallback_lut`, whose ROM is built from LUTs).

### Step 4: the processor

```
openFPGALoader -b tangnano9k -m january/bitstreams/step4_soc.fs
screen PORT 115200
```

**You should see:** one LED lit. Press the reset button (one of the two
buttons; the other does nothing here): the word `boot` appears each time.
That is the bootloader in the boot ROM, run by the processor, waiting for a
program.

Leave `screen` (Ctrl-A, K, y), then:

```
scripts/upload.py PORT --bin january/programs/hello.bin
```

**You should see** the text of `sw/hello/expected.txt`, except that the line
`leds = 2a, buttons = 2` reads `buttons = 3` unless you hold the other
button down; three LEDs lit at the end.

Then, pressing reset before each: `january/programs/memtest.bin` (writes
and reads back all 32 KiB of RAM above itself, three ways; it must print
`0 wrong` three times) and `january/programs/echo.bin` (type a line, it
answers; Ctrl-C leaves).

| If | Likely cause, and where to look |
|---|---|
| No LED, no `boot`, but steps 1 to 3 passed | The processor does not get out of reset or does not run. The reset is held until the reset button has read "released" for 2.4 ms: if the button's pin reads pressed all the time, nothing ever starts. Try `btn_rst_n` on the other button pin (3 and 4 in `tn9k.cst`; which is printed S1 and which S2 is not known). Otherwise this is timing or a synthesis problem in the large design that the small ones do not have: note it and see "For the assistant" |
| `boot` appears, the upload says the bootloader does not answer | The receive direction in the big design, or the port was still open in `screen` |
| The upload answers `C` (sum does not match) or `T` (timeout) | Bytes are lost or damaged on the way in. Try again; if it persists, it is the receive path at speed or RAM writes. Step 3 passing makes RAM less likely |
| `K`, then nothing, or garbage, or it stops part way | The program was loaded and started and then went wrong: RAM contents, or the processor. Try `january/programs/tiny.bin` (86 bytes: prints `tiny`, lights three LEDs, waits for one key, ends; it uses no RAM beyond itself). If `tiny` works and `hello` does not, write down exactly where `hello`'s output stops: each of its lines tests one thing (`sw/hello/hello.c`) |

### Something to show someone (after step 4)

The monitor, a small command line with a few programs (`sw/monitor`;
ROADMAP S7). With the step 4 bitstream loaded, press reset, then:

```
scripts/upload.py PORT --bin january/programs/monitor.bin --no-terminal
screen PORT 115200
```

(`screen` rather than `upload.py`'s own terminal, which echoes what you
type itself and sends whole lines.) Press Enter: the prompt `> ` appears
(the greeting went out before `screen` was open). Type `help`. Worth showing: `mandel` (the Mandelbrot
set in characters), `life` (a glider gun, 30 generations), `primes 100`,
`hanoi 4`, `cycles primes 20000` (how many clock cycles and instructions
that took), `leds 2a`, `buttons` (hold the user button down and run it
again), `peek 0` (an access fault, reported and survived). `exit` stops
it; reset brings back the bootloader. `sw/monitor/expected.txt` is a
whole session as the simulation of this very design produced it.

What it is not: the operating system of the simulations (processes,
files, a shell with pipes, paging, Lua) and Linux need far more memory
than the board's 32 KiB and supervisor mode, which the board build leaves
out; none of that runs on this board. The monitor is one program in
machine mode. To have it start by itself, with no upload, use the
step 6 bitstream below.

| If | Likely cause, and where to look |
|---|---|
| Upload works (`K`), Enter gives nothing | `screen` opened on the wrong port, or the program stopped: try `tiny.bin` and `hello.bin` as in step 4 |
| Typed characters appear twice, or not at all | The terminal's local echo: the monitor echoes what it receives, so turn local echo off (screen does not echo) |
| Characters lost when pasting several lines | Expected: the UART holds one received byte, and the monitor does not read while it prints an answer. One line at a time is fine, typed or pasted (the simulation sends each line at full speed) |

### Step 6: the demo on its own (after step 4)

The same monitor, built into the bitstream: it starts by itself at power-on
and after the reset button, with nothing to upload. Use this one to show
the board to someone once step 4 and the monitor above have worked.

```
openFPGALoader -b tangnano9k -m january/bitstreams/step6_demo.fs
screen PORT 115200
```

Press the reset button (the same button as in step 4: pin 4, `btn_rst_n`;
whether it is printed S1 or S2 is not known) with `screen` open: the greeting and the
prompt `> ` appear. Then as above (`help`, `mandel`, `life`, ...). Reset
copies the monitor from the ROM again and it greets again. There is no
bootloader in this design: it cannot load other programs; for those, go
back to the step 4 bitstream.

The design is step 4's SoC (`fpga/tangnano9k/tn9k_demo.v`) with a
different ROM: 16 KiB of ROM holding a program that writes the monitor into
the RAM and jumps to it (`scripts/build_romload.py`), and 16 KiB of RAM
instead of 32. Its size and timing are in `bitstreams/MANIFEST.txt`.

| If | Likely cause, and where to look |
|---|---|
| Nothing on the serial port, step 4 and the uploaded monitor worked | The ROM: this is the only design whose boot ROM is a single-port block RAM (`SP`, 8 of them) holding 16 KiB of initial contents; step 4's ROM is `SPX9`. `tb/gowin_bsram_sim.v` has the model it was simulated with. The LEDs: the monitor lights LED 0 as it starts, before its greeting; LED 0 lit and no text points to the UART, no LED at all to the ROM or the clock |
| The greeting, then garbage or a stop | The RAM is half step 4's and built as 8 blocks of 4 bits; try the fallbacks to tell RAM from timing |

### If step 4 fails: three fallbacks

Each is the step 4 design with one thing changed, loaded and used the same
way (`boot` on reset, then `scripts/upload.py`). They are built and
simulated like the design itself; `docs/FPGA.md`, "Fallbacks", describes
them.

| Try | When | Command | What it tells you |
|---|---|---|---|
| `fallback_banks.fs` | step 3 reported `RAM=FAIL`, or step 4 prints `boot` but programs fail | `openFPGALoader -b tangnano9k -m january/bitstreams/fallback_banks.fs`, then `hello.bin` and `memtest.bin` as in step 4 | The RAM is built from blocks 8 bits wide instead of 2, the shape the tools' own hardware tests cover. If this works and step 4 does not, 2-bit-wide dual-port block RAM is broken with these tools, and this design is simply the one to use from now on (the HDMI design would need the same change: parameter `RAM_KIND` of `rv32_soc`) |
| `fallback_lut.fs` | step 3 reported `ROM=FAIL`, or nothing with block RAM works | `openFPGALoader -b tangnano9k -m january/bitstreams/fallback_lut.fs`, then `scripts/upload.py PORT --bin january/programs/tiny.bin` | No block RAM anywhere: 512 bytes of RAM and the boot ROM are made of LUTs. `boot` on reset means the processor and the ROM contents are fine; `tiny` printing `tiny` (it then waits for one key and ends) means loading and running work. Only `tiny.bin` fits (the others answer `S`: too long). If this works and nothing else does, the processor is sound and the problem is block RAM |
| `fallback_slow.fs` | step 4 works sometimes, or stops at different places | `openFPGALoader -b tangnano9k -m january/bitstreams/fallback_slow.fs`, then `hello.bin` | The same design at 13.5 MHz. If this is reliable and step 4 is not, the design does not meet timing at 27 MHz on the real chip, whatever nextpnr reports. Everything takes twice as long; the serial port's bit rate is the same |

If `fallback_lut` shows no `boot` either, the fault is not in memory: reset
(see the first row of step 4's table), or the processor design itself on
this chip. That is the case to hand to the assistant with everything noted
so far.

### Step 5: a picture

Only after step 4 works. Connect the monitor.

```
openFPGALoader -b tangnano9k -m january/bitstreams/step5_video.fs
scripts/upload.py PORT --bin january/programs/fbtest.bin
```

**You should see:** on the serial port the same `boot` as in step 4. On the
monitor a 720 x 480 picture: black, or random coloured blocks, until the
program has run; then a pattern of small coloured squares with a border of
one colour around it and black bars left and right; a moment later the same
in other colours with a diagonal line. The program prints `read back: 0
wrong`, `faults: 5` and `done` among other lines (`sw/fbtest/expected.txt`).

Then press reset and:

```
scripts/upload.py PORT --bin january/programs/demo.bin
```

**You should see:** a Mandelbrot set drawn line by line, sixteen pictures
zooming in, then a spinning shaded cube, then the same again, until reset.
One round takes about 50 seconds (1.3 thousand million clock cycles in
simulation, at 27 million a second), most of it the Mandelbrot pictures,
which get slower as the zoom goes deeper. `docs/demo.gif` shows what it looks like in
simulation.

| If | Likely cause, and where to look |
|---|---|
| No `boot` at all, although step 4 worked | The PLL. In this design the processor's clock comes from the PLL (27 MHz to 135 MHz, divided by 5 again): if it does not lock, nothing runs. `docs/FPGA.md`, "Video", point 1 and 2 |
| `boot` and the program's text are fine, the monitor says "no signal" | The digital side is alive; the HDMI output is not accepted. Try another monitor or a television first (the mode is 720x480p at 60 Hz, "480p"). Then: the HDMI pins and their I/O type in `fpga/tangnano9k/tn9k_video.cst`, the serialisers. `docs/FPGA.md`, "Video", points 3 and 4 |
| A picture, but colours wrong | Red and blue channels swapped (data pairs 0 and 2), or the palette: `fbtest`'s border is colour 15 = red 15, green 0, blue 10 (pink) in the first picture |
| A picture that rolls, tears or is cut off at an edge | Sync timing as the monitor understands it; note what it reports as the input mode |
| Sparkling pixels | Timing of the serialisers or of the framebuffer read at speed |
| `read back:` reports wrong pixels | The framebuffer's block RAM on the processor's port (step 3's `FB` test covers the same blocks without the processor) |

## Write down what happened

Whatever happens, put a file `BOARD_NOTES.md` in the repository's top
directory: for each step, what you saw, and for a failure the exact output.
The scheduled agent reads the repository and can act on it; so can an
assistant you work with directly.

---

## For the assistant

You are helping someone bring this design up on real hardware for the first
time. This section is what you need to reason about it.

### What the project is

A RISC-V processor (RV32IMAC, machine mode, five-stage pipeline) written
from scratch in Verilog, with a small system on chip around it, built
without access to hardware by an unattended agent between 2026-12-05 and
2026-12-22. `README.md` has the status, `PROGRESS.md` the history, newest
first.

Since 2026-12-07 the processor's sources also contain supervisor and user
modes and Sv32 paging, behind the parameter `SUPERVISOR`. It is 0 in every
design of this kit: the bitstreams here are the machine-mode processor,
and the logic for the rest is not built into them (the plain design has
the same number of flip-flops as before the change, 1,487). A board fault
is not to be looked for there.

| Where | What |
|---|---|
| `rtl/` | the processor. `docs/ARCHITECTURE.md` |
| `soc/` | RAM, boot ROM, UART, timer, GPIO, video. `docs/SOC.md` has the memory map. (The lines between `` `ifdef SOC_GPU `` and `` `endif `` in two of its files belong to a graphics unit, `gpu/rtl/gpu.v`, that only the simulation testbench compiles in: no board design defines that macro, and nothing of it is in any bitstream) |
| `fpga/tangnano9k/` | the two board designs: `tn9k_top.v` (step 4) and `tn9k_video_top.v` (step 5, with PLL and DVI output), their pin files, `tmds_encoder.v`; `tn9k_fallbacks.v`, the three fallbacks, which are `tn9k_top` with other parameters. `docs/FPGA.md` |
| `january/src/` | the designs of steps 1 to 3 |
| `january/tb/` | their testbenches |
| `january/bitstreams/`, `january/programs/` | prebuilt files with `MANIFEST.txt` |
| `sw/` | programs; `sw/boot/boot.S` is the bootloader |
| `scripts/january.py` | builds and tests this kit |
| `scripts/synth.py` | builds the two board designs |
| `scripts/upload.py` | sends a program to the bootloader |

### How to rebuild a bitstream

`scripts/setup.sh` installs everything (on macOS through Homebrew, the FPGA
tools from PyPI into `build/fpga-venv`): yosys, nextpnr-himbaechel for
Gowin, Apicula's `gowin_pack`. Then:

```
make synth                        # steps 4 and 5: build/fpga/tn9k.fs, build/fpga-video/tn9k.fs
make fallback-synth               # the fallbacks: build/fpga-banks, -lut, -slow /tn9k.fs
python3 scripts/january.py build  # steps 1 to 3: build/january/<step>/<step>.fs
make january                      # all of it, tests included, and refresh january/bitstreams/
```

`scripts/synth.py --param NAME=VALUE` changes a parameter of the top level
for an experiment, `--seed N` the placement seed. The flow is yosys
`synth_gowin -nowidelut`, nextpnr `--device GW1NR-LV9QN88PC6/I5 --vopt
family=GW1N-9C`, `gowin_pack -d GW1N-9C`.

To change a pin: the `.cst` files in `fpga/tangnano9k/`. Steps 1 to 3 take
their pins from `tn9k.cst` too.

### What each step proves

| Step | Adds | So a failure here, with the step before passing, points to |
|---|---|---|
| 1 | bitstream loading, clock, LED pins | tools, part number, pin file |
| 2 | UART pins, bit rate | UART pins, clock frequency |
| 3 | block RAM in the three configurations the SoC uses (2-bit and 4-bit true dual-port, 18-bit single-port with initial contents) | how the open tools build block RAM on this chip |
| 4 | the processor, the bootloader, reset from the button | the large design: timing, synthesis, reset |
| 5 | PLL, clock divider, serialisers, differential outputs, the video mode | the PLL (nothing runs), or the HDMI side (everything runs, no picture) |
| 6 | a ROM of 16 KiB in single-port blocks with initial contents, the monitor without uploading | the ROM's blocks (nothing at all), or the program (a greeting, then trouble) |

The fallbacks are not steps: each changes one thing about step 4 (the shape
of the RAM's blocks; block RAM at all; the clock frequency), so that which
of them works says which of those was the problem.

### What the simulations cover, and what they do not

Covered, by `make check`:

- The processor against a reference model in C, instruction by instruction,
  on the official RISC-V tests, directed tests and random programs; a
  bounded formal proof of RV32I and RV32C (`docs/FORMAL.md`).
- Steps 1 to 3 as RTL, and as the netlists yosys wrote, from their pins,
  with the UART at its real rate (`scripts/january.py test`, `gate`). Step
  3's test was shown to report seven different memory faults (`prove`).
- Steps 4 and 5 as RTL and as netlists: programs loaded through the
  bootloader at the real UART rate; for step 5 a DVI receiver in the
  testbench decodes the HDMI pins and the frames are compared pixel by
  pixel (`make board-test`, `make board-gate`).
- The three fallbacks the same way (`make fallback-test` as RTL, in `make
  check`; `make fallback-gate` as netlists): the full bootloader test with
  `sw/hello` on `banks` and `slow`, `sw/tiny` on `lut`.
- Step 6 as RTL (`make board-demo`, in `make check`) and as its netlist
  (`make fallback-gate`, run by `make january` before the bitstream is
  collected): from power-on, three lines typed at full speed, the reset
  button, then the monitor's whole session, compared with
  `sw/monitor/expected.txt`.

Not covered by anything:

- **Place and route, the bitstream, and the chip.** The netlist simulations
  stop at what yosys produced. nextpnr's timing report is the only evidence
  about speed.
- **The block RAM, PLL, clock divider and serialiser cells are simulated
  with models written for this project** (`tb/gowin_bsram_sim.v`,
  `tb/gowin_video_sim.v`) from Gowin's documentation, because yosys ships
  empty shells for them. They show that the design uses the cells
  consistently with that reading, not that the reading is right.
- **Every fact about the board**: pin numbers were copied from Sipeed's and
  Apicula's published constraint files (never from memory; `docs/FPGA.md`
  has the source of each), but LED polarity, which button is which, and
  which serial device is the UART are inferences.

### Never tried on hardware

All of it. In particular:

1. Any bitstream in this directory.
2. Block RAM in the widths used (2 and 4 bits, dual-port; 18 bits with
   initial contents), built by yosys and Apicula. Apicula's own hardware
   tests on this board cover 8- and 9-bit dual-port blocks and report byte
   enables as broken, which is why the design uses none.
3. The PLL settings (27 MHz x 5 = 135 MHz, VCO 540 MHz), the CLKDIV output
   as the clock of the whole SoC, OSER10, ELVDS_OBUF on the HDMI pins.
4. The 720x480p mode on a monitor.
5. The reset scheme (flip-flops relying on their value at configuration).
6. `scripts/upload.py` against a real serial port (it is tested against a
   stand-in on a pseudo-terminal).
7. Timing at 27 MHz beyond nextpnr's report (28.6 to 38 MHz depending on
   the design and the placement; `bitstreams/MANIFEST.txt` has each).
8. The fallbacks, including the divided clock of `fallback_slow` (a
   flip-flop's output used as a clock) and LUT RAM as yosys builds it
   (which the processor's register file also relies on in every design).
9. Writing the bitstream to flash (`openFPGALoader -f`).
10. Step 6's ROM: single-port blocks (`SP`, 4 bits wide) with initial
    contents, a configuration no other bitstream here uses.
