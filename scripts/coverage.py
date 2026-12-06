#!/usr/bin/env python3
"""Coverage of the random differential test: which instructions, which
forwarding situations and which instruction pairs the retire traces contain.

Usage: scripts/coverage.py [--waive FILE] [--report FILE] [-v] <trace>...
       (make coverage: build/random/seed*.verilator.trace)

Every trace line was compared with the reference model before this script
sees it (scripts/run_random.py), so a bin that is hit here is a situation
in which the core's result was checked. The script answers the other
question: which situations were never checked at all. It exits non-zero if
a bin is empty that is not listed in the waiver file (tests/
coverage_waive.txt, each entry with its reason), and also if a waived bin is
hit, so the waiver list cannot go stale.

Four groups of bins:

  insn:<name>         each instruction of RV32IMAC_Zicsr retired at least
                      once (ecall and ebreak: trapped, which is all they do),
                      and each RV32C encoding separately (c.<name>).
  fwd:<producer>><role>@<d>
                      a register written by an instruction of class
                      <producer> is read, in role <role>, by the instruction
                      d = 1, 2 or 3 places later in a straight line (no
                      jump, taken branch or trap from the producer to the
                      consumer, and no other write to the register between).
                      In the pipeline d = 1 is forwarding from MEM (or the
                      load-use stall), d = 2 forwarding from WB, d = 3 the
                      register file's write-through. Only traces without bus
                      wait states are meaningful here: give those.
                      A consumer that traps with an address fault counts
                      for its address role: mtval then shows the address.
  seq:<class>><class> each ordered pair of instruction classes retiring one
                      after the other. "trap:exc" and "trap:irq" are classes
                      too, as the second of a pair: the instruction after
                      which an exception or an interrupt was taken.
  trap:<cause>        each exception cause and interrupt the core can raise.

Classes of producers: alu (OP, OP-IMM other than M), lui, auipc, load, mul,
div, jal, jalr (the link value), csr, lr, sc, amo.
Roles of consumers: alu.rs1 alu.rs2 load.addr store.addr store.data
branch.rs1 branch.rs2 jalr.target mul.rs1 mul.rs2 div.rs1 div.rs2 csr.rs1
lr.addr sc.addr sc.data amo.addr amo.data.

The decoder below is checked against the traces themselves: the destination
register it derives from the instruction word must be the one the trace says
was written, on every line, or the script stops with an error.
"""
import argparse
import collections
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

BRANCH = ["beq", "bne", None, None, "blt", "bge", "bltu", "bgeu"]
LOAD = ["lb", "lh", "lw", None, "lbu", "lhu", None, None]
STORE = ["sb", "sh", "sw"]
OPIMM = ["addi", "slli", "slti", "sltiu", "xori", "srli", "ori", "andi"]
OP = ["add", "sll", "slt", "sltu", "xor", "srl", "or", "and"]
MULDIV = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
CSR = [None, "csrrw", "csrrs", "csrrc", None, "csrrwi", "csrrsi", "csrrci"]
AMO = {0x00: "amoadd", 0x01: "amoswap", 0x02: "lr", 0x03: "sc", 0x04: "amoxor", 0x08: "amoor",
       0x0c: "amoand", 0x10: "amomin", 0x14: "amomax", 0x18: "amominu", 0x1c: "amomaxu"}

PRODUCERS = ["alu", "lui", "auipc", "load", "mul", "div", "jal", "jalr", "csr", "lr", "sc", "amo"]
ROLES = ["alu.rs1", "alu.rs2", "load.addr", "store.addr", "store.data", "branch.rs1", "branch.rs2",
         "jalr.target", "mul.rs1", "mul.rs2", "div.rs1", "div.rs2", "csr.rs1",
         "lr.addr", "sc.addr", "sc.data", "amo.addr", "amo.data"]
SEQ = ["alu", "lui", "auipc", "load", "store", "branch:taken", "branch:not", "jal", "jalr", "mul",
       "div", "csr", "lr", "sc", "amo", "system", "trap:exc", "trap:irq"]
EXC = {0: "insn-misaligned", 1: "insn-access", 2: "illegal", 3: "breakpoint", 4: "load-misaligned",
       5: "load-access", 6: "store-misaligned", 7: "store-access", 11: "ecall-m"}
IRQ = {3: "irq-software", 7: "irq-timer", 11: "irq-external"}


def decode32(i):
    """(name, class, rs1, rs2, rd) of a 32-bit instruction; registers that
    are not used are None. class is None for a word that is no instruction."""
    op, rd, f3, rs1, rs2, f7 = i & 0x7f, (i >> 7) & 31, (i >> 12) & 7, (i >> 15) & 31, (i >> 20) & 31, i >> 25
    if op == 0x37:
        return "lui", "lui", None, None, rd
    if op == 0x17:
        return "auipc", "auipc", None, None, rd
    if op == 0x6f:
        return "jal", "jal", None, None, rd
    if op == 0x67 and f3 == 0:
        return "jalr", "jalr", rs1, None, rd
    if op == 0x63 and BRANCH[f3]:
        return BRANCH[f3], "branch", rs1, rs2, None
    if op == 0x03 and LOAD[f3]:
        return LOAD[f3], "load", rs1, None, rd
    if op == 0x23 and f3 < 3:
        return STORE[f3], "store", rs1, rs2, None
    if op == 0x13:
        name = OPIMM[f3]
        if f3 == 5 and f7 == 0x20:
            name = "srai"
        return name, "alu", rs1, None, rd
    if op == 0x33:
        if f7 == 1:
            return MULDIV[f3], "mul" if f3 < 4 else "div", rs1, rs2, rd
        name = OP[f3]
        if f7 == 0x20:
            name = {0: "sub", 5: "sra"}.get(f3)
        return name, "alu" if name else None, rs1, rs2, rd
    if op == 0x0f:
        return ("fence.i" if f3 == 1 else "fence"), "system", None, None, None
    if op == 0x73:
        if f3 == 0:
            name = {0x00000073: "ecall", 0x00100073: "ebreak", 0x30200073: "mret", 0x10500073: "wfi"}.get(i)
            return name, "system" if name else None, None, None, None
        if CSR[f3]:
            return CSR[f3], "csr", (rs1 if f3 < 4 else None), None, rd
    if op == 0x2f and f3 == 2 and (i >> 27) in AMO:
        name = AMO[i >> 27]
        if name == "lr":
            return name, "lr", rs1, None, rd
        return name, ("sc" if name == "sc" else "amo"), rs1, rs2, rd
    return None, None, None, None, None


def decode16(c):
    """The same for a compressed instruction, plus its own name:
    (c-name, name, class, rs1, rs2, rd)."""
    q, f3 = c & 3, (c >> 13) & 7
    r, r2, b12 = (c >> 7) & 31, (c >> 2) & 31, (c >> 12) & 1
    p1, p2 = 8 + ((c >> 7) & 7), 8 + ((c >> 2) & 7)
    if q == 0:
        if f3 == 0 and c & 0x1fe0:
            return "c.addi4spn", "addi", "alu", 2, None, p2
        if f3 == 2:
            return "c.lw", "lw", "load", p1, None, p2
        if f3 == 6:
            return "c.sw", "sw", "store", p1, p2, None
    elif q == 1:
        if f3 == 0:
            return "c.addi", "addi", "alu", r, None, r
        if f3 == 1:
            return "c.jal", "jal", "jal", None, None, 1
        if f3 == 2:
            return "c.li", "addi", "alu", 0, None, r
        if f3 == 3:
            if r == 2:
                return "c.addi16sp", "addi", "alu", 2, None, 2
            return "c.lui", "lui", "lui", None, None, r
        if f3 == 4:
            k = (c >> 10) & 3
            if k < 3:
                return ["c.srli", "c.srai", "c.andi"][k], ["srli", "srai", "andi"][k], "alu", p1, None, p1
            if not b12:
                n = ["sub", "xor", "or", "and"][(c >> 5) & 3]
                return "c." + n, n, "alu", p1, p2, p1
        if f3 == 5:
            return "c.j", "jal", "jal", None, None, 0
        if f3 >= 6:
            return ("c.beqz", "beq") + ("branch", p1, 0, None) if f3 == 6 else ("c.bnez", "bne", "branch", p1, 0, None)
    elif q == 2:
        if f3 == 0:
            return "c.slli", "slli", "alu", r, None, r
        if f3 == 2 and r:
            return "c.lwsp", "lw", "load", 2, None, r
        if f3 == 4:
            if not b12:
                if r2 == 0:
                    return ("c.jr", "jalr", "jalr", r, None, 0) if r else (None,) * 6
                return "c.mv", "add", "alu", 0, r2, r
            if r2 == 0:
                if r == 0:
                    return "c.ebreak", "ebreak", "system", None, None, None
                return "c.jalr", "jalr", "jalr", r, None, 1
            return "c.add", "add", "alu", r, r2, r
        if f3 == 6:
            return "c.swsp", "sw", "store", 2, r2, None
    return (None,) * 6


def roles(name, cls, rs1, rs2):
    """[(role, register)] for the registers an instruction reads."""
    two = {"alu": ("alu.rs1", "alu.rs2"), "store": ("store.addr", "store.data"),
           "branch": ("branch.rs1", "branch.rs2"), "mul": ("mul.rs1", "mul.rs2"),
           "div": ("div.rs1", "div.rs2"), "sc": ("sc.addr", "sc.data"), "amo": ("amo.addr", "amo.data"),
           "load": ("load.addr", None), "jalr": ("jalr.target", None), "csr": ("csr.rs1", None),
           "lr": ("lr.addr", None)}.get(cls)
    if not two:
        return []
    out = []
    if rs1:
        out.append((two[0], rs1))
    if rs2 and two[1]:
        out.append((two[1], rs2))
    return out


def forwarded(hits, recent, reads):
    """Count the forwarding bins of an instruction that reads `reads`
    ([(role, register)]) behind the straight line `recent`."""
    for d, (reg, prod) in enumerate(reversed(recent), 1):
        for role, r in reads:
            # The nearest writer is the one whose value is forwarded.
            if r == reg and all(w != r for w, _ in recent[len(recent) - d + 1:]):
                hits[f"fwd:{prod}>{role}@{d}"] += 1


def all_bins(rvc):
    names = set(n for n in BRANCH + LOAD + STORE + OPIMM + OP + MULDIV + CSR if n)
    names |= set(AMO.values()) | {"srai", "sub", "sra", "lui", "auipc", "jal", "jalr", "fence", "fence.i",
                                  "ecall", "ebreak", "mret", "wfi"}
    bins = ["insn:" + n for n in sorted(names)]
    if rvc:
        cn = ["addi4spn", "lw", "sw", "addi", "jal", "li", "addi16sp", "lui", "srli", "srai", "andi",
              "sub", "xor", "or", "and", "j", "beqz", "bnez", "slli", "lwsp", "jr", "mv", "ebreak",
              "jalr", "add", "swsp"]
        bins += ["insn:c." + n for n in cn]
    bins += [f"fwd:{p}>{r}@{d}" for p in PRODUCERS for r in ROLES for d in (1, 2, 3)]
    # Not what follows a trap: that is the first instruction of the
    # handler, always the same one.
    bins += [f"seq:{a}>{b}" for a in SEQ if not a.startswith("trap") for b in SEQ]
    bins += ["trap:" + n for n in list(EXC.values()) + list(IRQ.values())]
    return bins


def scan(path, hits):
    # The last three instructions of the current straight line:
    # (register written or 0, producer class).
    recent = []
    prev = None
    for ln, line in enumerate(open(path), 1):
        f = line.split()
        pc, insn, wr, npc, trap = int(f[0], 16), int(f[1], 16), int(f[2], 16), int(f[9], 16), f[10] == "1"
        if insn & 3 == 3:
            cname, (name, cls, rs1, rs2, rd), size = None, decode32(insn), 4
        else:
            cname, name, cls, rs1, rs2, rd = decode16(insn & 0xffff)
            size = 2
        if trap:
            cause = int(f[11], 16)
            if cause >> 31:
                this = "trap:irq"
                hits["trap:" + IRQ.get(cause & 0xff, f"irq-{cause & 0xff}")] += 1
            else:
                this = "trap:exc"
                hits["trap:" + EXC.get(cause, f"exc-{cause}")] += 1
                if name in ("ecall", "ebreak") and cause in (11, 3):
                    hits["insn:" + name] += 1
                    if cname:
                        hits["insn:" + cname] += 1
            # An address fault reports the address in mtval, which is
            # compared like everything else: the register that held it was
            # forwarded and checked.
            if cause in (4, 5, 6, 7) and cls in ("load", "store", "lr", "sc", "amo"):
                forwarded(hits, recent, [x for x in roles(name, cls, rs1, rs2) if x[0].endswith(".addr")])
            # What the trap hit: the class of the instruction that did not
            # retire is not known for a word that is no instruction.
            if prev:
                hits[f"seq:{prev}>{this}"] += 1
            prev, recent = None, []
            continue
        if cls is None:
            sys.exit(f"{path}:{ln}: retired a word this script cannot decode: {f[1]}")
        if (rd or 0) != wr and not (cls in ("jal", "jalr", "alu", "lui", "auipc", "load", "mul", "div",
                                            "csr", "lr", "sc", "amo") and rd == 0 and wr == 0):
            sys.exit(f"{path}:{ln}: decoder says rd = {rd}, the trace says x{wr} was written ({f[1]})")
        hits["insn:" + name] += 1
        if cname:
            hits["insn:" + cname] += 1
        forwarded(hits, recent, roles(name, cls, rs1, rs2))
        this = cls
        if cls == "branch":
            this = "branch:taken" if npc != pc + size else "branch:not"
        if prev:
            hits[f"seq:{prev}>{this}"] += 1
        prev = this
        if npc != pc + size:
            recent = []
        else:
            recent = (recent + [(wr, cls)])[-3:]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("traces", nargs="+")
    ap.add_argument("--waive", default=str(ROOT / "tests/coverage_waive.txt"))
    ap.add_argument("--report", help="write every bin and its count to this file")
    ap.add_argument("-v", "--verbose", action="store_true", help="list the least-hit bins")
    a = ap.parse_args()

    hits = collections.Counter()
    for t in a.traces:
        scan(t, hits)
    bins = all_bins(True)
    waived = {}
    for line in Path(a.waive).read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            pattern, _, reason = line.partition(" ")
            if not reason.strip():
                sys.exit(f"error: waiver '{pattern}' has no reason")
            waived[pattern] = re.compile(pattern.replace(".", r"\.").replace("*", ".*") + "$")

    def waiver(b):
        return next((p for p, rx in waived.items() if rx.match(b)), None)

    unknown = sorted(b for b in hits if b not in bins)
    missing = [b for b in bins if hits[b] == 0 and not waiver(b)]
    stale = [b for b in bins if hits[b] and waiver(b)]
    unused = [p for p, rx in waived.items() if not any(rx.match(b) for b in bins)]
    if a.report:
        with open(a.report, "w") as f:
            for b in bins:
                f.write(f"{hits[b]:9} {b}{'   (waived)' if waiver(b) else ''}\n")
    groups = collections.OrderedDict()
    for b in bins:
        g = groups.setdefault(b.split(":")[0], [0, 0, 0])
        g[0] += 1
        g[1] += hits[b] > 0
        g[2] += bool(waiver(b))
    print(f"Coverage of {len(a.traces)} traces ({sum(hits[b] for b in bins if b.startswith('insn:') and not b.startswith('insn:c.'))} instructions):")
    for g, (n, h, w) in groups.items():
        print(f"  {g:5} {h:4} of {n:4} bins hit, {w:3} waived as impossible, {n - h - w + sum(1 for b in stale if b.startswith(g + ':')):3} missing")
    if a.verbose:
        low = sorted((hits[b], b) for b in bins if hits[b])[:15]
        print("  least hit: " + ", ".join(f"{b} {n}" for n, b in low))
    for b in unknown:
        print(f"  UNEXPECTED {b}: {hits[b]} (a cause or instruction this script does not list)")
    for b in missing:
        print(f"  MISSING {b}")
    for b in stale:
        print(f"  WAIVED BUT HIT {b}: {hits[b]} times; remove the waiver ({waiver(b)})")
    for p in unused:
        print(f"  WAIVER MATCHES NOTHING {p}")
    bad = unknown or missing or stale or unused
    print("Coverage: " + ("FAILED" if bad else "every bin that is not waived was hit"))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
