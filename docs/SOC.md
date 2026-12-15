# The system on chip

`soc/rv32_soc.v` puts the core (`rtl/`) together with memory and a few
devices. The Tang Nano 9K design (`fpga/tangnano9k/`, `docs/FPGA.md`) is
this SoC with 32 KiB of RAM and the boot ROM, plus pins, clock and reset;
its second variant adds the framebuffer and an HDMI output.

## Memory map

| Address | Size | What | File |
|---|---|---|---|
| `0x0001_0000` | 1 KiB | boot ROM with the UART bootloader, only if `BOOT_ROM` = 1; the core then starts executing here. Instruction fetches only | `soc/soc_bootrom.v` |
| `0x0200_0000` | 64 KiB | timer and software interrupt (CLINT layout) | `soc/soc_timer.v` |
| `0x1000_0000` | 16 bytes | UART | `soc/soc_uart.v` |
| `0x1001_0000` | 8 bytes | GPIO | in `soc/rv32_soc.v` |
| `0x1002_0000` | 4 bytes | size of the disk in bytes, read only; 0 if there is none | in `soc/rv32_soc.v` |
| `0x2000_0000` | 4 bytes per pixel | framebuffer, only if `VIDEO` = 1 | `soc/soc_video.v` |
| `0x2002_0000` | 128 bytes | video registers and palette, only if `VIDEO` = 1 | `soc/soc_video.v` |
| `0x2004_0000` | 16 bytes | the GPU's registers, only if compiled with `SOC_GPU` (simulation only) | `gpu/rtl/gpu.v` |
| `0x2005_0000` | 64 bytes | the neural engine's registers, only if compiled with `SOC_NPU` (simulation only) | `npu/npu.v` |
| `0x3000_0000` | up to 64 MiB | the disk's contents, only if `DISK` = 1: a memory outside the SoC | ports `disk_*` of `soc/rv32_soc.v` |
| `0x8000_0000` | `RAM_WORDS` x 4 bytes | RAM; the core starts executing here unless there is a boot ROM | `soc/soc_ram.v` |

An access anywhere else, or to an address in a device's range where there is
no register, gets a bus error, which the core turns into an access fault
(`mcause` 1, 5 or 7). Registers are 32 bits wide and are accessed as words;
byte strobes are honoured where a register has more than one byte.

### Timer and software interrupt, `0x0200_0000`

| Offset | Register | |
|---|---|---|
| `0x0000` | `msip` | bit 0: software interrupt request (`mip.MSIP`) |
| `0x4000`, `0x4004` | `mtimecmp` | 64 bits, low word first; resets to all ones |
| `0xbff8`, `0xbffc` | `mtime` | 64 bits, counts clock cycles, writable |

The timer interrupt request (`mip.MTIP`) is `mtime >= mtimecmp`. To arm the
timer without a spurious interrupt, write the high word of `mtimecmp` first
when moving it down, as `sw/hello/hello.c` does.

### UART, `0x1000_0000`

8 data bits, no parity, one stop bit.

| Offset | Register | |
|---|---|---|
| `0x0` | `TXDATA` | write: send the low byte if the transmitter is free (a write while it is busy is ignored). Read: bit 31 = busy |
| `0x4` | `RXDATA` | read: bit 31 = empty, bit 30 = overrun, bits 7:0 = the received byte. Reading takes the byte and clears overrun |
| `0x8` | `DIV` | clock cycles per bit, minus one, 16 bits, for both directions. Resets to the `UART_DIV` parameter (233: 27 MHz / 115200) |
| `0xc` | `CTRL` | bit 0: request the external interrupt (`mip.MEIP`) while a received byte is waiting |

The receiver holds a single byte: one that arrives while another is still
waiting is lost and sets the overrun bit, and one without a stop bit is
dropped. That is enough for a person typing, and for the bootloader, which
does nothing but read while a program arrives: at 115200 baud a byte takes
2,340 clock cycles and its loop a few dozen.

### GPIO, `0x1001_0000`

| Offset | Register | |
|---|---|---|
| `0x0` | outputs | bits 5:0, read/write; meant for the six LEDs |
| `0x4` | inputs | bits 1:0, read only, synchronised; meant for the two buttons |

### Disk, `0x1002_0000` and `0x3000_0000`

The disk is memory that keeps its contents without power: the words at
`0x3000_0000`, as many bytes as the register at `0x1002_0000` says, read
and written like RAM (a word a cycle, byte strobes honoured). An access
beyond its size is a bus error. The memory itself is outside the SoC,
behind the ports `disk_en`, `disk_addr`, `disk_wstrb`, `disk_wdata`,
`disk_rdata` (the word asked for, one cycle later) and `disk_bytes`. With
`DISK` = 0, the default, the size register reads 0 and nothing is at
`0x3000_0000`; the board designs are built that way and tie the ports off.

So far the disk exists in simulation only. `tb/tb_soc.v` is the memory, and
the reference model has the same device (`+soc=1`); both take

| | |
|---|---|
| `+disk=<file>` | the disk's contents at the start (the testbench: hex words; the model: the raw image) |
| `+disk_out=<file>` | where to write the contents when the run ends, however it ends |
| `+disk_cut=<n>` | end the run right after the n-th word written to the disk: a power loss in the middle of a change |
| `+disk_cut_block=<b>` | with `+disk_cut`: count only words written to 1 KiB block b |

and report `disk_writes=` in their `RESULT` line. A disk for a board (an
SD card over SPI) is roadmap S7; it would be a device one waits for, not
memory.

### Video, `0x2000_0000` and `0x2002_0000`

Only with the parameter `VIDEO` = 1 (the HDMI build for the board, and the
simulation testbench `tb/tb_soc.v`). A framebuffer of 160 x 120 pixels of
four bits, shown through a palette of sixteen colours, each pixel four by
four screen pixels in the middle of a 720 x 480 picture, black to the left
and right. The mode is CEA-861's 720x480p at 59.94 Hz, whose pixel clock is
27 MHz: the SoC's clock is the pixel clock, 858 x 525 = 450,450 clock
cycles per frame.

| Address | | |
|---|---|---|
| `0x2000_0000` + 4 x (y x 160 + x) | pixel | bits 3:0, read/write. One pixel per word: a pixel is one store, and the memory needs no byte enables (which the open tools cannot be trusted with on this FPGA, `docs/FPGA.md`). The word after the last pixel is a bus error |
| `0x2002_0000` | `FRAME` | read only: frames shown so far; counts when the beam leaves the last line of the picture |
| `0x2002_0004` | `STATUS` | read only: bit 0 = vertical blanking (45 lines, 38,610 clock cycles, in which nothing of the framebuffer is shown) |
| `0x2002_0008` | `SIZE` | read only: width in bits 15:0, height in bits 31:16 |
| `0x2002_0040` + 4 x i | `PALETTE` i | write only (reads give 0): the colour of pixel value i = 0..15, red in bits 11:8, green in 7:4, blue in 3:0. **Not reset:** set all sixteen before showing anything |

Nothing between these registers exists (bus error). There is one buffer and
no page flipping: what a program writes is on the screen the next time the
beam passes. A program that redraws everything can avoid tearing by drawing
into its own memory and copying the whole picture when vertical blanking
starts; the copy stays ahead of the beam (`plat_blit` in
`sw/demo/plat_soc.c`).

`sw/common/video.h` has the addresses. `sw/fbtest` exercises all of it;
`make video-test` runs it and checks the frames a monitor would see
(`scripts/run_video.py`). `sw/demo` is the showpiece; `make demo`
(`scripts/demo.py`) regenerates its frames from simulation and compares each
with the same program compiled for the host. A program says "this picture is
complete" by sending a form feed (0x0c) on the UART; the testbenches then
record the next frame from the video signals (`tb/video_capture.v`), and a
terminal ignores it. The reference model has the framebuffer, the
registers and the palette too (not the picture's timing: `FRAME` and
`STATUS` follow its count of instructions) and writes them to a file at
each form feed (`+frames`); the operating system's picture tests compare
the two (`docs/OS.md`, "Pictures").

The video outputs of the SoC are 8 bits per colour (each 4-bit palette
channel repeated), `vid_hsync` and `vid_vsync` (active low) and `vid_de`.
Turning them into a DVI signal is the board's business
(`fpga/tangnano9k/tn9k_video_top.v`).

### GPU, `0x2004_0000`

Only if the SoC is compiled with the macro `SOC_GPU` defined (and with
`VIDEO` = 1): the simulation testbench `tb/tb_soc.v` is, the board designs
are not. It is a macro and not a parameter so that a build without it
reads exactly the source it read before the GPU existed: a parameter set
to 0 left the logic the same but made synthesis and place and route come
out differently for the board (thirteenth run: one fallback design missed
its timing that way). `scripts/soc_gpu_inert.py`, in `make lint`, checks
that nothing of the GPU is outside the macro. `docs/GPU.md`
describes the unit and its commands.

| Address | | |
|---|---|---|
| `0x2004_0000` | `CTRL` | write (the low byte): bit 0 starts the list at `LIST`, bit 1 stops. Read: bit 0 busy, bit 1 error, bit 2 stopped |
| `0x2004_0004` | `LIST` | address of the command list, in RAM; bits 1:0 read as 0 |
| `0x2004_0008` | `PC` | read only: the next word of the list |
| `0x2004_000c` | `COUNT` | read only: pixels written since the start |

How it shares the machine with the processor:

- **RAM.** The GPU reads its lists and textures through the RAM's data
  port in cycles in which the processor makes no request on the data bus.
  The processor has priority and never waits for it; a program that used
  the data bus in every cycle would hold the GPU up for as long (the core
  cannot do that for long: a load is followed by at least the fetch of the
  next instruction's operands, but nothing here measures the worst case).
  The GPU reads RAM and nothing else: a list or a texture at any other
  address is its error, also at the disk's addresses.
- **The framebuffer.** While the GPU is busy the framebuffer's processor
  port is the GPU's, and **a request of the processor for a pixel waits**
  (`dbus_req_ready` low) until the GPU is done: up to a million clock
  cycles for the largest copy, in which the processor does nothing, takes
  no interrupt and cannot write the stop bit. A program that wants to stay
  responsive asks `CTRL` before it touches pixels. The video registers and
  the palette are not affected.
- The addresses in lists are physical. Under the operating system a list
  from a user program has to be checked by the kernel before it reaches
  `LIST`.

In the reference model (`+soc=1`) the GPU is `gpu/model/gpu_model.c` behind
the same registers and draws a whole list the moment it is started: `CTRL`
never reads busy or stopped there. `sw/gputest` uses all of this; `make
gpu-soc-test` (`scripts/gpu_soc_test.py`) runs it on both and compares its
output and its pictures.

### Neural engine, `0x2005_0000`

Only if the SoC is compiled with the macro `SOC_NPU` defined (roadmap
X14): the simulation testbench is, the board designs are not, and
`scripts/soc_gpu_inert.py` checks that nothing of it is outside the macro,
as for the GPU. `docs/NPU.md` describes the engine, its sixteen registers
(words 0 to 13 are used) and its commands. In the SoC:

- The registers are written and read as words: a write of any size takes
  all 32 bits of the bus's data.
- The engine reads and writes RAM, and only RAM, through the RAM's data
  port in the cycles in which the processor does not use the bus; if the
  GPU asks in the same cycle, the GPU goes first. The processor never
  waits for it. An address that is not RAM is its bus error (`CTRL` bit 2;
  the command ends there, what it copied before stays copied), and a write
  there changes nothing.
- A word the engine writes is shown to the processor (to every core, with
  `SOC_MP`) the way another core's write is, on the core's `mp_snoop_*`
  inputs: a reservation on the word ends, and the out-of-order core drops
  the word from its caches and repeats loads that used it. So what a
  program reads after `CTRL` says done is what the engine wrote. A program
  that reads or writes memory the engine is still copying gets one or the
  other, as with any two writers.
- The addresses are physical. Under the operating system a program never
  gives the engine one (`docs/OS.md`, "The neural engine").

In the reference model (`+soc=1`; `+npu=0` leaves it out) the engine is
part of `ref/rv32_ref.c`, written from `docs/NPU.md`: a command is carried
out the moment it is started, `CTRL` never reads busy, and `CYCLES` counts
what the command takes on a bus that grants at once. There a register
changes in the bytes that are written, which is the same for words.
`sw/nputest` uses all of this and `make npu-soc-test` runs it and
`sw/npudemo` on the model and on the RTL on both simulators.

## Buses and timing

The core's two buses (`docs/ARCHITECTURE.md`, "Bus protocol") go straight to
the devices. Everything is always ready and answers in the cycle after the
request, which is block-RAM timing; so the SoC never makes the core wait
(with one exception that exists only with the GPU: a request for a pixel
while the GPU draws, above).
The instruction bus reaches RAM and, if there is one, the boot ROM; the
data bus does not reach the ROM (a load from it is an access fault).
Interrupts: the timer block drives
`irq_timer` and `irq_software`; the UART's receive interrupt is
`irq_external`.

RAM is four arrays of bytes, one per byte lane, each with two ports (the
instruction port reads, the data port reads and writes), read synchronously
and never reset. yosys infers Gowin block RAM from it: 16 blocks for 32 KiB.
Three rules follow from what is known to work on the board (`docs/FPGA.md`,
"Block RAM"; the header of `soc/soc_ram.v` has them in full):

- Both ports read in every cycle; there is no read enable, and read data is
  only meaningful in the cycle after the request it belongs to.
- A byte lane that is being written keeps its previous read data.
- If the instruction port reads the word the data port is writing in the
  same cycle, the result is undefined (in simulation: deliberately wrong).

Two other memories with the same ports exist for the fallback designs
(`RAM_KIND`): `soc_ram_banks.v`, which splits each lane into banks of 2,048
bytes so that every block RAM is 8 bits wide, and `soc_ram_lut.v`, which
uses no block RAM. For the processor all three behave alike.

The boot ROM is two arrays of 16-bit words, for the same reason, with its
contents read from two hex files that `scripts/build_boot.py` writes from
`sw/boot/boot.S`.

## Parameters

| Parameter | Default | |
|---|---|---|
| `RAM_WORDS`, `RAM_AW` | 4096, 12 | RAM size in words, and address bits to match (16 KiB) |
| `UART_DIV` | 233 | reset value of the UART divider |
| `PMP_ENTRIES` | 0 | passed to the core |
| `MUL_FAST` | 0 | passed to the core: the iterative multiplier |
| `MUL_BITS` | 4 | passed to the core: the iterative multiplier does four bits per cycle |
| `RVC` | 1 | passed to the core: the C extension, so programs may be compiled to compressed code (`-march=rv32imac`) |
| `BPRED` | 1 | passed to the core: static branch prediction |
| `SUPERVISOR` | 0 | passed to the core: 1 gives it supervisor and user modes and Sv32 paging, for the operating system (`docs/OS.md`). The SoC's own interrupts stay machine interrupts (timer, software, UART); firmware in machine mode hands them to a kernel. Used in simulation only so far, with `PMP_ENTRIES` = 4 and 4 MiB of RAM |
| `DISK` | 0 | 1: the `disk_*` ports lead to a disk (above). Simulation only |
| `BOOT_ROM` | 0 | 1: the boot ROM exists and the core starts in it. 0: the core starts at the beginning of RAM, which a testbench has filled |
| `BOOT_AW` | 8 | address bits of the boot ROM: 2^8 words, 1 KiB |
| `RAM_KIND` | 0 | how RAM is built: 0 `soc_ram.v` (the design), 1 `soc_ram_banks.v` (blocks of 2,048 x 8), 2 `soc_ram_lut.v` (LUT RAM, at most 128 words). 1 and 2 are for the fallback designs of `docs/FPGA.md` |
| `BOOT_LOGIC` | 0 | 1: the boot ROM is built from LUTs (`soc_bootrom_logic.v`), for the fallback without block RAM |
| `VIDEO` | 0 | 1: the framebuffer and video timing exist. The clock must then be the pixel clock of the video mode |
| `FB_W`, `FB_H`, `FB_AW`, `FB_SCALE` | 160, 120, 15, 4 | framebuffer size, address bits (`FB_W` x `FB_H` <= 2^`FB_AW`, at most 15), and how many screen pixels a pixel is wide and high |
| `H_ACTIVE`, `H_FP`, `H_SYNC`, `H_BP`, `V_ACTIVE`, `V_FP`, `V_SYNC`, `V_BP` | 720, 16, 62, 60, 480, 9, 6, 30 | the video mode: picture, front porch, sync pulse, back porch, in pixels and lines |
| `BOOT_LO`, `BOOT_HI` | `build/boot/boot_lo.hex`, `boot_hi.hex` | the ROM's contents, low and high 16 bits of each word; relative to where the simulator or yosys is started, which is the repository root |

The core parameters default to the small configuration, which is the one
the board uses; `docs/FPGA.md` has its size and speed after place and
route.

## Software

`sw/common/` has what a C program needs: `crt0.S` (stack, trap entry, clear
`.bss`, call `main`), `link.ld`, `soc.h` (register addresses, CSR access)
and `libc.c` (`putchar`, `puts`, a small `printf`, `memcpy`, `memset`,
`strlen`, `strcmp`, `strcpy`, `exit`). There is no heap, and no input
functions: `sw/echo/echo.c` reads the UART register directly.

A trap or interrupt calls `trap_handler(mcause, mepc, mtval)`, which returns
the address to resume at. `libc.c` has a default that prints the three values
and stops; a program can define its own.

`exit()` prints `[exit <code>]` and then sends the byte 0x04. The simulation
testbench (`tb/tb_soc.v`) receives the UART line like a terminal would,
prints what arrives, and stops at that byte. It runs the UART at 4 clock
cycles per bit to keep simulations short.

```
make soc-test                           # build sw/hello and sw/echo, run them on both simulators, compare the output
scripts/run_soc.py hello -v             # one of them on Verilator, showing the output
```

`make bench` runs Dhrystone (`sw/dhrystone/`: the unmodified source from
`third_party/riscv-tests/benchmarks/dhrystone` plus a small `port.c` and
stand-in headers) and prints its score; `scripts/bench.py` explains how the
score is computed. It then runs CoreMark (`sw/coremark/`: the port, with
the unmodified benchmark in `third_party/coremark`) and the small
benchmarks listed in
`sw/rvbench/benchmarks.txt`, which share one build recipe
(`scripts/run_soc.py rvbench:qsort -v` runs one of them).

A program lives in `sw/<name>/` (`*.c`, `*.S`) with the UART output it must
produce in `expected.txt` and, optionally, the final LED value in
`expected_leds.txt`, and what the testbench should type on the UART in
`uart_in.txt` (format in `tb/tb_soc.v`). In `expected.txt`, `<n>` stands for any decimal number
and `<x>` for any hex number. `build.txt` can add sources, include
directories and compiler flags (`scripts/run_soc.py` describes it).
