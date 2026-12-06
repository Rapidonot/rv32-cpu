#!/usr/bin/env python3
"""Count what a set of retire traces contains, to show what the random
programs really exercised.

Usage: scripts/trace_stats.py <trace>...      (e.g. build/random/*.verilator.trace)

Prints the number of trace lines, how many instructions were compressed (by
RV32C instruction), how many were at an address that is 2 mod 4, how many
32-bit instructions lay across a word boundary, the A-extension instructions
by kind (SC by outcome), and traps by cause.
"""
import collections
import sys

AMO = {0x00: "amoadd", 0x01: "amoswap", 0x02: "lr", 0x03: "sc", 0x04: "amoxor", 0x08: "amoor",
       0x0c: "amoand", 0x10: "amomin", 0x14: "amomax", 0x18: "amominu", 0x1c: "amomaxu"}


def cname(c):
    q, f3 = c & 3, c >> 13
    r, r2, b12 = (c >> 7) & 31, (c >> 2) & 31, (c >> 12) & 1
    if q == 0:
        return {0: "c.addi4spn", 2: "c.lw", 6: "c.sw"}.get(f3, "c.?")
    if q == 1:
        if f3 == 3:
            return "c.addi16sp" if r == 2 else "c.lui"
        if f3 == 4:
            k = (c >> 10) & 3
            return ["c.srli", "c.srai", "c.andi", ["c.sub", "c.xor", "c.or", "c.and"][(c >> 5) & 3]][k]
        return {0: "c.addi", 1: "c.jal", 2: "c.li", 5: "c.j", 6: "c.beqz", 7: "c.bnez"}[f3]
    if f3 == 4:
        if r2 == 0:
            return ("c.jalr" if r else "c.ebreak") if b12 else "c.jr"
        return "c.add" if b12 else "c.mv"
    return {0: "c.slli", 2: "c.lwsp", 6: "c.swsp"}.get(f3, "c.?")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    n = comp = odd = straddle = 0
    cinsn, amo, traps = collections.Counter(), collections.Counter(), collections.Counter()
    for path in sys.argv[1:]:
        for line in open(path):
            f = line.split()
            pc, insn, trap = int(f[0], 16), int(f[1], 16), f[10] == "1"
            n += 1
            if trap:
                cause = int(f[11], 16)
                kind = "interrupt" if cause >> 31 else f"exception {cause}"
                if cause == 2:
                    kind += " (16-bit word)" if insn & 3 != 3 else " (32-bit word)"
                traps[kind] += 1
                continue
            odd += pc & 2 != 0
            if insn & 3 != 3:
                comp += 1
                cinsn[cname(insn)] += 1
            else:
                straddle += pc & 2 != 0
                if insn & 0x7f == 0x2f:
                    name = AMO.get(insn >> 27, "?")
                    if name == "sc":
                        name += " (stored)" if f[6] != "0" else " (failed)"
                    amo[name] += 1
    print(f"{n} trace lines; {comp} compressed instructions; {odd} instructions at 2 mod 4; "
          f"{straddle} 32-bit instructions across a word boundary")
    for title, c in (("compressed", cinsn), ("A extension", amo), ("traps", traps)):
        print(f"  {title}: " + ", ".join(f"{k} {v}" for k, v in sorted(c.items())))


if __name__ == "__main__":
    main()
