#!/usr/bin/env python3
"""Prove that 'make formal' can fail: inject bugs from tests/mutants.txt into
a copy of the RTL and run riscv-formal checks on it.

Usage: scripts/formal_mutants.py [<mutant>=<regex of jobs> ...]

Without arguments the list below is used: for each mutant the checks that
ought to notice it. A full formal run per mutant would take eight minutes, so
each one is tried on the checks named (scripts/formal.py --only). Prints,
per mutant, which of those jobs gave the wrong verdict for a correct core,
which is what catching means here. Exits non-zero if a mutant marked as
expected to be caught is not.

The last entries are bugs that these checks cannot see, to show where the
proof ends: they are expected to pass, and it is an error if they do not
(the list would then be out of date).

Not part of 'make check' (about five minutes). rtl/ is never modified.
"""
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_mutants  # noqa: E402

ROOT = run_mutants.ROOT
# mutant, jobs to run, expected to be caught
DEFAULT = [
    ("sub_as_add", r"^insn_(sub|c_sub)$", True),
    ("sra_as_srl", r"^insn_(sra|srai|c_srai)$", True),
    ("blt_unsigned", r"^insn_blt$", True),
    ("jalr_keeps_bit0", r"^insn_jalr$", True),
    ("lb_zero_extends", r"^insn_lb$", True),
    ("branch_imm_bit11", r"^insn_(beq|bne)$", True),
    ("x0_writable", r"^(insn_addi|reg)$", True),
    ("no_wb_forward_rs1", r"^(reg|insn_add)$", True),
    ("forward_priority", r"^(reg|insn_add)$", True),
    ("no_load_use_stall", r"^(reg|insn_add)$", True),
    ("load_use_not_for_jalr", r"^(reg|insn_jalr)$", True),
    ("branch_no_flush", r"^(pc_fwd|insn_beq)$", True),
    # Outside what these checks look at:
    # The instruction checks take the read data from the retire port; how it
    # got there from the bus is not checked (riscv-formal's bus checks are
    # not set up). Simulation compares it with the reference model.
    ("split_load_high", r"^insn_lw$", False),
    ("ecall_ebreak_swapped", r"^(insn_add|reg|pc_fwd)$", False),   # mcause: no CSR checks
    ("bp_all_branches", r"^(insn_beq|pc_fwd)$", False),            # costs cycles, changes no result
]


def main():
    todo = DEFAULT
    if len(sys.argv) > 1:
        todo = [(a.split("=", 1)[0], a.split("=", 1)[1], True) for a in sys.argv[1:]]
    mutants = {m["name"]: m for m in run_mutants.parse(ROOT / "tests/mutants.txt")}
    wrong = 0
    for name, jobs, expect in todo:
        m = mutants[name]
        work = ROOT / "build/formal/mutants" / name
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(ROOT / "rtl", work / "rtl")
        target = work / Path(m["file"])
        text = target.read_text()
        for old, new in m["edits"]:
            if text.count(old) != 1:
                sys.exit(f"error: mutant {name} does not apply")
            text = text.replace(old, new)
        target.write_text(text)
        r = subprocess.run([sys.executable, str(ROOT / "scripts/formal.py"), "--rtl", str(work / "rtl"),
                            "--work", str(work), "--only", jobs], capture_output=True, text=True)
        bad = re.findall(r"^  BAD  (\w+): (\w+)", r.stdout, re.M)
        if "Formal (" not in r.stdout:
            sys.exit(f"error: the run for {name} did not complete:\n{r.stdout[-500:]}{r.stderr[-500:]}")
        caught = bool(bad)
        ok = caught == expect
        wrong += not ok
        print(f"  {'CAUGHT  ' if caught else 'not seen'} {name:24} "
              f"{'by ' + ', '.join(b[0] for b in bad) if caught else 'by ' + jobs:40} "
              f"({m['desc']}){'' if ok else '   <-- NOT AS EXPECTED'}", flush=True)
        shutil.rmtree(work, ignore_errors=True)
    n = sum(1 for t in todo if t[2])
    print(f"Formal mutants: {len(todo)} tried; {n} expected to be caught, {len(todo) - n} expected to be "
          f"invisible to these checks; {wrong} not as expected")
    sys.exit(1 if wrong else 0)


if __name__ == "__main__":
    main()
