# The neural engine (roadmap N1)

An accelerator for small neural networks, in `npu/`: a grid of 8 x 8
multiply-accumulate units (a systolic array) that multiplies int8 matrices
into 32-bit sums, three memories of its own, a DMA that copies between them
and main memory, and sixteen registers to start it and to say it is done.
It is beside the pipeline core in a top of its own, `npu/npu_soc.v`, and
(roadmap X14) in the simulation SoC, in the reference model and behind a
system call of the operating system: "In the SoC, the model and the
operating system" below.

The engine and its tests were written in the backup builder's run of
2026-12-14, the rest by the main builder after it.

## What it computes

One `MATMUL` command computes, for `NT` tiles `t` of 8 output columns,

    acc[i][j] = (BIAS ? O[BBASE + t][j] : 0)
              + sum over k < K of A[ABASE + k][i] * W[WBASE + t*K + k][j]

for i, j < 8, and writes column j of the tile as one word: the 32-bit
sums to `O[OBASE + t*8 + j]` (flag `RAW`), or else `requant(acc)` to
`A[OBASE + t*8 + j]`: ReLU if asked, an arithmetic shift right by `SHIFT`
rounding half up, saturation to -128..127. Sums wrap at 32 bits.

The layout is chosen so that layers chain without the processor: a word of
A holds one feature of eight inputs at once (lane i is input i), and a
layer's output, written column by column, is already the next layer's
input. A word of W holds one row of eight weight columns, so a tile's
weights are K consecutive words. A network of several layers is one
`MATMUL` per layer per eight inputs, with nothing copied in between.

```
              W word k (row k of 8 columns), lane j delayed j cycles
                 |        |        |              |
                 v        v        v              v
 A word k  -> [MAC]-->[MAC]-->[MAC]-- ... -->[MAC]       each MAC: acc += a*b,
 lane 0         |        |        |              |       then passes a right
 (no delay)     v        v        v              v       and b down
 lane 1    -> [MAC]-->[MAC]-->[MAC]-- ... -->[MAC]
 (1 cycle)      |        |        |              |
    ...        ...      ...      ...            ...
 lane 7    -> [MAC]-->[MAC]-->[MAC]-- ... -->[MAC]       unit (i, j) sees A[k][i]
 (7 cycles)                                              and W[k][j] together,
                                                         k + i + j cycles after
                                                         word k was read

     +-------------------+      +----------------------+
     | A  1024 x 8 bytes |      | W  2048 x 8 bytes     |    O  64 x 8 x 32 bits
     | inputs, hidden    |      | weights               |    biases, raw outputs
     +-------------------+      +----------------------+
              ^                          ^                         ^
              +------------- DMA --------+-------------------------+
                              |  (the GPU's memory port, with writes)
                     RAM's data port, in cycles the processor leaves free
```

Each cycle one word of A and one of W are read; lane i of A enters row i
of the grid i cycles late and lane j of W column j j cycles late, so that
unit (i, j) multiplies `A[k][i]` by `W[k][j]`. Outside the K words zeros
are fed and the sums are not disturbed. When the last product has reached
the far corner, the eight columns of sums are written out, one a cycle,
through the requantisation (eight copies of it, one per row).

**Cycles** (no waiting on the bus): `MATMUL` takes `NT * (K + 3N + 3)`
(3 to read the bias word and clear the grid, K + 2N in the grid, N to
write the columns); a load `2` a word of main memory, a store `5` a word.
These formulas are checked: every command in the unit tests must take
exactly them when the bus grants at once.

**Memories** (parameters `AW_A`, `AW_W`, `AW_O`; the grid's size is `N`,
a multiple of 4): A 2^10 words of 8 bytes, W 2^11, O 2^6 words of 8 x 32
bits: 8 + 16 + 2 KiB. Indices wrap at each memory's size. Tiles run one
after the other, so an output may overwrite its own input.

## Registers

At `0x2005_0000` in `npu/npu_soc.v` (the SoC's next free slot after the
GPU's `0x2004_0000`). Word index; all 32 bits; reads are combinational.

| | Name | Meaning |
|---|---|---|
| 0 | `CTRL` | write: bit 0 starts `CMD` (ignored while busy). read: bit 0 busy, bit 1 done since the last start, bit 2 error (a bus error, or an unknown command; the command stops there) |
| 1 | `CMD` | 1 `LOAD_W`, 2 `LOAD_A`, 3 `LOAD_O`, 4 `STORE_A`, 5 `STORE_O`, 6 `MATMUL` |
| 2 | `MADDR` | DMA: main-memory byte address (bits 1:0 ignored) |
| 3 | `LADDR` | DMA: element address in the engine's memory (a byte of A or W, a multiple of 4; a 32-bit value of O). Element e is lane e mod N of word e / N |
| 4 | `LEN` | DMA: words of main memory (4 values of A or W each, 1 of O) |
| 5 | `ABASE` | `MATMUL`: word of A where the input begins |
| 6 | `WBASE` | `MATMUL`: word of W where tile 0's weights begin (tile t's at `WBASE + t*K`) |
| 7 | `K` | `MATMUL`: inputs per output |
| 8 | `OBASE` | `MATMUL`: word of A (or of O, with `RAW`) where the output goes |
| 9 | `FLAGS` | bit 0 `RELU`, bit 1 `RAW`, bit 2 `BIAS`, bits 12:8 `SHIFT` |
| 10 | `NT` | `MATMUL`: tiles of N output columns |
| 11 | `BBASE` | `MATMUL`: word of O with tile 0's biases |
| 12 | `CYCLES` | cycles spent busy; any write clears it |
| 13 | `INFO` | read only: N in bits 7:0, the address bits of A, W, O in 15:8, 23:16, 31:24 |

The registers are copied when a command starts and may be written while
it runs. The memory port is the GPU's (`soc/rv32_soc.v`, `SOC_GPU`) with
writes added: `m_valid` with `m_addr` (and `m_we`, `m_wdata`) held until
`m_ready`, which comes with the read data and `m_err`; one access at a time.
In `npu/npu_soc.v` it is granted the RAM's data port in any cycle the
processor does not use the bus, exactly as the SoC grants the GPU.

## Tests (`make npu-test`, in `make check`)

`scripts/npu_test.py` with `npu/tb_npu.v`: the testbench is the engine's
surroundings (64 KiB of main memory, anything above it a bus error, and a
"processor" that follows a script of register writes and starts). Each
case runs on the RTL twice, with the bus granting every request at once
and refusing about half of them at random, and on a reference model in
Python written from the description above, not from the RTL. After every
command the status, the cycles busy (against the formulas above, and
against the `CYCLES` register) and `CTRL` as read in the command's first
cycle are compared; at the end all of main memory.

- **directed**: every product of the extremes (-128, 127, -1, 0, ...)
  under seven sets of flags, sums that wrap at 32 bits, an output written
  over its own input; garbage written to every register while each command
  runs, and a second start in its first cycle; unknown commands;
- **shapes**: twelve products `X W + b` of random shapes (1 to 24 rows, 1
  to 69 inputs, 1 to 24 outputs) tiled as a driver does, whose results in
  main memory are also compared with numpy's product, so the reference
  model is not trusted alone;
- **two layers**: six networks of two layers (ReLU, a shift, the hidden
  layer staying in the engine), checked against numpy the same way;
- **random**: 20 cases of 6 to 13 commands with random operands (bases
  anywhere, wrapping; every flag; lengths 0 to 63; DMA running into the bus
  error; unknown commands).

On Verilator and Icarus at N = 8 (41 cases), on Icarus at N = 4 (27);
passed by hand at N = 4, 8 and 16 on both (31 cases each). **34 injected bugs**
(`tests/npu_mutants.txt`: the skew, the passing of values, signed
products, bias, requantisation, tiles, the DMA's lanes and addresses,
registers read live instead of their copies, status, cycle counter, bus
errors): **34 of 34 caught** by `scripts/npu_test.py --mutants` (on Icarus,
whose unknown values also catch a register the engine forgets to clear).
Five had survived a first version of the tests (registers changed while
a command runs, the status in a command's first cycle, unknown commands)
and are caught since the tests were extended; one more (the skew registers
not cleared) survives on Verilator, which starts registers at zero, and is
caught on Icarus, which is why the mutants run there. One mutant was replaced
because it could not be caught: a start while busy is ignored by
construction (only the idle state looks at it), so "ignore busy" changes
nothing.

## The demo (`make npu-demo`; Verilator in `make npu-test`)

`sw/npudemo` on `npu/npu_soc.v` (the pipeline core, unchanged, with the
engine; 128 KiB of RAM): 64 digits read by a network of two layers, 256
pixels (16 x 16), 32 hidden units with ReLU, 10 outputs, int8 weights and
activations, 32-bit sums. The processor computes all 64 in C, then the
engine does (weights loaded once; for each eight digits the processor
arranges them for the engine, one `LOAD_A`, two `MATMUL`, one `STORE_O`,
and picks the largest output). Every one of the 640 outputs must be equal
both ways, and everything printed (the digits read, the labels, the
checksum of the outputs) must equal what `scripts/npu_train.py` computed
with its own integer network. Measured with `mcycle`:

| | cycles | |
|---|---|---|
| the processor alone (`MUL_FAST=1`, `-O2`, rv32imac) | **3,868,255** | 60,441 a digit |
| the engine, with all the processor's part of it | **83,178** | 1,300 a digit; the engine itself busy 25,360 of them |
| loading the weights, once | 4,547 | not in the figure above |
| **speed-up** | **46.5** | |

The same figures, cycle for cycle, on Verilator and on Icarus (`make npu-demo`).

![The demo's 64 digits and what the network reads](npu-digits.png)

The demo's digits as the engine sees them (16 x 16, 0..127) and the
digit the network reads under each, red where it is wrong
(`scripts/npu_train.py --picture docs/npu-digits.png`, from `net.h`).

The engine itself is busy for 25,360 of the 83,178 cycles; the rest is
the processor's part, mostly arranging the pixels into the engine's layout
(eight digits interleaved; not measured separately). A DMA that could
gather with a stride would remove most of it; it is not there yet. Digits read right: 58 of these 64 (they are
held-out drawings).

**The network.** `scripts/npu_train.py` (`make npu-train`) draws digits
0 to 9 with PIL from fonts installed on the machine (twelve training fonts:
DejaVu Sans, Sans Bold, Serif, Sans Mono; FreeSans, FreeSerif, FreeSerif
Italic, FreeMono, FreeMono Bold; Carlito; Caladea; JetBrains Mono Bold),
each at a random size, rotation (up to 12°), slant, thickness, offset (up
to two pixels), brightness and with noise; nothing is downloaded. It learns
with numpy on 60,000 drawings and quantises (weights scaled to int8, the
hidden layer's shift chosen from the training sums: 10). Measured by the
script on drawings it never learnt from:

| | float | int8 (what the engine computes) |
|---|---|---|
| held-out drawings in the training fonts (4,000) | 95.05% | **94.95%** |
| drawings in three fonts never seen (FreeSans Bold Oblique, Caladea Bold Italic, DejaVu Serif Bold; 2,000) | 90.95% | **91.10%** |
| the training drawings (60,000) | 98.13% | 97.98% |

The fonts are this machine's, so another machine may draw and learn
differently: the network and the demo's digits are committed
(`sw/npudemo/net.h`, `expected.txt`), and the gate checks only that they
agree with each other (`npu_train.py --check`) and with the RTL.

That the demo can fail: two of the engine's injected bugs
(`npu_skew_a_short`, `npu_no_rounding`) applied to a copy of `npu.v`
and run with `scripts/npu_demo.py --npu <copy>` both fail it (the
processor's and the engine's outputs differ).

## In the SoC, the model and the operating system (roadmap X14)

**The SoC** (`soc/rv32_soc.v`, macro `SOC_NPU`; `docs/SOC.md`, "Neural
engine"): the registers at `0x2005_0000`, the memory port granted the
RAM's data port in the cycles the processor and the GPU leave, and every
word the engine writes shown to the cores as another core's write, so
that the out-of-order core's caches never keep an older value. The
simulation SoC always has it; nothing for the board does.

**The reference model** (`ref/rv32_ref.c`, `+soc=1`): the engine as a
device, about 90 lines written from "What it computes" above and from the
Python model of `scripts/npu_test.py`. A command is done the moment it is
started.

**The operating system** (`os/kernel/npu.c`; `docs/OS.md`, "The neural
engine"): the system call `npu(cmds, n)` carries out a list of copies and
products. A program never gives the engine an address: the kernel has
the engine copy to or from a page of its own and moves that page to or
from the program's memory itself.

**Tests** (`make npu-soc-test`, in `make check-long` for both cores;
`make q-npu-soc`, the same without the demo on Icarus Verilog, in `make
check` for both):

- `sw/nputest` on the model and on the RTL on both simulators: the
  registers, read twice (a read changes nothing, the cycle counter
  included); all of A copied there and back while the processor works in
  RAM; the processor reading what the engine wrote over words it had just
  written and read, four times; a reservation (`lr.w`) ended by the
  engine's write to that word, and not by one to its neighbour or by the
  engine's read of it; bus errors (the UART, the pixels, below RAM, a
  copy over the end of RAM), a write outside RAM that must not land in
  the word of RAM with the same low address bits, and unknown commands;
  the GPU drawing a picture from RAM while the engine copies, twice: the
  second list only copies the picture, so that the GPU's reads and the
  engine's writes fall in the same cycles (the first fills the screen
  first, which outlasts the engine's copy).
- `sw/npudemo` (the 64 digits, the processor's and the engine's outputs
  compared) on the SoC on both simulators and on the model
  (`scripts/npu_demo.py --on soc|ref`).
- The kernel test "the neural engine" (`os/user/ktest.c`: two products
  against the same sums made by the program, a copy of two pages there
  and back, and fifty-odd lists the kernel must refuse, among them the ones that would take the engine too long) and the session
  `npu` (`os/bin/digits.c`: the 64 digits through the system call), with
  the operating system's other tests.
- `digits -d PICTURE` (ROADMAP W3, part 3; 2026-12-16) reads one digit
  given on the command line: 256 pixels of four bits packed into 171
  characters, as the web page's drawing box types them. It prints the
  picture, the digit the engine reads, its second guess, and whether the
  processor's arithmetic agrees in all ten outputs. In the session `npu`
  on the model and the RTL, and drawn with the mouse in `make web-test`
  (`web/README.md`, "The drawing box", with eleven injected faults).
  Nothing is claimed about how well the network reads digits drawn by
  hand: it learned from fonts.
- Injected bugs (run 2026-12-14, forty-seventh run): 16 in how the
  engine sits in the SoC (`socnpu_` in `tests/mutants.txt`, judged by
  `make q-npu-soc`; `scripts/run_mutants.py --match ^socnpu_`, and with
  `--ooo` on the out-of-order core) and 15 in the driver (`npu_` in
  `tests/os_mutants.txt`, judged by the kernel test on the model;
  `scripts/os_mutants.py --only npu_`). On the pipeline the first run
  caught 12 of the 16: the GPU and the engine granted the same cycle, a
  write outside RAM landing in RAM, the engine's reads shown to the
  processor as writes and a register read acting as a write all passed,
  and `sw/nputest` got the four cases above that now catch them: 16 of
  16. Of the driver's 16 the first run caught 13: one did not compile
  (corrected), a list that goes on after a failed command passed (the
  kernel test now has a command after the failing one and checks it was
  not carried out), and one cannot be seen with this engine and is off
  the list with the reason written there (the element step of a copy of
  O past its first page: O's 512 elements wrap, and a page is 1024
  words). 15 of 15.
  On the out-of-order core, with the test as it now is: 16 of 16.

## Not done

- Its clock: not known (no timing analysis). Its size, from `make
  npu-synth-stat` (yosys, generic 4-input LUTs, no DSP blocks, 2026-12-14):
  **28,649 LUT4 cells and 4,667 flip-flops**, plus its three memories (26
  KiB); most of the LUTs are the 64 multipliers and 64 32-bit adders. That
  is about three times the Tang Nano 9K's 8.6k LUTs; with an FPGA's DSP
  blocks the multipliers would leave the LUTs.
- A DMA with strides (to gather inputs without the processor), a
  double-buffered A (to load the next inputs while the grid works), and
  layers wider than the memories without the processor's help.
- Its region on a chip (with X7 or X8).
