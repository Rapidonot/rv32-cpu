# The GPU

Roadmap G1. A graphics unit written for this project: it fills and copies
rectangles and draws triangles with a depth buffer, flat or Gouraud
shading and textures, from a list of commands in memory.

**State (fourteenth run): the unit exists, is verified on its own, and is
in the SoC when that is compiled with the macro `SOC_GPU` (the simulation
testbench is; nothing for the board is), where programs on the bare
machine draw with it and one of them measures it against the processor.
The operating system has a driver: programs give the kernel their lists
and it checks and translates them (`docs/OS.md`, "The GPU"). The game
(`lamps -g`) and the demo's cube (`sw/gpudemo`) are drawn with it, each
beside its processor-drawn self ("The demo's cube and the game" below).
It has not been placed and routed.** What is here:

| | |
|---|---|
| `gpu/rtl/gpu.v` | the GPU, 365 lines of Verilog |
| `gpu/rtl/gpu2.v` | GPU v2 (the last two sections): the same with the triangle's set-up and perspective-correct textures in hardware; `scripts/gpu2_same.py` keeps the two in step |
| `gpu/model/gpu_model.c` | the reference model: the definition of what every command draws |
| `gpu/model/gpu_main.c` | runs the model on a memory image, as the testbench runs the RTL |
| `gpu/driver/gpu_cmd.h` | for C programs: builds command lists, including triangle setup |
| `tb/tb_gpu.v` | the testbench for the GPU alone: a memory, a framebuffer, and something that starts lists |
| `scripts/gpu_test.py` | the cases for the GPU alone, the comparison, the pictures, the mutants (`make gpu-test`) |
| `tests/gpu_mutants.txt` | deliberate bugs that those cases must catch (`make gpu-mutants`) |
| `tests/gpu2_mutants.txt`, `sw/gpubench2`, `sw/gpubench3`, `gpu/model/gpu_verts_test.c`, `gpu/model/gpu_persp_test.c` | GPU v2 (the last two sections): its injected bugs, the benchmark with `TRI_VERTS` and with `TRI_PERSP`, the model's set-up against the driver's, the model's perspective against the exact texel |
| `gpu/rtl/gpu_mc.v`, `tests/gpu_mc_mutants.txt` | GPU v2 with 1, 2 or 4 rasterisers on tiles ("GPU v2, several cores on tiles"), and its injected bugs (`make gpu-mc-mutants`) |
| `sw/gputest` | a program that draws with it on the whole SoC |
| `scripts/gpu_soc_test.py` | runs that on the RTL and on the reference model and compares (`make gpu-soc-test`) |
| `sw/gpubench`, `scripts/gpu_bench.py` | one scene by the GPU and by the processor alone, compared and timed (`make gpu-bench`) |
| `os/kernel/gpu.c` | the operating system's driver: the system call `gpu` (`docs/OS.md`, "The GPU") |
| `os/bin/gputest.c`, `os/tests/gfx/gpu.*` | a program that draws through the driver and tries what it must refuse; its session and picture (`make gfx-test`) |
| `sw/gpudemo`, `scripts/gpu_demo.py` | the cube of `sw/demo` by the GPU, by the processor from the same list, and by the demo's own code, compared and timed (`make gpu-demo`) |
| `os/bin/lamps.c` (`-g`), `os/tests/gfx/lamps_gpu.*`, `lamps_all_gpu.*` | the game drawn by the GPU; its sessions, whose pictures must be the processor-drawn game's (`make gfx-test`) |
| `scripts/soc_gpu_inert.py` | checks that the SoC's sources contain nothing of the GPU when `SOC_GPU` is not defined (`make lint`) |

It draws into the framebuffer the SoC already has (`docs/SOC.md`, "Video"):
160 x 120 pixels of four bits, colours through the palette. The GPU knows
nothing of colours, only of the numbers 0 to 15; "shading" is a walk along
a ramp that the program has put in the palette.

## What it is not

- **Triangle setup is the driver's work, not the GPU's.** A triangle
  arrives as a bounding box, three edge functions and four planes (depth,
  shade, u, v), each given as a starting value and two steps. The GPU
  walks the box and adds. The multiplications and divisions that turn
  three corners into those numbers are done by the program
  (`gpu/driver/gpu_cmd.h`), as with the first 3D cards for PCs. That keeps
  multipliers and dividers out of the hardware; it also means the
  processor still does real work for every triangle.
- **Textures are not perspective-correct.** u and v are planes over the
  screen (affine mapping), so a textured surface seen at an angle bends
  along the diagonal of its two triangles (visible in the floor of
  `docs/gpu-cube.png`). Correcting that needs a division per pixel.
- No transform, no clipping (the box is clamped to the screen, which is
  all the clipping a set-up triangle needs; the driver must keep corners
  within 500 pixels of the screen, or the edge functions overflow), no
  blending, no anti-aliasing, no filtering, one texel format.
- **It is simple rather than fast**: one state machine, one pixel at a
  time, one clock cycle for a pixel outside a triangle or of a fill, two
  for a pixel drawn, three with a depth test, more with a texture (each
  texel is a read on the memory bus). "How fast" below has what that
  comes to against the processor.
- It has been through synthesis for cell counts only ("How big"): no
  place and route, no clock frequency.

## Registers

Four words at `0x2004_0000` in the SoC (`docs/SOC.md`, "GPU", which also
says how the GPU shares the RAM and the framebuffer with the processor):

| Offset | Register | |
|---|---|---|
| 0 | `CTRL` | write, its low byte: bit 0 starts the list at `LIST` (ignored while busy, or if bit 1 is also set); bit 1 stops. Read: bit 0 = busy, bit 1 = error, bit 2 = stopped |
| 4 | `LIST` | address of the command list; the two low bits are ignored and read as 0. May be written while busy; the next start uses it |
| 8 | `PC` | read only: address of the next word of the list |
| 12 | `COUNT` | read only: pixels written to the framebuffer since the start |

A start clears the error and stopped bits and `COUNT`. The GPU is busy
until it reads an `END`, meets an error, or is stopped.

**Errors.** The list or a texture is read where there is no memory (`PC`
then stays at a list word that could not be read), or a command's number
is above 4 (`PC` is past that word). The GPU stops with the error bit;
everything drawn before stays drawn, including the pixels of the command
that failed.

**Stop.** For a list that is taking too long or is wrong. Nothing is
promised about the picture afterwards except that only pixels of the
commands so far were touched.

**The depth buffer** is 160 x 120 words of 16 bits inside the GPU, reached
only through commands. Like the framebuffer it holds anything at power-on:
fill it first.

## Commands

A command is a fixed number of 32-bit words. Bits 7:0 of the first are its
number, bits above are flags and small fields; bits not mentioned are
ignored. Coordinates are unsigned 16-bit numbers, x in bits 15:0 and y in
bits 31:16 of a word ("x, y" below).

### 0 `END` (1 word)

The list is done.

### 1 `FILL` (4 words)

| Word | |
|---|---|
| 0 | bit 8: write the colour; bit 9: write the depth |
| 1 | x0, y0: first corner |
| 2 | x1, y1: last corner, inclusive |
| 3 | colour in bits 3:0, depth in bits 31:16 |

The last corner is clamped to the screen. If the first corner is then
right of or below it, nothing happens. Clearing the screen and the depth
buffer is one `FILL` with both bits.

### 2 `COPY` (4 words): framebuffer to framebuffer

| Word | |
|---|---|
| 0 | bit 8: leave out pixels whose colour is the key, bits 19:16 |
| 1 | x, y of the source's first corner |
| 2 | x, y of the destination's first corner |
| 3 | width in bits 9:0, height in bits 25:16 (0 to 1023 each; 0 copies nothing) |

Overlapping rectangles copy correctly: the GPU goes backwards when the
destination comes after the source in reading order. A pixel whose source
or destination is off the screen is left out (coordinates do not wrap).
A huge rectangle that is mostly off the screen still costs a cycle a
pixel: up to a million.

### 3 `BLIT` (4 words): memory to framebuffer

| Word | |
|---|---|
| 0 | bit 8: leave out pixels whose colour is the key, bits 19:16 |
| 1 | address of the picture, any byte address |
| 2 | x, y of the destination's first corner |
| 3 | width and height as for `COPY` |

The picture is one byte a pixel (the low four bits count), row after row
with no padding. Bytes of pixels that fall off the screen are not read.

### 4 `TRI` (26 words)

| Word | |
|---|---|
| 0 | flags, below; bits 19:16: the flat colour; bits 23:20: the texture's key colour |
| 1 | x0, y0: first pixel of the box |
| 2 | x1, y1: last pixel of the box, inclusive (clamped to the screen) |
| 3, 4, 5 | edge 0: value at the first pixel, step to the right, step down |
| 6 to 8, 9 to 11 | edges 1 and 2, the same |
| 12 to 14 | depth, the same three; the depth is bits 31:16 of the value |
| 15 to 17 | shade; the colour number is bits 23:20, its fraction bits 19:16 |
| 18 to 20, 21 to 23 | u and v; the texel's column and row are bits 31:16 |
| 24 | address of the texture, any byte address |
| 25 | bits 3:0: log2 of the texture's width, bits 7:4: log2 of its height |

All values are 32 bits and wrap. Every pixel of the box is visited, left
to right, top to bottom; the values step with it. A pixel is **in the
triangle where none of the three edge values is negative**. For such a
pixel:

1. With `ZTEST` (bit 10): go on only if the depth is less than the depth
   buffer's.
2. The shade's colour number is taken; with `DITHER` (bit 12) it is one
   higher (never above 15) where the fraction is greater than this matrix's
   entry for the pixel, row y mod 4, column x mod 4:

   ```
    0  8  2 10
   12  4 14  6
    3 11  1  9
   15  7 13  5
   ```
3. With `TEX` (bit 9): the texel is read, its column and row wrapped to
   the texture's size (one byte a texel, the low four bits, rows of
   2^width bytes). With `KEY` (bit 13), a texel equal to the key colour
   ends this pixel: nothing is written.
4. The colour: the flat colour; with `GOURAUD` (bit 8) the shade's colour
   number; with `TEX` the texel; with both, texel plus shade, at most 15.
5. The colour is written, and with `ZWRITE` (bit 11) the depth.

Texels are only read for pixels that passed the depth test, so a hidden
part of a texture that is not in memory is not an error.

### What the driver computes (`gpu_tri` in `gpu/driver/gpu_cmd.h`)

Corners in sixteenths of a pixel; pixel (X, Y) has its centre at
(16 X + 8, 16 Y + 8). The corners are ordered so that the area is
positive. For the edge from a to b, the value at a point p is
(bx - ax)(py - ay) - (by - ay)(px - ax), which is positive inside; one is
subtracted unless the edge is a left edge (by < ay) or a horizontal top
edge (by = ay and bx > ax), so that a pixel centre exactly on an edge
shared by two triangles belongs to exactly one of them. The planes come
from the corners' values by the usual formula, divided by the area; half a
unit is added to depth and shade so that the error of stepping (each step
is rounded down, so up to 160 steps' worth of 2^-16) cannot carry a value
below 0 or across a whole number at a corner.

## How it is verified

`make gpu-test` (in `make check`), `scripts/gpu_test.py`:

- **The RTL against the model.** Each case is a memory image and some
  lists to start one after another. After every list the registers, all
  19,200 pixels and all 19,200 depths are written out by the model's
  program and by the testbench, and the two files must be the same.
  Verilator runs every case twice, with the memory answering at once and
  with pseudo-random wait states; Icarus runs the scenes and four of the
  random cases.
- **Scenes** (ten): fills and their clamping; flat triangles (a fan,
  slivers, corners on pixel centres, off-screen); the depth test and
  write in every combination; shading with and without dither; textures
  (wrapping, key, lit, unaligned, a texture that runs out of memory);
  copies in every overlapping direction; blits; every documented error;
  stops at four moments; and a cube on a textured floor.
- **Random command lists** (40 cases of two to four lists): triangles set
  up from random corners with random flags and textures at random
  addresses (some beyond memory), fills, copies and blits with random
  fields, triangles whose 21 values are noise, lists that end in a bad
  command or run off the end of memory. The memory under them is noise.
- **The model against something that is not the model** (14 checks in the
  script): flat triangles against the edge functions evaluated at every
  pixel directly from the corners; a fan's pixels each drawn exactly once
  (`COUNT`); fills, copies and blits against Python loops; two
  intersecting triangles giving the same picture in either order; equal
  depth not passing; a constant shade of 9.5 dithering to exactly half 9
  and half 10; texel plus shade stopping at 15; a keyed texel leaving
  depth alone; the error bit and `PC` after each kind of bad list.
- **Injected bugs**: `make gpu-mutants` (not in the gate): each of the
  bugs in `tests/gpu_mutants.txt` is applied to a copy of the RTL and at
  least one case must differ. The gate checks only that each still
  applies.
- The driver's header is tested on the host (`make gpu-test` builds
  `gpu/driver/gpu_host_test.c`): 3,000 random commands built by the C
  code must be word for word what the script's Python builds from the
  same numbers. Both come from the same formulas by the same hand, so
  this checks the C's arithmetic (rounding, overflow), not the formulas;
  those are checked by the scenes, which are set up by the Python. On
  the RISC-V core the header is used by `sw/gputest` and `sw/gpubench`
  (below), whose pictures are compared; its words are not compared there
  one by one.

### In the SoC

`make gpu-soc-test` (in `make check`): `sw/gputest` builds lists with
`gpu_cmd.h` on the RISC-V core itself and draws four pictures: fills,
blits and copies; triangles with texture, shading and depth; a list drawn
while the processor works in RAM, reads video registers and writes pixels
across what the GPU is drawing (which must wait); and a picture after
errors and a stop. It runs on the reference model, where the GPU is the
model above, and on the RTL of the SoC, compiled with and without
compressed code and on the SoC the operating system uses. The program's
output must be `sw/gputest/expected.txt` on both, and the four pictures
recorded from the RTL's video signals must equal the reference model's
framebuffer. Two lines of that output are numbers that differ on purpose:
what `CTRL` reads right after a start and a stop, and how often the
processor saw the GPU busy while it cleared the screen. The script
requires "stopped" and "more than never" from the RTL, and "not stopped"
and "never" from the reference model, where a list is drawn at once. Eleven bugs in how the GPU is connected (`tests/mutants.txt`,
the `socgpu_` ones, run by `scripts/run_mutants.py --match ^socgpu_`) must
each make it fail.

What all this does **not** show: that the shading, the textures or the
cube look right, beyond my having looked at the pictures
(`scripts/gpu_test.py --png <dir>` and `scripts/gpu_soc_test.py --png
<dir>` write them); how long the processor can hold the GPU up, or the
GPU the processor (`docs/SOC.md` says what the rules are, nothing measures
them); anything about size or speed in an FPGA. The testbench for the GPU
alone starts the depth buffer and framebuffer at 0 as the model does;
hardware does not. On the reference model the GPU is never busy, so a
program's waiting loops are only exercised on the RTL.

## How fast

`make gpu-bench` (`scripts/gpu_bench.py`, the last step of `make
gpu-soc-test`): `sw/gpubench` draws four frames of a scene, a lit cube
turning over a textured floor, 84 triangles of which 66 reach the screen,
all with the depth test. Each frame is drawn twice from the same command
list: by the GPU, and by the processor alone, which runs the reference
model's C on the list into a picture in RAM and copies that to the screen.
The script requires the two pictures of each frame to be equal (and equal
to the reference model's), then prints the clock cycles of the RTL run,
on the SoC the operating system uses (the core with the iterative
multiplier, as on the board):

| Clock cycles per frame, mean of four | |
|---|---|
| building the list: triangle setup by the processor, needed either way | 376,361 |
| drawing, GPU | 93,392 |
| drawing, processor: the model's C, then the copy to the screen | 2,904,173 + 96,004 |

At the SoC's 27 MHz that is **57.5 frames per second with the GPU and 8.0
without**: 7.2 times as many. Drawing alone is 32 times faster. What to
make of it:

- **With the GPU, 80% of a frame is the processor setting up triangles**
  (4,500 cycles a triangle: 64-bit multiplications and divisions on a core
  whose multiplier does four bits a cycle). Triangle setup in the GPU
  would be the next real gain; a faster multiplier in the core the cheap
  one.
- **The processor's side is not a fast software rasteriser.** It is the
  reference model, written to be read, visiting every pixel of every
  triangle's box. Code written for the processor (spans, no per-pixel
  edge tests) does better: the next section has such a rasteriser for
  flat triangles without depth, and against it the GPU's drawing is 3.0
  times faster, not 32. Nobody has written one for depth, shading and
  textures, so for this scene "32 times" still compares the GPU with a
  slow program, not with the best the processor could do.
- 27 MHz for the GPU is an assumption. It has not been placed and routed.
- One scene, one size of screen. The figures are from simulation.

![The benchmark's third frame](gpu-bench.png)

The frame is the reference model's framebuffer, written by
`scripts/gpu_bench.py --docs`; the gate checks that it is current.

## The demo's cube and the game

G1 asks for the cube demo and the game drawn by the GPU, each beside its
processor-drawn self.

**The cube** (`make gpu-demo`, `scripts/gpu_demo.py`, a step of `make
gpu-soc-test`): `sw/gpudemo` draws four of the 32 cube pictures of
`sw/demo` (with one, two and three faces showing), each three times:

1. by the GPU, from a list: the background as one `BLIT`, every face that
   is seen as two flat triangles;
2. by the processor from the same list, with a rasteriser written for the
   processor (`draw_list` in `sw/gpudemo/gpudemo.c`): for each row of a
   triangle's box it gets, by one division an edge, the columns where the
   three edge values are not negative, and fills them, straight to the
   screen as the GPU does;
3. by the demo's own code, which is compiled into the program untouched
   (`sw/demo/demo.c`, the file the January kit's demo is built from): its
   picture in memory, then the copy to the screen.

Required: the first two pictures equal in every pixel (the program
compares the screen, the script the RTL's video output), all twelve equal
to the reference model's, and the third different from the GPU's only in
the ways counted below. Clock cycles of the RTL run (the SoC the operating
system uses, iterative multiplier):

| Clock cycles per frame, mean of four | |
|---|---|
| building the list: the corners and triangle setup, by the processor | 21,738 |
| drawing the list, GPU | 58,204 |
| drawing the list, processor (spans) | 176,785 |
| the demo's own way: picture in memory + copy to the screen | 254,381 + 96,007 |

At 27 MHz: **337.7 frames per second with the GPU, 136.0 with the
processor drawing the same list, 77.1 the demo's own way.** To read with
care:

- Most of what the GPU does here is the background: 19,200 of about
  24,900 pixels a frame are the `BLIT`. The cube itself is one to three
  faces. This is a small scene; the GPU's drawing is 3.0 times the
  processor's on it.
- The demo's own way is slower than the processor needs to be for two
  reasons that have nothing to do with rasterising: it works the
  background out again for every frame (a division a row, a dither a
  pixel), and it draws into memory and copies, which costs 96,007 cycles
  and buys a picture that never shows half-drawn. Ways 1 and 2 draw onto
  the screen that is being shown.
- **The demo's own cube is not the GPU's cube pixel for pixel.** Its rule
  for an edge rounds each edge to the nearest pixel on both sides, the
  GPU fills the pixels whose centres are inside (and gives a shared edge
  to exactly one triangle). Over the four frames the demo's picture has
  73 to 105 pixels of face where the GPU has background, and up to 82
  pixels between two faces go to the other face; no pixel differs in any
  other way (the program counts each kind, and `expected.txt` fixes the
  numbers; over all 32 of the demo's frames, tried once by hand, the
  third kind was 0 too). I looked for a way to make the GPU draw the
  demo's rule exactly and did not find one that holds for thin triangles
  with three edge functions; so "the same scene", not "the same pixels",
  for way 3.
- 27 MHz for the GPU is an assumption, as above.

![The cube by the GPU and by the demo's own code](gpu-demo.png)

The second of the four frames: left the GPU's, right the demo's own (the
reference model's framebuffer, written by `scripts/gpu_demo.py --docs`;
the gate checks that it is current).

**The game** (`docs/OS.md`, "The game"): `lamps -g` draws every picture
as a command list through the kernel's driver, and all 425 pictures of its
two sessions must be, pixel for pixel, the pictures of the game drawn by
the processor; on the RTL the session with the GPU takes 202,398 clock
cycles a picture fewer.

## How big

`make gpu-synth-stat` (not in the gate): yosys `synth_gowin` on the GPU
alone gives 3,310 LUT cells (1,192 of them LUT1), 875 wide-mux cells, 992
carry cells, 1,385 flip-flops and **19 block RAMs** (the depth buffer:
19,200 words of 16 bits). These are cell counts before place and route,
not a fit. They are enough to say where it does not fit: **not on the Tang
Nano 9K beside the SoC with HDMI**, which already uses 23 of 26 block RAMs
and 78% of the LUT sites. By the same counts the SoC with HDMI and the GPU
together would need about 42 block RAMs and somewhat over 10,000 LUT
sites, which is within a Gowin GW2A-18 (Tang Nano 20K: 20,736 LUT4, 46
block RAMs) with little block RAM to spare; that has not been tried, and
the SoC would also need the RAM for the lists. No clock frequency is
known.

## GPU v2, step 1: triangle set-up in the GPU (`gpu/rtl/gpu2.v`)

Roadmap G2a, its first step of three. G1 as described above is unchanged,
and `gpu/rtl/gpu.v` is the same file to the byte: GPU v2 is a second file,
`gpu/rtl/gpu2.v`, with the same module name and ports, which a build takes
in place of `gpu.v`. Nothing takes it but GPU v2's own tests and benchmark
and, since 2026-12-17, one session of the operating system's on a machine
built with it (below): the board designs, the second chip, the operating
system's SoC as it is built by default and the page in the browser have
G1, where command 5 is an error as before.

**In the operating system** (ROADMAP G2c, step 1; `docs/OS.md`, "The
GPU"): the kernel's driver passes `TRI_VERTS` and `TRI_PERSP` on to a GPU
that has them, with the texture checked and translated as `TRI`'s, and
refuses them with -2 on a machine whose GPU is G1; it asks the GPU once
which it is, with a `TRI_VERTS` without area. The session `gpu2` of `make
gfx-test` runs on the model with `+gpu2=1` and on the SoC built with
`gpu2.v` (`build/os2`).

**Why a file and not a parameter**, which is what the roadmap asked for
("behind parameters that are off by default ... `make chip2` must give the
same cells as before (97,537)"). It was first written as a parameter of
`gpu.v`, off by default, with everything new inside tests of that
parameter. `make chip2` then gave **97,464 cells, not 97,537** (the GPU
block 35,986 for 36,059; on the same machine the unchanged file gave
97,537). The logic was not different; yosys' result is: G1's `gpu.v` with
nothing changed but an unused module added at its end synthesizes to
26,712 generic cells for 26,710 (`synth`, at the chip's screen size). The
chip's layout, its design-rule check and its LVS belong to the netlist of
97,537 cells, so `gpu.v` may not change at all, and the two demands cannot
both be kept. The chip was kept. The price is that G1's 365 lines are in
the repository twice; `scripts/gpu2_same.py` (in `make lint`) requires
every line of `gpu.v` to be in `gpu2.v`, in order, but for three it names,
so that a change to one that is not made in the other fails the gate.

### 5 `TRI_VERTS` (15 words)

A triangle by its three corners. The GPU works out what `gpu_tri` works
out for `TRI` and draws exactly what `TRI` draws with those 26 words;
nothing where the corners have no area or no pixel's centre on the screen
can be inside.

| Word | |
|---|---|
| 0 | as `TRI`'s word 0: the flags, the flat colour, the key colour |
| 1 + 4i | corner i: x in bits 15:0, y in bits 31:16, each a signed number of sixteenths of a pixel |
| 2 + 4i | its depth in bits 15:0, its shade in bits 23:16 (sixteenths of a colour number) |
| 3 + 4i, 4 + 4i | its u and v: texel column and row, signed 16.16 |
| 13, 14 | as `TRI`'s words 24 and 25: the texture's address and size |

`tri_setup` in `gpu/model/gpu_model.c` is the definition (there with
`gpu_model.v2` set), a second writing of the driver's `gpu_tri`. Its
arithmetic is in 64 bits; the one sum that can pass 64 bits (a plane's
starting value, with corners and texels far outside what `gpu_cmd.h`
allows a program) keeps its low 64, in the model and in the RTL.
`gpu_tri_verts` in `gpu/driver/gpu_cmd.h` writes the command: the corners
as they are, no arithmetic.

### The hardware

`gpu_setup`, a second module in `gpu/rtl/gpu2.v`. The words of `TRI_VERTS` are fetched as
any command's; the corners go to `gpu_setup`, which writes `TRI`'s words 1
to 23 into the GPU's command words, and from there the command is a `TRI`.
One multiplier and one divider, both sequential:

- every product has one factor of 17 bits (a difference of two
  coordinates), so the multiplier adds the other factor shifted, a bit of
  the short one a cycle: 18 cycles, 32 products a triangle;
- every division is by the area, made positive (it is under 2^32), and
  rounds down: 64 subtract-and-shift steps, 66 cycles, 12 divisions a
  triangle.

**1,367 clock cycles more than a `TRI`** for a triangle that is drawn (the
scene `verts` of `scripts/gpu_test.py --v2` draws 24 triangles both ways:
78,124 and 110,932 cycles), where the processor takes about 4,500 for the
same arithmetic. Nothing was done to make it faster than that: a
multiplier and a divider that take two bits a cycle would about halve it.

A simulation of the SoC with GPU v2 is the operating system's SoC built
with `GPU_RTL=gpu/rtl/gpu2.v` (`build/os2`, `make gpu-bench`);
`soc/rv32_soc.v` is not changed. The machine's reference model has the
command with `+gpu2=1`. **The operating system's driver, the page in the
browser and the board designs do not use it.**

### How it is verified

`make gpu-test` (in both gates) runs, besides G1's tests, `scripts/gpu_test.py
--v2`: `gpu2.v` against the model with `v2`.

- G1's scenes on that file (`errors` with 6 as the command that is none,
  where G1 has 5), with and without wait states.
- `verts`: 33 triangles drawn by `TRI` and by `TRI_VERTS` (a fan through
  every slope in both windings, corners on pixels' centres and on the
  screen's edges, triangles that leave the screen, one without area, one
  outside, textures with shading, depth and negative texel coordinates);
  the pictures, depth buffers and COUNT of each pair must be equal.
- `verts_errors`: a number that is no command after a `TRI_VERTS`, the
  command cut off by the end of memory, texels that are not there, and the
  GPU stopped during the command's fetch, during its set-up and just after.
- Random lists (12 on Verilator, 2 on Icarus) in which triangles come as
  `TRI_VERTS`, as `TRI` and as fifteen words of noise; and two cases of 400
  `TRI_VERTS` each with few pixels: corners close together, on pixels'
  centres, anywhere in their 16 bits, as large as corners allow; depths,
  shades and texel coordinates anywhere in their bits.
- **The set-up's words.** For every `TRI_VERTS` the testbench writes the 26
  words the RTL made and the model's program the 26 it made; they must be
  equal (1,844 set-ups on Verilator, 1,704 on Icarus). The pictures alone
  do not show every difference: see the injected bugs.
- `make gpu-verts-test`: the model's `TRI_VERTS` against the driver's
  `gpu_tri` on 40,000 random triangles.
- `make gpu-bench`: `sw/gpubench2` on the SoC (below).

**Injected bugs** (`tests/gpu2_mutants.txt`, `make gpu2-mutants`, not in
the gate; the gate checks that each applies): 50 bugs in the set-up and in the fetch of `TRI_VERTS`, **50
caught** (2026-12-16). Two earlier ones were not caught and were no
faults: the set-up begun a word before the command's last (it reads
nothing but words 1 to 12), and a divider's remainder four bits short of
36 (the area is under 2^32, so the remainder is 32 bits since; a bit fewer
than that is caught). One bug is caught only by the set-up's words: a box
one column too wide where the rightmost corner is on a pixel's centre
leaves the picture the same. `make gpu2-mutants` also applies G1's bugs to
`gpu2.v`, which holds G1's lines again: 62 of the 63, **62 caught**
(2026-12-16; four of them only once G1's scene `errors` was among GPU v2's
cases, which it was not at first). The one left out,
`gpu_bad_op_accepted` ("5 is taken for a command"), is no bug in GPU v2,
where 5 is one; it was applied once and survived, as it must.

### How fast (`make gpu-bench`, `scripts/gpu_bench.py --v2`)

`sw/gpubench2` is `sw/gpubench` with every triangle given to the GPU as
`TRI_VERTS` (all 84; the GPU finds the 18 that are off the screen). It
runs on the operating system's SoC built with `gpu2.v` and on the
reference model; its pictures must be those of `sw/gpubench`, and the
script measures `sw/gpubench` again on the SoC without the set-up, where
`sw/gpubench2`'s lists must end with the error bit.

| Clock cycles per frame, mean of four | G1: `TRI`, set up by the processor | G2a step 1: `TRI_VERTS` |
|---|---:|---:|
| the processor builds the list | 376,361 | 18,451 |
| the GPU: fetch, set-up, drawing | 93,392 | 184,883 |
| a frame | 469,753 | 203,334 |
| frames per second at 27 MHz | **57.5** | **132.8** |

2.31 times as many frames. Where the cycles go now: of the GPU's 184,883,
about 90,000 are the set-up of the 66 triangles that reach the screen
(1,367 each) and the rest is drawing as before; the processor's 18,451 are
the scene's own arithmetic (rotating and projecting the corners). The
set-up is now half of the GPU's time, so a faster multiplier and divider
would show. As before: one scene, from simulation, and 27 MHz is an
assumption.

### How big (`make gpu-synth-stat`)

yosys `synth_gowin`, cell counts before place and route, as above:

| | LUT cells | wide-mux cells | carry cells | flip-flops | block RAMs |
|---|---:|---:|---:|---:|---:|
| G1 (`gpu.v`) | 3,310 | 875 | 992 | 1,385 | 19 |
| GPU v2 (`gpu2.v`) | 6,745 | 1,758 | 1,722 | 2,524 | 19 |

The set-up doubles the logic: 1,139 flip-flops (the corners, 12 values of
33 bits, the 64-bit accumulator and shifted factor, the divider) and the
multiplexers that choose among them. No multiplier cells: the products
are shift-and-add.

## GPU v2, step 2: perspective-correct textures

The command `TRI_PERSP` (6), in the reference model
(`gpu/model/gpu_model.c`, with `gpu_model.v2 = 2`) and in `gpu/rtl/gpu2.v`
(2026-12-16). `gpu.v`, G1's file, does not have it and is unchanged.

![The benchmark's third frame twice, from the RTL's video output: left the floor as 72 small affine triangles (`sw/gpubench2`), right as 12 large ones with `TRI_PERSP` (`sw/gpubench3`)](gpu-persp.png)

Left, the floor as G1 and step 1 must draw it: cut into 72 small
triangles, because an affine texture bends along every diagonal, and it
still bends. Right, twelve large triangles given as `TRI_PERSP`: the
lines of the pattern are straight. Both halves are the RTL's video output
(`scripts/gpu_bench.py --persp --docs` writes the picture; `make
gpu-bench` requires it to be current).

G1's textures (and `TRI_VERTS`') are affine: u and v are stepped evenly
across the screen, which is right only for a surface that faces the
viewer. On a surface at an angle the pattern bends along the diagonal
where two triangles meet. The cure is to step u/w, v/w and 1/w evenly,
which is exact, and divide at each pixel.

### 6 `TRI_PERSP` (18 words)

`TRI_VERTS` with a fifth word for each corner:

| Word | |
|---|---|
| 0 | as `TRI`'s word 0 |
| 1 + 5i, 2 + 5i | corner i: x and y; depth and shade, as in `TRI_VERTS` |
| 3 + 5i, 4 + 5i | its u and v **divided by its w**: signed 16.16 |
| 5 + 5i | q = 65536 / w in bits 16:0 (0x10000 for a w of 1) |
| 16, 17 | the texture's address and size |

`gpu_tri_persp` in `gpu/driver/gpu_cmd.h` takes the corners with u and v
in texels as before and the three q, and multiplies. The set-up makes
`TRI`'s 26 words as for `TRI_VERTS` and three more, q's value at the first
pixel and its steps right and down, **with 8 bits more of fraction than u
and v have**: q changes little from pixel to pixel, and steps rounded to
1/65536 are 2% out after 160 of them (the test below found it: 0.6% of
pixels more than a quarter of a texel out). For each pixel that takes a
texel, its column is floor(u's value / q's value), q without those 8 bits
and taken as 1/65536 if it is less; its row likewise. Everything else
(depth, shade, the key colour, the edges) is `TRI`'s.

### How it is tested (`make gpu-persp-test`, hung on `make gpu-test`)

`gpu/model/gpu_persp_test.c`, 2 x 2,000 random triangles:

- With q = 1 at every corner `TRI_PERSP` must draw exactly what
  `TRI_VERTS` draws: framebuffer, depth buffer, COUNT, CTRL, with every
  combination of flags over a random background.
- With a w from 1 to 8 at each corner and a texture whose texel is its own
  column (then its own row), every pixel drawn must show the texel that
  the exact formula gives at the pixel's centre, computed in floating
  point from the corners: the sum of b u q over the sum of b q, b the
  barycentric weights. **All 10,557,170 textured pixels are within a
  quarter of a texel of it.**
- The check can fail: the same triangles by the affine `TRI_VERTS` miss
  the exact texel in 72% of the pixels, and the test requires at least a
  quarter.

Eight bugs put into the model by hand, seven caught by that test
(`PROGRESS.md`, sixtieth run, has the list). The eighth, a q of zero
raised to 1/65536 but a negative one not, is caught since the hardware is
there: the scene `persp` below has pixels where q is under zero, and a
check in Python of what the model draws at them.

### The hardware (`gpu/rtl/gpu2.v`)

- **The fetch.** 18 words. The corners' first four words go to
  `gpu_setup` as `TRI_VERTS`' do, the fifth (q, its low 17 bits) by a port
  of its own; the last two are the texture's. A flag, `persp`, is set by
  the command's first word and cleared by any other command's.
- **The set-up.** `gpu_setup` makes a fifth plane when `persp` is set: 6
  products and 3 divisions more, 330 cycles (about 1,700 a triangle for
  1,367). Its three words go to registers of their own beside the
  command's 26.
- **An eighth accumulator,** q's, stepped with the seven others.
- **Two dividers side by side** for a textured pixel that is to be drawn
  (after the depth test, before the texel is fetched): u/w and v/w, each a
  magnitude of 32 bits, by q (23 bits, at least 1), two bits of the
  quotient a cycle: the remainder with the dividend's next two bits is
  compared with q, 2 q and 3 q. **17 cycles more for a textured pixel**
  (16 steps and one to go on). The first version took one bit a cycle, 33
  cycles; the benchmark below went from 65.6 to 94.7 frames a second with
  the change. A pixel without a texture, or of any other command, costs
  what it did.

### How the hardware is tested (`scripts/gpu_test.py --v2`, in `make gpu-test`)

GPU v2's cases (above) with the model at `v2 = 2`, on Verilator and
Icarus, with and without wait states; the command that is none is now 7.
New for this step:

- **`persp`** (8 lists): `TRI_PERSP` with a w of 1 at every corner must
  draw what `TRI_VERTS` draws, and so it must with bits set above q's 17;
  a floor at a slant, a true projection, by `TRI_VERTS` and by
  `TRI_PERSP`: **every judged pixel of the second (1,500 at least; those
  within 0.3 of a texel of a cell's border are not judged) must be the
  exact texel, computed in Python from the geometry**, and the two floors
  must differ; q of zero at two corners and at all three, and of all 17
  bits; **q under zero at pixels that are drawn** (q zero at two corners,
  the edge between them a left edge with pixels' centres exactly on it:
  the stepped q is a little under its exact 0 there), where the divisor
  must be taken as 1; a textured `TRI_PERSP` wholly behind the depth
  buffer's values (nothing drawn) and one through them.
- **`persp_errors`** (20 lists): 7 after a `TRI_PERSP`; the command cut
  off by the end of memory; texels that are not there; a `TRI_VERTS` and
  a `TRI` after a `TRI_PERSP` are affine again; the GPU stopped in the
  fetch, in the set-up and four times among the pixels (most cycles there
  are a division's), each followed by a list that must draw as if nothing
  had been.
- The random lists have triangles as `TRI_PERSP` too (w from 1 to 40 at
  each corner) and eighteen words of noise as one; a third of the 800
  set-ups of the two cases `setups` are `TRI_PERSP` with any q.
- **The set-up's words** are 29 for a `TRI_PERSP`, q's plane with them
  (1,958 set-ups on Verilator, 1,784 on Icarus, both commands).
- `make gpu-bench`: `sw/gpubench3` on the SoC (below).

**Injected bugs** (`tests/gpu2_mutants.txt`, the section `TRI_PERSP`; `make
gpu2-mutants`): 37 bugs in the fetch
of the 18 words, q's plane, the eighth accumulator and the dividers, **37
caught** (2026-12-16, with step 1's 50 and G1's 62 again: 149 of 149).
Two were not caught at first and each showed a hole that is closed: a
negative q not raised to 1 (no scene had a pixel with q under zero: the
case in `persp` is there since) and a pixel behind the depth buffer's
value divided and drawn all the same (no scene and, it turned out, none
of the six random lists had a textured `TRI_PERSP` fail the depth test
with a texture that is there; `persp` has one since). A third was no
fault and is a comment in the file: a fifth plane made for `TRI_VERTS`
too, which nothing reads; it costs a `TRI_VERTS` 330 cycles and draws the
same.

### How fast (`make gpu-bench`, `scripts/gpu_bench.py --persp`)

`sw/gpubench3` is `sw/gpubench2` with the floor as twelve large triangles
given as `TRI_PERSP` (one strip from the nearest edge to the farthest) in
place of 72 small affine ones; the cube's twelve stay `TRI_VERTS`. Its
floor is another picture, so its pictures are compared between the RTL's
video output, the machine's reference model and the program's own run of
the GPU's model on the processor (0 pixels differ), not with
`sw/gpubench`'s. The script measures `sw/gpubench2` again on the same RTL.

| Clock cycles per frame, mean of four | G1: `TRI` | step 1: `TRI_VERTS`, 84 triangles | step 2: floor as 12 `TRI_PERSP`, 24 triangles |
|---|---:|---:|---:|
| the processor builds the list | 376,361 | 18,451 | 10,872 |
| the GPU: fetch, set-up, drawing | 93,392 | 184,883 | 274,381 |
| a frame | 469,753 | 203,334 | 285,253 |
| frames per second at 27 MHz | **57.5** | **132.8** | **94.7** |

Perspective-correct is slower than affine here, and this is where the
cycles go: 7,904 textured pixels a frame are divided, 17 cycles each,
134,000 cycles; against that the set-up has 24 triangles for 84 (about
39,000 cycles for 115,000 with the triangles off the screen), and drawing
is as before. With one bit a cycle the GPU took 400,845 cycles a frame
(65.6 frames a second). **These are step 2's numbers, without step 3's
texture cache**; `make gpu-bench` prints them still, in its last part,
beside what the cache makes of them (139.6 and 97.2 frames a second:
step 3, below). What the step buys is the picture: the left half
above cannot be had from affine triangles of this size at any speed. As
before: one scene, from simulation, 27 MHz an assumption.

### How big (`make gpu-synth-stat`)

| | LUT cells | wide-mux cells | carry cells | flip-flops | block RAMs |
|---|---:|---:|---:|---:|---:|
| G1 (`gpu.v`) | 3,310 | 875 | 992 | 1,385 | 19 |
| GPU v2, step 1 (`gpu2.v` at `5cf34bc`) | 6,745 | 1,758 | 1,722 | 2,524 | 19 |
| GPU v2, steps 1 and 2 (`gpu2.v`) | 9,273 | 3,413 | 2,168 | 2,813 | 19 |

The two dividers with their three comparisons each, the eighth
accumulator and the fifth plane's three corners are 289 flip-flops and
2,528 LUT cells. `gpu2.v` has no switch for step 2 alone: "off" is step
1's row, measured on the commit before.

## GPU v2, step 3: a texture cache

A textured pixel asked the memory bus for the word its texel is in: one
request a pixel, two cycles on the SoC when the processor wants nothing
(the memory answers in the cycle after), more when it does. Neighbouring
pixels mostly want the same word, which holds four texels.

**What it is** (`gpu/rtl/gpu2.v`, "texture cache"): the last words read
for texels are kept, **eight of them, direct-mapped**: a word's place is
bits 4:2 of its address, the other 27 bits are kept beside it and
compared. A texel whose word is there is taken from it in one cycle with
no request on the bus. Only texels use it: a `BLIT` reads each of its
bytes once, and the list's own words are never read twice.

**Never stale between lists:** the cache is emptied at every start (and
at reset), so a texture the program writes between two lists is read
again. A texture written *while* a list runs may be seen old, as without
a cache it may be seen half old and half new.

**The model does not change.** It has no cache, and every picture must
still be its picture. `TEX_CACHE = 0` (or the macro
`GPU2_NO_TEX_CACHE`) leaves the cache out; `TC_LOG` is its size.

### How it is tested (`scripts/gpu_test.py --v2`, in `make gpu-test`)

Pictures cannot show that a cache works, only that it does no harm. So
the testbench (`tb/tb_gpu.v`) now also **counts, for each list, the
requests for texture words on the bus**, and a scene may say how many
there must be; it **writes words into the memory between lists**
(`+pokes`, and the model's program the same); and it **requires a request
to be held, its address unchanged, until it is answered** (only a stop
may end one early).

- **`texcache`** (17 lists):
  - a texture of four words over two triangles and a `TRI_PERSP`; **the
    texture written, the same list again**: the second picture must have
    the new colours only (a check in Python), and each list must ask the
    bus for exactly 4 words;
  - one-texel textures at addresses that differ in a single bit from one
    another, for every bit above the cache's index: bits 5 to 17 (another
    word, another colour: the pixel must have it, checked in Python),
    bit 31 (the same word of the testbench's memory, so only the count
    can tell: 28 requests), and bits 18 to 30 (nothing there: **the list
    must end in an error although the word one bit away is in the
    cache**);
  - a `BLIT` between two textured triangles, its bytes from words that
    would take the texture's places: 4 requests for texels all the same.
- **The random lists write textures between their lists** (in six of ten,
  1 to 59 words of the area textures are taken from), from a random
  stream of their own, so the lists are the ones they were.
- **Without the cache** the same cases must give the same pictures
  (`--no-texcache --random 4`), and `make lint` reads the file both ways.

On Verilator (`--random 12`: 15 scenes, 14 random cases, 167 lists, with
and without wait states): 784,480 texels from 125,998 requests, 84% of
them from the cache. Tried by hand with other sizes (`--tc-log`), the
same cases: 2 words 188,410 requests, 4 words 158,656, 8 words 125,990,
16 words 96,972, 32 words 76,472 (of 770,480 texels, before the scene's
last list was added). Random lists are a hard case, textures of noise at
any angle; the benchmark's is below.

**Injected bugs** (`tests/gpu2_mutants.txt`, "the texture cache"; `make
gpu2-mutants`): 19 in the cache and the two of G1's that name a line the
cache changed, **all 21 caught** (2026-12-16; with the 87 of steps 1 and 2 and G1's other 60, 168 of 168). Three were
not caught at first:

- *a word found in the cache is asked for on the bus all the same*: the
  request was taken back a cycle later and the testbench's memory
  answered into the air. Nothing checked the bus' rule; the testbench
  does since. Caught.
- *a `BLIT`'s words are put in the cache too*: no fault of a picture, a
  fault of the count, and no scene had a `BLIT` between textured
  triangles. `texcache`'s last list is there since. Caught.
- *a word that could not be read is put in the cache*: no fault that can
  be seen (the list ends with that error and the next start empties the
  cache); a comment in the file says so, and the condition stays in the
  RTL.

### What it saves (`make gpu-bench`, `scripts/gpu_bench.py --texcache`)

The SoC is built twice, with `gpu2.v` as it is and without the cache
(`build/os2n`), and its testbench counts the GPU's reads of texture words
(`tb/tb_soc.v`, `+gpu_bus=1`). Both programs' output must be as expected
both ways, which includes the program's own finding that the screen
equals the model's picture in every frame.

| Four frames, 31,616 texels | requests on the memory bus | cycles they waited | the GPU, cycles a frame | frames a second at 27 MHz |
|---|---:|---:|---:|---:|
| `sw/gpubench2` (affine floor), no cache | 31,616 | 41,960 | 184,883 | 132.8 |
| with the cache | **1,824** (94.2% fewer) | 2,284 | 174,962 | **139.6** |
| `sw/gpubench3` (floor as `TRI_PERSP`), no cache | 31,616 | 32,112 | 274,381 | 94.7 |
| with the cache | **1,980** (93.7% fewer) | 2,536 | 266,985 | **97.2** |

**The bus is nearly left alone and the frame gains little,** 5% and 3%:
a texel from the cache still takes one cycle, where a request took two
or a few more, and most of a frame is the set-up and the pixels' other
cycles (and, for `TRI_PERSP`, the divisions). What the cache is for is
the bus: on this SoC the processor's own reads and writes go first and
the GPU's request waits, so each request saved is a wait saved, and 94%
fewer requests is what several rasterisers side by side (G2b, below)
need, each asking the one memory.

So, for one scene, the three ways and where the cycles go (`make
gpu-bench`; G1's column is `sw/gpubench`, the others `sw/gpubench2` and
`sw/gpubench3` on `gpu2.v` as it is now):

| Clock cycles per frame, mean of four | G1: `TRI` | G2a: `TRI_VERTS`, 84 triangles | G2a: floor as 12 `TRI_PERSP` |
|---|---:|---:|---:|
| the processor builds the list | 376,361 | 18,451 | 10,872 |
| the GPU: fetch, set-up, drawing | 93,392 | 174,962 | 266,985 |
| a frame | 469,753 | 193,413 | 277,857 |
| frames per second at 27 MHz | **57.5** | **139.6** | **97.2** |

As before: one scene, from simulation, 27 MHz an assumption.

### How big (`make gpu-synth-stat`)

| | LUT cells | wide-mux cells | carry cells | flip-flops | RAM16 cells | block RAMs |
|---|---:|---:|---:|---:|---:|---:|
| G1 (`gpu.v`) | 3,310 | 875 | 992 | 1,385 | 0 | 19 |
| GPU v2 without the cache (`GPU2_NO_TEX_CACHE`) | 9,290 | 3,435 | 2,168 | 2,813 | 0 | 19 |
| GPU v2 (`gpu2.v`) | 9,210 | 3,306 | 2,200 | 2,821 | 11 | 19 |

The cache's words and addresses went into 11 cells of distributed RAM
and its eight valid bits into flip-flops. That the whole has 80 LUT cells
*fewer* with the cache than without is yosys' doing and not the cache's
(these are cell counts before place and route, and the two netlists are
optimised apart); the fair reading is that the cache costs about nothing
beside the rest. Without the cache the count is 9,290 where step 2's
table has 9,273: the texel's path has one more multiplexer in the source.

## GPU v2, several cores on tiles (`gpu/rtl/gpu_mc.v`, ROADMAP G2b)

`GPU_CORES` = 1, 2 or 4 rasterisers side by side, each `gpu2.v`'s
machine with a texture cache of its own, under a dispatcher that reads
the command list. **The rule is the model's picture, pixel for pixel,
whatever the number of cores**; the model (`gpu/model/`) does not change
and knows nothing of cores. Simulation only, as all of GPU v2: built
with `-DGPU_MC -DGPU_CORES=<n>` from `gpu2.v` (which is then one core,
the module `gpu_core`) and `gpu_mc.v` (which has the module `gpu`, with
`gpu.v`'s ports). Without `GPU_MC`, `gpu2.v` is the single rasteriser of
the steps above, the same text after the preprocessor as before G2b.

### How the order is kept

- **Tiles.** The screen is tiles of 16 x 16 pixels in a chequerboard: a
  tile's core is (its column + its row) modulo the number of cores. A
  core draws a triangle's pixels in its own tiles only, and every core
  gets its commands in the list's order. So at each pixel the commands
  arrive in the list's order whatever the cores' speeds, and two cores
  never want the same pixel.
- **Set-up once, ahead of the cores.** The dispatcher has one slot for
  each core, each with a set-up unit (`gpu_setup`). A `TRI_VERTS` or
  `TRI_PERSP` is read into a slot and set up there while the list is
  read on into the next; the slots are emptied in the list's order, each
  triangle going, set up, into the queue (128 words) of every core that
  has a tile its box touches. The cores have no set-up unit of their own.
- **One at a time where order is not a pixel's own.** `FILL`, `COPY` and
  `BLIT` are drawn by core 0 alone, on every tile, the others idle
  before it begins and until it ends: a `COPY` reads pixels that other
  cores' commands write, and a `BLIT` can end in an error half way.
- **Errors exact.** A list that ends in an error must leave everything
  before the error drawn and nothing after it. A textured triangle can
  end so (a texel that is not in memory), so it goes to the cores side
  by side only when the dispatcher has read its texture's first and
  last word; otherwise core 0 draws it alone, and its error is the
  model's. **This assumes that what can be read between two addresses
  that can be read has no hole**, which is true of the SoC's memory and
  of the testbench's, and is written at the top of the file.
- **The depth buffer** is a bank for each core, holding the depths of
  its tiles and nothing else; core 0 drawing alone is given every bank,
  the pixel's own. **The framebuffer keeps its one port** (the SoC's
  video is not changed): one pixel is written in a cycle and the cores
  take turns. **The memory bus** is one too: the list's reads go first,
  then the cores' texels, the lowest number first, a request staying on
  the bus until it is answered.

### How it is tested (`scripts/gpu_test.py --v2 --cores <n>`, in `make gpu-test`)

The testbench and the cases are GPU v2's: every scene of G1 and of
steps 1 to 3 and the random lists, each list's framebuffer, depth buffer
(read out of the banks), `CTRL`, `PC` and `COUNT` against the model's,
with and without wait states on the bus. In `make gpu-test`, so in both
gates: 1 core (6 random cases), 2 and 4 cores (12 each) on Verilator
and 2 cores on Icarus. Two scenes are for what several cores add:

- **`alone`**: a textured triangle whose texture's last word is not in
  memory, so that core 0 draws it alone with the depth test against
  what the cores drew side by side, on every core's tiles and banks;
  and one whose texels end part of the way down.
- **`queues`** (the sixty-third run): 24 triangles of most of the screen
  each, more words than a queue holds, with a `FILL` and a `COPY` in
  between; lists stopped at 22 moments while the slots fill, are full
  and are emptied, half of them lists of triangles with nothing to
  draw; lists ended by an error while the dispatcher reads ahead (a
  texel or a `BLIT`'s byte that is not there, a word that is no
  command, the end of memory). After each, at once, a list whose first
  commands are not triangles by their corners, which must be drawn as
  it is drawn alone.

**A fault the scene `queues` found, in the first hour it existed.** A
set-up unit is not stopped with its list (it begins again at its next
triangle). One left at work by a list that was stopped went on into the
next list, wrote its words into the slot's command (a `FILL` with a
triangle's box for its corners) and could say of it "nothing to draw".
With 1, 2 and 4 cores the list after a stop was drawn wrong; no test
before had a stop in the dispatcher's set-up followed by commands that
are not triangles by their corners. Since then a slot knows whether its
unit is at work on this list's triangle (`s_live`), and what a unit says
otherwise is dropped.

The testbench also ends a run in which the GPU asks the memory for
anything while it says it is not busy (for G1 and `gpu2.v` too).

**Injected bugs** (`tests/gpu_mc_mutants.txt`; `make gpu-mc-mutants`,
not in the gates): 37 bugs, in the tiles, the commands for one core
alone, the probe of a texture, the slots and the queues, the turns on
the bus and the framebuffer, the banks, and a list after one that did
not end. **All 37 caught with four cores and all 36 with two**
(2026-12-17; the 37th, the slots emptied newest first, is no bug with
two slots). The run with four cores was made in four pieces side by
side, every bug on the final files. **As one command, on the tree as
it is at the end** (seventy-third run, 2026-12-18, `fc2122c`, a clean
worktree; 39 minutes beside other runs): `make gpu-mc-mutants` ended
with 0, "GPU mutants: 37 of 37 caught" with four cores and "36 of 36
caught" with two. On the way:

- Two of the first list of 30 were **holes in the tests**: core 0
  drawing alone read every depth from its own bank, and from the bank
  of the wrong cycle, and nothing saw it, no list having a triangle
  drawn by core 0 alone *with the depth test* over other cores' tiles.
  The scene `alone` is that list.
- A third hole was in the new scene: a unit left running that says
  "nothing to draw" was caught only once `queues` had stopped lists of
  empty triangles.
- **Six were tried, not caught, and judged no faults;** they stay in
  the file as comments, each with its reason: a triangle wholly off the
  screen sent to cores (they draw nothing); the texture found readable
  remembered into the next list (what can be read does not change
  between lists, in the testbench or the SoC); the depth written while
  a core waits for its turn (the same depth to the same word); the
  queues not emptied at a start (they are empty whenever a list ends
  otherwise than by a stop); no wait for the front's request after a
  core's error (the list's reads go before the cores', so the front
  asks for nothing when a core's request is answered); a core between
  two words of a command taken for idle (the dispatcher puts a word in
  every cycle, so a queue is never empty in the middle of a command).
  The last three lines guard against a dispatcher or a bus other than
  this one, and nothing tests them.

### How fast (`make gpu-bench`, `scripts/gpu_bench.py --cores`)

The SoC's simulation is built with 1, 2 and 4 cores (`build/os2c1`,
`os2c2`, `os2c4`) and runs step 3's two programs unchanged; each
program's output must be as expected on every one (which includes its
own finding that the screen equals the model's picture in every frame),
and a frame must take the GPU fewer cycles with 2 cores than with 1 and
with 4 than with 2. Clock cycles are the RTL's, in Verilator, the mean
of four frames; 27 MHz is the board's oscillator and an assumption, as
everywhere in this file.

| Clock cycles per frame, mean of four | the processor builds the list | the GPU | frames a second at 27 MHz |
|---|---:|---:|---:|
| `sw/gpubench2` (84 `TRI_VERTS`), `gpu2.v` alone | 18,451 | 174,962 | 139.6 |
| 1 core | 18,451 | 122,756 | **191.2** |
| 2 cores | 18,451 | 82,001 | **268.8** |
| 4 cores | 18,451 | 63,660 | **328.8** |
| `sw/gpubench3` (floor as 12 `TRI_PERSP`), `gpu2.v` alone | 10,872 | 266,985 | 97.2 |
| 1 core | 10,872 | 231,602 | **111.4** |
| 2 cores | 10,872 | 146,589 | **171.5** |
| 4 cores | 10,872 | 107,386 | **228.3** |

In the GPU alone four cores are 1.93 times one core (`sw/gpubench2`) and
2.16 times (`sw/gpubench3`); two cores 1.50 and 1.58 times.

**What limits it** (the cycles are `sw/gpubench2`'s):

- **One core under the dispatcher is already faster than `gpu2.v`
  alone**, because the list is read and the next triangle set up while
  the one before is drawn.
- **The set-up.** A triangle by its corners that is drawn takes a
  set-up unit 1,367 cycles more than a `TRI` (step 1), and there are as
  many units as cores. The 66 triangles that reach the screen are about
  90,000 cycles of set-up a frame: 45,000 a unit with two, 22,500 with
  four, and a frame can take little less than that and the clear (below)
  together, whatever the rasterisers do: 109,000, 64,000 and 42,000
  cycles of the 122,756, 82,001 and 63,660 measured. (This is
  arithmetic from step 1's figure, not a count from this run.) Before
  the slots, with each core setting up every triangle it drew, four
  cores took 139,437 cycles a frame.
- **The clear.** `FILL` is core 0's alone and the framebuffer has one
  port: 19,200 cycles a frame for the 160 x 120 pixels, the same with
  any number of cores. It is 30% of a frame's 63,660 with four cores.
- **The framebuffer's one port** for the triangles too: one pixel a
  cycle between all cores. It matters little here, a pixel taking a core
  several cycles (17 with a perspective-correct texel).
- **The list** is read one word in two cycles, 15 or 18 words a
  triangle: about 2,500 cycles a frame, nothing beside the rest.

So four cores draw a frame in the GPU 1.93 times as fast as one, not
four times: the set-up and the clear are two thirds of its frame, and only
the set-up is shared. More set-up units than cores, or a clear by all cores on a
framebuffer with a port for each, would be the next steps; neither is
done.

### How big (`make gpu-synth-stat`)

| | LUT cells | wide-mux cells | carry cells | flip-flops | RAM16 cells | block RAMs |
|---|---:|---:|---:|---:|---:|---:|
| GPU v2 (`gpu2.v` alone) | 10,376 | 4,443 | 2,200 | 2,821 | 11 | 19 |
| 1 core (`gpu_mc.v`, `GPU_CORES=1`) | 11,350 | 3,417 | 2,469 | 3,919 | 22 | 19 |
| 2 cores | 21,689 | 6,270 | 4,776 | 7,640 | 32 | 20 |
| 4 cores | 58,372 | 11,924 | 9,255 | 15,077 | 54 | 24 |

yosys' cell counts before place and route, as in the tables above; no
clock frequency. Four cores are 5.1 times one core's LUT cells and not
four times: each slot's 29 words are read out through multiplexers that
grow with the number of slots, and so do the queues' and the turns'.
The depth buffer's banks are 19, 20 and 24 block RAMs (a bank is as
wide as its core's tiles of a row, rounded up to whole tiles).

**`gpu2.v` alone is 10,376 LUT cells in this table and 9,210 in step
3's, and it is the same circuit.** With G2b the file has more lines
(the parts under `GPU_MC`), and without `GPU_MC` what is left after the
preprocessor is step 3's text, token for token (compared with `iverilog
-E`, comments and line numbers apart); carry cells, flip-flops, RAM and
block RAMs are equal, and yosys maps the rest to 1,166 more LUT cells
and 1,137 more wide multiplexers. So a count of LUT cells from `make
gpu-synth-stat` is good to about one part in eight, and the tables of
steps 1 to 3 are left as they were measured, on the file as it was
then. Without the cache the file gives 9,448 today (9,290 in step 3).

## The racer on the RTL (`make racer-bench`, ROADMAP G2c)

`racer3d` (`os/bin/racer3d.c`; [OS.md](OS.md), "The racer") is the one
program a visitor can start that uses GPU v2: a 3D racer in the operating
system, through the kernel's driver. `scripts/racer_bench.py` runs
`racer3d --demo 201` (the game driving itself, reading no key: a little
more than its first lap among three rivals, the textures affine for a
sixth of the pictures and the bumper camera for another sixth) on the RTL
of the operating system's SoC in Verilator, with `gpu2.v` and with
`gpu_mc.v` of 1, 2 and 4 cores. Each is run for 1 picture and for 201 and
the difference taken, so that the boot and the first picture are not in
the figures. The testbench counts the clock cycles in which the GPU's busy
bit is set (`tb/tb_soc.v`, `+gpu_bus=1`); the processor waits while the
GPU works, so the rest of a picture is the processor's: the game's
geometry and cuts, the kernel's driver copying and checking the list, the
console's form feed. The game must end with the reference model's line on
every GPU ("1194 m in 200 steps, 1 lap of 3 done, place 1 of 4"), two
cores must take fewer cycles a picture than one and four fewer than two,
and `docs/racer-bench.md` must be what the run measures (`make
check-long`; the quick gate's `q-os` runs twelve pictures on `gpu2.v`
alone and asks only that the game ends as on the model).

| GPU | clock cycles a picture | of them the GPU's | the processor's | pictures a second at 27 MHz |
|---|---|---|---|---|
| GPU v2 (`gpu2.v`) | 1,390,663 | 614,103 (44%) | 776,560 (56%) | 19.4 |
| `gpu_mc.v`, 1 core | 1,347,362 | 570,796 (42%) | 776,566 (58%) | 20.0 |
| `gpu_mc.v`, 2 cores | 1,098,317 | 321,745 (29%) | 776,573 (71%) | 24.6 |
| `gpu_mc.v`, 4 cores | 990,104 | 213,528 (22%) | 776,576 (78%) | 27.3 |

- **The processor's part is the larger one, and no GPU changes it:**
  776.5 thousand clock cycles a picture, 56% of the picture with `gpu2.v`
  and 78% with four cores. Four cores draw 2.9 times faster than one
  rasteriser and the picture comes 1.4 times as often. More cores would
  gain little; less work in the game's geometry or the driver would.
- **19 to 27 pictures a second is a division, not something seen.** The
  SoC's clock on the board is 27 MHz; that `gpu2.v` or `gpu_mc.v` meets it
  in an FPGA has not been shown (they were never placed and routed), and
  neither fits the Tang Nano 9K. Nothing here has been on a board.
- **Since G2d (2026-12-17) the game runs by itself at that pace**, a step
  for each picture (`racer3d`; `--step` is one step a key, `--demo`
  presses its own keys). The figures say how long a picture takes, and so
  how fast the race would go on such a machine; nobody has driven it.
- **Known limit: a half-drawn picture can be seen.** There is one
  framebuffer and the GPU draws into what the video output shows: the
  racer's sky and grass are there before its road, for about half of a
  picture's time. The web page hides this by showing only the copy it
  takes at each form feed (`web/README.md`, "Whole pictures only"); the
  RTL, and so a board, has nothing of the kind. A second framebuffer to
  draw into and a switch at the vertical blank would be the cure; it was
  not built.
- One run of 200 pictures, one circuit, 160 x 120 pixels. The counts are
  clock cycles of a simulation and do not depend on the machine.
- **Shown to fail** by a bug put into `gpu_mc.v` by hand and taken out
  again: triangles given by their corners no longer taken for triangles
  by the dispatcher (`is_tri` true for `TRI` alone). The GPU stays busy
  for ever on the game's first list and the script says "FAILED, os2c1
  with 1 pictures did not end as it should". What else was tried against
  the script's other checks is in PROGRESS.md (sixty-seventh run).

## What G1 leaves undone

1. In the browser demo through the C model: with roadmap S6, which is the
   backup builder's.
2. Place and route for a target it fits, for a clock frequency.
3. Random command lists on the SoC as well (they run on the GPU alone
   only), and a measurement of how the two hold each other up.
4. Perspective-correct textures (G2a's second step); a software
   rasteriser for depth, shading and textures to compare the benchmark's
   scene with ("How fast"). Triangle setup in the hardware is G2a's first
   step, above.
5. In the operating system: textures larger than one page, and a wait
   for the GPU that does not hold the whole machine (`docs/OS.md`, "The
   GPU").
