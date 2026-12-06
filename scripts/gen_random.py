#!/usr/bin/env python3
"""Generate a random, legal, terminating RV32I program as assembly.

Usage: scripts/gen_random.py <seed> [--size N] > prog.S

The same seed always gives the same program. Programs are built from:

  * register-register and register-immediate arithmetic on random registers
    with immediates biased towards corner values
  * LUI / AUIPC
  * loads and stores of every size into a 4 KiB data region, always
    naturally aligned, through a freshly computed base register
  * forward conditional branches over a nested block
  * counted loops (backward branches) with a reserved counter register
  * forward JAL, JALR through a computed address (including an odd target
    address, whose bit 0 the core must clear), and calls to leaf subroutines
  * FENCE as a no-op

Every register is given a random value first, so the result does not depend
on reset state. The program ends by storing 1 to `tohost` (RESULT PASS).
Correctness is judged by comparing the retire trace with the reference
model, not by the program itself.
"""
import argparse
import random

CORNERS = [0, 1, -1, 2, -2, 2047, -2048, 0x7ff, 0x555, -0x556, 31, 32, 4, -4]
WORD_CORNERS = [0, 1, 0xffffffff, 0x80000000, 0x7fffffff, 0x55555555,
                0xaaaaaaaa, 0xfffffffe, 0x80000001, 0x0000ffff, 0xffff0000,
                0x000000ff, 0x00008000, 0x00000800, 0xfffff800]
DATA_BYTES = 4096

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
BR_OPS = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4)]
STORES = [("sb", 1), ("sh", 2), ("sw", 4)]


class Gen:
    def __init__(self, seed, size):
        self.r = random.Random(seed)
        self.seed = seed
        self.budget = size          # static instructions left to emit
        self.lines = []
        self.nlabel = 0
        self.reserved = set()       # registers a block must not write
        self.subs = []              # (label, link register, body lines)

    # ---- helpers
    def emit(self, text):
        self.lines.append("        " + text)
        self.budget -= 1

    def label(self):
        self.nlabel += 1
        return f"L{self.nlabel}"

    def place(self, name):
        self.lines.append(f"{name}:")

    def src(self):
        return f"x{self.r.randrange(32)}"

    def dst(self, allow_zero=True):
        while True:
            n = self.r.randrange(32)
            if n in self.reserved or (n == 0 and not allow_zero):
                continue
            # x0 as destination is legal and worth testing, but rare.
            if n == 0 and self.r.random() < 0.7:
                continue
            return f"x{n}"

    def imm12(self):
        if self.r.random() < 0.35:
            return self.r.choice(CORNERS)
        return self.r.randint(-2048, 2047)

    def word(self):
        if self.r.random() < 0.4:
            return self.r.choice(WORD_CORNERS)
        return self.r.getrandbits(32)

    # ---- instruction kinds
    def arith(self):
        k = self.r.random()
        if k < 0.45:
            self.emit(f"{self.r.choice(R_OPS)} {self.dst()}, {self.src()}, {self.src()}")
        elif k < 0.75:
            self.emit(f"{self.r.choice(I_OPS)} {self.dst()}, {self.src()}, {self.imm12()}")
        elif k < 0.90:
            self.emit(f"{self.r.choice(SH_OPS)} {self.dst()}, {self.src()}, {self.r.randrange(32)}")
        elif k < 0.95:
            self.emit(f"lui {self.dst()}, {self.r.getrandbits(20)}")
        elif k < 0.99:
            self.emit(f"auipc {self.dst()}, {self.r.getrandbits(20)}")
        else:
            self.emit("fence")

    def mem(self):
        """A load or store through a base register set up just before it."""
        base = self.dst(allow_zero=False)
        store = self.r.random() < 0.5
        op, size = self.r.choice(STORES if store else LOADS)
        target = self.r.randrange(0, DATA_BYTES, size)       # naturally aligned
        off = self.imm12()
        self.emit(f"la {base}, rnd_data + {target - off}")   # auipc + addi
        self.budget -= 1
        if store:
            self.emit(f"{op} {self.src()}, {off}({base})")
        else:
            self.emit(f"{op} {self.dst()}, {off}({base})")

    def branch(self, depth):
        skip = self.label()
        a, b = self.src(), self.src()
        if self.r.random() < 0.25:
            b = a                                            # force eq / ge outcomes
        self.emit(f"{self.r.choice(BR_OPS)} {a}, {b}, {skip}")
        self.block(self.r.randint(1, 6), depth + 1)
        self.place(skip)

    def loop(self, depth):
        free = [n for n in range(1, 32) if n not in self.reserved]
        ctr = self.r.choice(free)
        top = self.label()
        self.emit(f"li x{ctr}, {self.r.randint(1, 6)}")
        self.reserved.add(ctr)
        self.place(top)
        self.block(self.r.randint(1, 8), depth + 1)
        self.emit(f"addi x{ctr}, x{ctr}, -1")
        self.emit(f"bnez x{ctr}, {top}")
        self.reserved.discard(ctr)

    def jump(self, depth):
        over = self.label()
        k = self.r.random()
        if k < 0.4:
            self.emit(f"jal {self.dst()}, {over}")
        else:
            base = self.dst(allow_zero=False)
            off = self.imm12()
            if k < 0.6:
                off |= 1        # odd displacement -> odd sum; JALR must clear bit 0
                adj = 1         # ... so aim one byte past the label
            else:
                off &= ~3
                adj = 0
            self.emit(f"la {base}, {over} + {adj - off}")
            self.budget -= 1
            self.emit(f"jalr {self.dst()}, {off}({base})")
        # Skipped code: must never execute, so make it an illegal instruction.
        for _ in range(self.r.randint(0, 2)):
            self.emit(".word 0")
        self.place(over)

    def call(self):
        """Call a leaf subroutine placed after the main program."""
        free = [n for n in range(1, 32) if n not in self.reserved]
        link = self.r.choice(free)
        name = self.label()
        self.emit(f"jal x{link}, {name}")
        # Generate the body now, into a side buffer, with the link reserved.
        saved, self.lines = self.lines, []
        self.reserved.add(link)
        for _ in range(self.r.randint(1, 6)):
            self.arith() if self.r.random() < 0.7 else self.mem()
        self.emit(f"jalr {self.dst()}, 0(x{link})")
        self.reserved.discard(link)
        self.subs.append((name, self.lines))
        self.lines = saved

    def block(self, n, depth):
        for _ in range(n):
            if self.budget <= 0:
                return
            k = self.r.random()
            if k < 0.50:
                self.arith()
            elif k < 0.72:
                self.mem()
            elif k < 0.84 and depth < 4:
                self.branch(depth)
            elif k < 0.90 and depth < 3:
                self.loop(depth)
            elif k < 0.96:
                self.jump(depth)
            elif len(self.reserved) < 20:
                self.call()
            else:
                self.arith()

    # ---- whole program
    def program(self):
        out = [f"# Random RV32I program, seed {self.seed}. Generated by scripts/gen_random.py.",
               "        .section .text.init",
               "        .globl _start",
               "_start:"]
        for n in range(1, 32):
            out.append(f"        li x{n}, {self.word():#010x}")
        while self.budget > 0:
            self.block(8, 0)
        out += self.lines
        out += ["        li x3, 1",
                "        la x30, tohost",
                "        sw x3, 0(x30)",
                "        j .",
                ""]
        for name, body in self.subs:
            out.append(f"{name}:")
            out += body
        out += ["        .word 0        # never reached",
                "",
                '        .pushsection .tohost,"aw",@progbits',
                "        .align 6",
                "        .globl tohost",
                "tohost: .dword 0",
                "        .popsection",
                "",
                "        .data",
                "        .align 4",
                "rnd_data:"]
        for _ in range(DATA_BYTES // 4):
            out.append(f"        .word {self.word():#010x}")
        return "\n".join(out) + "\n"


def generate(seed, size=400):
    return Gen(seed, size).program()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("seed", type=int)
    ap.add_argument("--size", type=int, default=400,
                    help="approximate number of static instructions (default 400)")
    a = ap.parse_args()
    print(generate(a.seed, a.size), end="")


if __name__ == "__main__":
    main()
