# The system on chip

`soc/rv32_soc.v` puts the core (`rtl/`) together with memory and a few
devices. This describes what is there now; it grows with milestone M5 and
becomes the Tang Nano 9K design in M9. The board top level, pins and clock
are not here yet.

## Memory map

| Address | Size | What | File |
|---|---|---|---|
| `0x0200_0000` | 64 KiB | timer and software interrupt (CLINT layout) | `soc/soc_timer.v` |
| `0x1000_0000` | 16 bytes | UART | `soc/soc_uart.v` |
| `0x1001_0000` | 8 bytes | GPIO | in `soc/rv32_soc.v` |
| `0x8000_0000` | `RAM_WORDS` x 4 bytes | RAM; the core starts executing here | `soc/soc_ram.v` |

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
dropped. That is enough for a person typing; loading programs over the UART
(the bootloader of M9) will want a FIFO or a faster reader.

### GPIO, `0x1001_0000`

| Offset | Register | |
|---|---|---|
| `0x0` | outputs | bits 5:0, read/write; meant for the six LEDs |
| `0x4` | inputs | bits 1:0, read only, synchronised; meant for the two buttons |

## Buses and timing

The core's two buses (`docs/ARCHITECTURE.md`, "Bus protocol") go straight to
the devices. Everything is always ready and answers in the cycle after the
request, which is block-RAM timing; so the SoC never makes the core wait.
The instruction bus reaches RAM only. Interrupts: the timer block drives
`irq_timer` and `irq_software`; the UART's receive interrupt is
`irq_external`.

RAM is four arrays of bytes, one per byte lane, each with two ports (the
instruction port reads, the data port reads and writes), read synchronously
and never reset, so that an FPGA tool can infer block RAM. Whether the Gowin
flow really does is for M9 to confirm.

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

The core parameters default to the small configuration because of what
`make synth-stat` says about size (PROGRESS.md, 2026-12-06).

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
