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
