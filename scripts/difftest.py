#!/usr/bin/env python3
"""Compare two retire traces and report the first mismatch.

Usage: scripts/difftest.py <dut.trace> <ref.trace> [--elf prog.elf]

A trace has one line per retired or trapping instruction, sixteen hex fields:

    pc insn rd rd_wdata mem_addr rmask wmask mem_rdata mem_wdata next_pc
    trap cause tval csr_wen csr_addr csr_wdata

    rd, rd_wdata   register written (both 0 when none, or when rd is x0)
    mem_addr       byte address of the load/store, aligned or not (0 when none)
    rmask, wmask   bytes read / written: bit i stands for the byte at
                   mem_addr + i, so 1, 3 or f for a byte, half or word
    mem_rdata      the bytes read, little-endian, zero-extended
    mem_wdata      the bytes written, little-endian, zero-extended
    trap           1: the instruction trapped instead of executing. Then rd,
                   the memory fields and the csr fields are 0, next_pc is the
                   handler address, and cause/tval are what went into
                   mcause/mtval. insn is 0 if the fetch itself failed.
                   An interrupt is such a line too: pc is the instruction it
                   was taken on (it executes after the handler returns),
                   cause has bit 31 set, insn and tval are 0.
    csr_wen        1: a CSR instruction wrote CSR csr_addr with csr_wdata
                   (the value before the CSR's own masking of unwritable bits)

Both tb/tb_top.v (+trace=) and ref/rv32_ref.c (+trace=) write this format.
Exit status 0 when the traces are identical, 1 otherwise.
"""
import itertools
import sys

FIELDS = ["pc", "insn", "rd", "rd_wdata", "mem_addr", "rmask", "wmask",
          "mem_rdata", "mem_wdata", "next_pc", "trap", "cause", "tval",
          "csr_wen", "csr_addr", "csr_wdata"]


def result_key(line):
    """A RESULT line with the cycle count removed, for comparing outcomes."""
    return " ".join(t for t in line.split() if not t.startswith(("cycles=", "insns=")))


def compare(dut_path, ref_path, context=4):
    """Return None if identical, else a multi-line description of the first
    difference."""
    recent = []
    with open(dut_path) as fd, open(ref_path) as fr:
        for n, (d, r) in enumerate(itertools.zip_longest(fd, fr), 1):
            if d == r:
                recent = (recent + [d.rstrip()])[-context:]
                continue
            out = [f"first mismatch at retired instruction {n}:"]
            out += [f"      ok   {l}" for l in recent]
            out.append(f"      dut  {d.rstrip() if d else '<trace ended>'}")
            out.append(f"      ref  {r.rstrip() if r else '<trace ended>'}")
            if d and r:
                df, rf = d.split(), r.split()
                bad = [f"{name} dut={a} ref={b}"
                       for name, a, b in zip(FIELDS, df, rf) if a != b]
                out.append("      differs: " + ", ".join(bad))
            return "\n".join(out)
    return None


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    diff = compare(sys.argv[1], sys.argv[2])
    if diff:
        print(diff)
        sys.exit(1)
    print("traces identical")


if __name__ == "__main__":
    main()
