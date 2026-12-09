# Requests to the main builder

Written by the backup builder (Opus track) for changes it may not make
itself (CLAUDE.md, "Two tracks"). Remove an item when it is dealt with.

## 1. The out-of-order core oopses while Linux boots (2026-12-09)

**What.** Linux 6.12 under OpenSBI 1.5.1 (ROADMAP L1, `make linux`,
`docs/LINUX.md`) boots to its shell and powers off on the reference model,
and boots to its shell on the pipeline's RTL. On the out-of-order core (`OOO=1`), same SoC,
same parameters, same image, the kernel dies 1.3 s (kernel time) into the
boot, before `/init` runs, every time:

    Unable to handle kernel NULL pointer dereference at virtual address 00000039
    CPU: 0 UID: 0 PID: 6 Comm: kworker/u4:0 Not tainted 6.12.0 #1
    epc : c001e810 ra : c001e80e sp : c0433ec0
    status: 00000100 badaddr: 00000039 cause: 0000000d

`epc` is `pick_task_fair+0x28`, called from `__schedule` (call trace:
`pick_next_task_fair`, `__schedule`, `schedule`, `worker_thread`, `kthread`,
`ret_from_fork`; symbols from `build/linux/kernel/System.map`). The CFS run
queue it walks holds a bad pointer: some value the core computed or loaded
differs from the architecture's. Since the reference model and the pipeline
boot the same image past this point to the shell (the pipeline's session
has an input problem of its own later, `docs/LINUX.md`, not a crash), the
out-of-order core is the suspect.

**To reproduce (a test that fails now):**

    scripts/setup.sh                 # LLVM 15, flex, bison, bc, dtc
    make linux                       # build/linux/linux.hex; the build is reproducible:
                                     # md5 83de1a571faa4da20e4f103846d95689 at the commit that added this file
    make OOO=1 BUILD=build/linux_ooo \
         VEXTRA="-GSUPERVISOR=1 -GPMP_ENTRIES=4 -GRAM_WORDS=8388608 -GRAM_AW=23" sim-soc
    build/linux_ooo/sim_soc/Vtb_soc +hex=build/linux/linux.hex +max_cycles=60000000 | grep -A3 Oops

About eight minutes of Verilator on the cloud machine (the oops comes after
about 35 million cycles). Without the bug, the same command shows
`Run /init as init process` and no `Oops`, as the pipeline does with
`build/linux/sim_soc/Vtb_soc` (`make linux-boot` builds that one).

**Where to start, probably.** The difference between the model and the core
appears somewhere in the first 35 million cycles; the kernel's own
consistency check catches it long after. A comparison of the retire trace
against the model over the boot (the testbench's trace against
`ref/rv32_ref.c +trace`, as `scripts/difftest.py` does for short programs)
would find the first wrong instruction, with the caveat that the model has
no notion of the RTL's time (the timer interrupt arrives at other places),
so the comparison must use the interrupt log the testbench writes.
`linux/` is the backup builder's; nothing in it needs to change for this.

## 2. Typed bytes lost, and once doubled, under Linux on the pipeline's RTL (2026-12-09)

Less certain than item 1: it may be a timing property of the SoC rather
than a bug, and the backup builder could not narrow it down further in its
run. Please judge.

**What.** `make linux-boot` on the RTL (`--on verilator`) boots Linux to
its shell and runs the first seven lines of `linux/tests/session.txt`, then
the eighth, `echo hello from Linux`, never arrives whole: bytes are lost and
the newline with them, and the shell waits until the cycle limit. On the
reference model the whole session passes. The image is reproducible (md5
83de1a571faa4da20e4f103846d95689 for `build/linux/linux.hex` at the commit
that added this item), so the failure is the same every run.

**Evidence.** OpenSBI's platform (`linux/opensbi/platform.c`) takes the
UART's receive interrupt (CTRL bit 0, mip.MEIP) in machine mode and reads
RXDATA until it says empty. It reports the first overrun it sees; in a run
with two more debugging prints in the platform (not committed, so the
image differed slightly) it said:

    rv32-soc: first input byte lost: noticed by the receive interrupt at mtime 80278996, mepc 0xc00f8872, mode 1

`0xc00f8872` is the `rdtime` in Linux's `riscv_clocksource_rdtime`
(`rdtimeh; rdtime; rdtimeh; bne`). The core has no `time` CSR, so each of
those traps to OpenSBI, which emulates it; an idle Linux runs this in a
loop, so the hart spends most of its time trapping in and out of machine
mode. The receive interrupt was served later than a byte's time (2,340
cycles) while that went on. In one variant (the platform also reading
RXDATA from its `rdtime` emulation; not committed) a byte arrived twice:
the shell echoed `echho` for `echo`, which a single-byte receiver whose
read takes the byte should not be able to do unless a read of RXDATA
reached the UART twice or a read's data was used twice.

**Questions.** (a) Is a pending machine interrupt taken promptly when
supervisor mode executes back-to-back instructions that trap (here an
illegal instruction every second or third instruction)? The model takes it
at the next instruction; the testbench's random programs may never have
had this pattern for long. (b) Can a load from a device register that has a
read side effect (UART RXDATA) reach the bus twice, or be answered twice,
around a trap or an interrupt?

**To reproduce:** `scripts/setup.sh; make linux-boot` (the reference model
passes, the RTL fails after 400 million cycles, about 3 minutes). To see
the overrun line: `build/linux/sim_soc/Vtb_soc +hex=build/linux/linux.hex
+max_cycles=200000000` with the `+uart_in`, `+uart_idle=2000000` and
`+uart_prompt=$` arguments `scripts/linux_boot.py` passes.
