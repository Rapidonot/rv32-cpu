# Architecture

This describes the core as it is in `rtl/` now. It is updated with every
change to the design; `PROGRESS.md` has the history.

Current state: RV32I, five-stage pipeline, no CSRs or trap handling yet
(milestone M3), no M/A/C extensions yet.

## Files

| File | Contents |
|---|---|
| `rtl/rv32_core.v` | The pipeline: stage registers, hazards, forwarding, branch resolution, data-bus master, retire (RVFI-style) outputs |
| `rtl/rv32_fetch.v` | Instruction-bus master and the two-entry fetch buffer |
| `rtl/rv32_decode.v` | Combinational decoder: instruction word to control signals and immediate |
| `rtl/rv32_alu.v` | ALU selected by funct3 |
| `ref/rv32_ref.c` | The golden model the RTL is compared against. Shares nothing with the RTL |

## Pipeline

```
             IF                ID                 EX                  MEM               WB
       +-------------+   +-------------+   +----------------+   +--------------+   +-----------+
       | fetch_pc    |   | decode      |   | forward muxes  |   | wait for     |   | write rd  |
  +--->| ibus request|-->| read rs1/rs2|-->| ALU, compare   |-->| dbus response|-->| retire    |
  |    | (address)   |   | (WB bypass) |   | branch target  |   | align load   |   | (rvfi_*)  |
  |    +-------------+   +-------------+   | dbus request   |   +--------------+   +-----------+
  |           ^   instruction ^            +----------------+        |                  |
  |           |   arrives     |               ^    ^   |             |                  |
  |           |   from ibus   | load-use      |    +---|-------------+  forward         |
  |           |               | stall         +--------|--------------------------------+
  |           |               +------------------------+ (EX holds a load that ID needs)
  +-----------+-------------------------------------- flush + new pc (jump leaves EX)
```

| Stage | What happens | Registers at its input |
|---|---|---|
| IF | `rv32_fetch` puts `fetch_pc` on the instruction bus | `fetch_pc`, `pending*` |
| ID | The instruction arrives from the bus (or the fetch buffer). Decode; read the register file, bypassing the value WB is writing in this cycle | none: the bus response or fetch buffer is the IF/ID register |
| EX | Forward operands from MEM and WB. ALU. Branch decision and target. Detect misaligned targets and addresses. Issue the data-bus request | `ex_*` |
| MEM | Wait for the data-bus response; select and extend load data. A bus error turns the instruction into a trap | `mem_*` |
| WB | Write the register file. The instruction retires and appears on `rvfi_*` | `wb_*` |

There is no separate IF/ID register for the instruction: with a
synchronous-read memory the word arrives a cycle after its address, so the
memory's own output register plays that role and the pipeline is five stages
deep, not six. The fetch buffer holds instructions only when ID cannot take
them.

### Hazards

- **Forwarding.** EX takes each operand from MEM if the instruction there
  writes that register (and is not a load), else from WB, else from the value
  read in ID. ID itself bypasses the value WB is writing.
- **Load-use.** Load data exists only at the end of MEM. If EX holds a load
  and the instruction in ID reads its destination, ID waits one cycle; the
  value is then forwarded from WB. Cost: one cycle.
- **Control.** Fetch always continues at pc+4 (predict not-taken). Jumps and
  taken branches are resolved in EX; when one leaves EX the fetch unit is
  flushed and restarted at the target in the same cycle. Cost: two cycles per
  taken branch or jump.
- **FENCE.I** flushes the same way, to pc+4, so instructions fetched before
  an older store are fetched again.
- **Stalled EX.** When EX has to wait (the data bus is not ready) while MEM
  and WB move on, the values it was being forwarded would be lost. A stalled
  EX therefore copies its forwarded operands into its own operand registers
  every cycle.

Measured: 1.15 cycles per instruction over the 200 random programs of
`make random` (202,895 cycles for 176,419 instructions, no wait states). This
is a number for random code with many taken branches, not a benchmark score;
benchmarks arrive with M5.

### Stage movement

Each stage advances only if the next one can take its instruction:

```
mem_advance = MEM holds no access, or its response is here
ex_advance  = mem_advance and (EX has no request, or the request is accepted)
id_advance  = ex_advance and no load-use stall
```

EX issues its data-bus request only in a cycle in which `mem_advance` is true.
That guarantees a request is made exactly once per instruction and that at
most one response is outstanding.

## Bus protocol

The core has two masters with the same protocol: `ibus_*` (read only) and
`dbus_*`.

| Signal | Direction | Meaning |
|---|---|---|
| `req_valid` | out | A request is offered |
| `req_ready` | in | The request is accepted in this cycle |
| `req_addr` | out | Byte address. On the data bus always a multiple of 4 |
| `req_wdata` | out | (data bus) write data, already shifted into its byte lanes |
| `req_wstrb` | out | (data bus) byte lanes to write; `0000` means read |
| `rsp_valid` | in | The response to the oldest accepted request; one cycle |
| `rsp_rdata` | in | Read data, valid with `rsp_valid` |
| `rsp_err` | in | The access failed (no device at that address); valid with `rsp_valid` |

Rules:

1. A request is transferred in a cycle where `req_valid` and `req_ready` are
   both high.
2. Every accepted request gets exactly one response, at least one cycle
   later. `rsp_rdata` and `rsp_err` mean nothing outside that cycle. A synchronous-read block RAM answers in the next cycle; slower
   devices may take as long as they need.
3. The core never has more than one request outstanding per bus: it does not
   even offer a request while it waits for a response. It may offer the next
   request in the same cycle the previous response arrives.
   That is what gives one instruction per cycle from a block RAM.
4. A slave may hold `req_ready` low for any number of cycles. `req_ready` and
   `rsp_valid` must not depend combinationally on `req_valid`.
5. On the data bus a request, once offered, stays unchanged until accepted.
   On the instruction bus the address may change while `req_ready` is low (a
   jump was resolved in the meantime); only the accepted address counts.
6. Writes carry no data in the response; `rsp_err` on a write means the write
   did not happen.

Accesses are always naturally aligned: a misaligned load or store traps in EX
and never reaches the bus.

The testbench (`tb/tb_top.v`) implements this protocol over one RAM array.
With `+stall=<seed>` it holds `req_ready` low one cycle in four and delays
responses by up to three cycles, from an LFSR so that both simulators see the
same sequence. `make stall` reruns every test that way and requires identical
retire traces.

## Traps (until M3)

There are no CSRs and no trap handler yet. An instruction that cannot be
executed is marked as a trap with a cause (numbered as in `mcause`) and
carried to WB with no effect on registers or memory:

| Cause | Detected in |
|---|---|
| 1 instruction access fault (`ibus` error) | ID |
| 2 illegal instruction (includes ECALL, EBREAK, CSR for now) | ID |
| 0 instruction address misaligned (jump target not a multiple of 4) | EX, on the jump |
| 4 / 6 load / store address misaligned | EX |
| 5 / 7 load / store access fault (`dbus` error) | MEM |

When the trap is found, everything younger is discarded and fetching stops;
everything older retires normally. The trapping instruction then appears once
on the retire port with `rvfi_trap` set, and the core raises `trap` and
stops. M3 will replace "stop" with a jump to the trap vector.

## Retire port

`rvfi_*` follows the RISC-V Formal Interface in spirit (the full RVFI port
comes with M8): one cycle per retired instruction, with its pc, the next pc,
the register written, and the memory access. The testbench writes these as a
trace; `ref/rv32_ref.c` writes the same trace; `scripts/difftest.py` compares
them. The testbench also checks that every data-bus request corresponds, in
order, to a retired load or store, so an instruction that does not retire
cannot touch memory unnoticed.

## Decisions to revisit

- **Register file.** 32 x 32 flip-flop array with two combinational read
  ports. Whether this maps to Gowin distributed RAM or should become a
  block RAM with synchronous read is to be measured in M9 (`make synth`).
- **Redirect path.** The branch target goes from the EX comparator straight
  to the instruction-bus address in the same cycle. If that limits fmax on
  the GW1NR-9 it can be registered at the cost of a third penalty cycle.
- **Branch prediction** is M7; the fetch unit will be reworked then.
