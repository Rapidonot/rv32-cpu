# The GPU

Roadmap G1. A graphics unit written for this project: it fills and copies
rectangles and draws triangles with a depth buffer, flat or Gouraud
shading and textures, from a list of commands in memory.

**State (thirteenth run): the unit exists, is verified on its own, and is
in the SoC behind the parameter `GPU` (simulation only), where a program
on the bare machine draws with it. The operating system has no driver, the
demo and the game do not use it, nothing is measured, and it has not been
synthesized.** What is here:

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
- **It is slow by design**: one state machine, one pixel at a time, one
  clock cycle for a pixel outside a triangle or of a fill, two for a pixel
  drawn, three with a depth test, more with a texture (each texel is a
  read on the memory bus). Whether that beats the processor drawing the
  same scene is what G1's "frames per second with and without" will say
  once it is in the SoC. Nothing has been measured yet.
- It has not been synthesized. No size and no clock frequency are known.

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
  those are checked by the scenes, which are set up by the Python. The
  header has only been run on this computer, not on the RISC-V core.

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
framebuffer. Ten bugs in how the GPU is connected (`tests/mutants.txt`,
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

## Still to do for G1

1. A driver in the operating system. **The GPU reads physical memory**: a
   list from a user program must be checked or built by the kernel, or a
   texture address reads anybody's memory. And the kernel's console must
   not be made to wait a million cycles for a pixel.
2. The cube demo and the game through it, and the same scenes by the
   processor alone; frames per second of both in the README.
3. Synthesis for a size and a statement of which FPGA it fits.
4. Random command lists on the SoC as well (they run on the GPU alone
   only), and a measurement of how the two hold each other up.
