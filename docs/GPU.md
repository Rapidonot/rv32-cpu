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
| `gpu/model/gpu_model.c` | the reference model: the definition of what every command draws |
| `gpu/model/gpu_main.c` | runs the model on a memory image, as the testbench runs the RTL |
| `gpu/driver/gpu_cmd.h` | for C programs: builds command lists, including triangle setup |
| `tb/tb_gpu.v` | the testbench for the GPU alone: a memory, a framebuffer, and something that starts lists |
| `scripts/gpu_test.py` | the cases for the GPU alone, the comparison, the pictures, the mutants (`make gpu-test`) |
| `tests/gpu_mutants.txt` | deliberate bugs that those cases must catch (`make gpu-mutants`) |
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
the processor; on the RTL the session with the GPU takes 204,051 clock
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

## What G1 leaves undone

1. In the browser demo through the C model: with roadmap S6, which is the
   backup builder's.
2. Place and route for a target it fits, for a clock frequency.
3. Random command lists on the SoC as well (they run on the GPU alone
   only), and a measurement of how the two hold each other up.
4. Triangle setup in the hardware, perspective-correct textures, a
   software rasteriser for depth, shading and textures to compare the
   benchmark's scene with ("How fast").
5. In the operating system: textures larger than one page, and a wait
   for the GPU that does not hold the whole machine (`docs/OS.md`, "The
   GPU").
