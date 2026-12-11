#!/usr/bin/env python3
"""Generate a random, legal, terminating RV32IMA program as assembly.

Usage: scripts/gen_random.py <seed> [--size N] > prog.S

The same seed always gives the same program. Programs are built from:

  * register-register and register-immediate arithmetic on random registers
    with immediates biased towards corner values
  * LUI / AUIPC
  * multiply and divide (all eight M instructions), on random registers and
    on operand pairs chosen to hit the special cases: division by zero,
    -2^31 / -1, operands of either sign, small and large magnitudes
  * the A extension: LR.W/SC.W pairs on the same word or on different
    ones, SC.W on its own, every AMO; mostly on aligned words of the data
    region, sometimes misaligned, outside RAM or at a locked PMP region
  * loads and stores of every size into a 4 KiB data region through a
    freshly computed base register; one in four is misaligned, and of those
    many cross a word boundary
  * forwarding situations, systematically: each of twelve kinds of
    instruction that write a register, followed at a distance of one, two
    or three instructions by each of eighteen ways of reading it (see
    hazard(); scripts/coverage.py counts them in the traces)
  * forward conditional branches over a nested block
  * counted loops (backward branches) with a reserved counter register
  * forward JAL, JALR through a computed address (including an odd target
    address, whose bit 0 the core must clear), and calls to leaf subroutines
  * every ordered pair of sixteen classes of instruction, one straight
    behind the other (pair())
  * FENCE, FENCE.I and WFI
  * CSR instructions (all six forms) on the machine-mode CSRs whose values
    are the same in the RTL and the reference model, including writes to
    read-only CSRs and accesses to CSRs that do not exist (both trap)
  * instructions that trap: ECALL, EBREAK, illegal encodings, loads and
    stores outside RAM (also straddling its ends), jumps to misaligned
    addresses. A handler
    installed at the start returns to the instruction after the trap.
  * interrupts: the program turns mie bits and mstatus.MIE on and off at
    random places. The requests themselves come from the testbench's
    interrupt generator (+irq=<seed>, tb/tb_top.v) at random times; the
    handler removes the request it was called for (msip, extirq, or
    mtimecmp back to all ones) and returns. Odd seeds use a vectored mtvec.

  * PMP: random writes to the PMP registers that restrict nothing (machine
    mode ignores unlocked entries), and, at a few places, a sequence that
    locks one entry (NA4, NAPOT, TOR or OFF, random permissions) over part
    of the data region. From then on loads and stores there may be refused,
    which the handler treats like any other access fault. Locked regions
    never reach outside the data region, so code, `tohost` and the device
    registers stay usable.

  * the C extension (unless --rvc 0): the program is assembled for RV32IMAC,
    so the assembler compresses what it can and instructions start at any
    even address; on top of that every RV32C instruction is emitted
    explicitly (register-register and immediate forms, c.lw/c.sw, the
    stack-pointer forms, c.j/c.jal/c.jr/c.jalr/c.beqz/c.bnez), plus the
    HINT encodings and 16-bit words that are not instructions. With
    --rvc 0 there is none of that, and a jump to an address that is 2 mod 4
    is generated as the trap it then is.

x31 belongs to the trap handler and is never written by the program itself.
The handler borrows mscratch to save x30 while it rearms the timer (and,
with C, while it works out how long the instruction that trapped is), so the
program's own value in mscratch does not survive a trap (the reference model
sees the same).
Every other register is given a random value first, so the result does not
depend on reset state. The program ends by storing 1 to `tohost` (RESULT
PASS).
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
FAR_BYTES = 16384       # how far behind rnd_data the second region lies
HOT = [0x7c0, 0x7c4, 0x7dc, 0x7e0]      # places used in both regions (mem())

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
BR_OPS = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4)]
HANDLER_REG = 31

# CSRs the program may read and write freely. Not mtvec (the handler lives
# there) and not mcycle (the reference model does not count cycles).
CSR_RW = ["mscratch", "mepc", "mcause", "mtval", "mie", "mstatus", "minstret",
          "minstreth", "misa", "mip", "mstatush", "tselect", "tdata1", "tdata2",
          "pmpaddr0", "pmpaddr1", "pmpaddr2", "pmpaddr3", "pmpcfg0",
          "pmpaddr9", "pmpcfg2"]            # the last two: entries that are not implemented
PMP_ENTRIES = 4
CSR_RO = ["mvendorid", "marchid", "mimpid", "mhartid", "instret", "instreth"]
CSR_NEVER = {0x305, 0xb00, 0xb80, 0xc00, 0xc80}
CSR_OPS = ["csrrw", "csrrs", "csrrc"]
A_OPS = ["amoswap.w", "amoadd.w", "amoxor.w", "amoand.w", "amoor.w",
         "amomin.w", "amomax.w", "amominu.w", "amomaxu.w"]
M_OPS = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
M_CORNERS = [0, 1, 2, 3, 7, 0xffffffff, 0xfffffffe, 0x80000000, 0x80000001, 0x7fffffff,
             0x0000ffff, 0x00010000, 0xffff0000, 0x55555555, 0xaaaaaaaa]
ILLEGAL_WORDS = [0x00000000, 0xffffffff, 0x04a50533, 0x40a54533, 0x02051513,
                 0x00053503, 0x00a53023, 0x00002463, 0x0000200f, 0x10200073,
                 0x34004073, 0x0000007f,
                 # A extension: amoadd.d (funct3 = 3), amoadd with funct3 = 0,
                 # lr.w with rs2 != 0, and two reserved funct5 values
                 0x00a5352f, 0x00a5052f, 0x1055252f, 0x28a5252f, 0x30a5252f]
STORES = [("sb", 1), ("sh", 2), ("sw", 4)]
# Producers and consumer roles of hazard(); the same lists as in scripts/coverage.py.
HZ_PRODUCERS = ["alu", "lui", "auipc", "load", "mul", "div", "jal", "jalr", "csr", "lr", "sc", "amo"]
PAIR_CLASSES = ["alu", "lui", "auipc", "load", "store", "branch:taken", "branch:not", "jal", "jalr",
                "mul", "div", "csr", "lr", "sc", "amo", "system"]
HZ_ROLES = ["alu.rs1", "alu.rs2", "load.addr", "store.addr", "store.data", "branch.rs1", "branch.rs2",
            "jalr.target", "mul.rs1", "mul.rs2", "div.rs1", "div.rs2", "csr.rs1",
            "lr.addr", "sc.addr", "sc.data", "amo.addr", "amo.data"]
# 16-bit words that are not RV32C instructions (see tests/directed/rvc_illegal.S)
C_ILLEGAL = [0x0000, 0x0004, 0x2188, 0x6188, 0x8188, 0xa188, 0xe188, 0x6101, 0x6581,
             0x9181, 0x9585, 0x9d8d, 0x9dad, 0x9dcd, 0x9ded, 0x1582, 0x4002, 0x8002,
             0x2002, 0x6002, 0xa002, 0xe002]
# ... and HINTs, which are instructions that do nothing: c.nop with an
# immediate, c.li/c.lui/c.mv/c.add/c.slli with rd = x0, shifts by 0, c.addi 0
C_HINTS = [0x0005, 0x4015, 0x6015, 0x802e, 0x902e, 0x0016, 0x0582, 0x8181, 0x8581, 0x0581,
           0x007d, 0x407d, 0x8076, 0x9076, 0x0001]


class Gen:
    def __init__(self, seed, size, rvc=1, smode=0):
        self.rvc = rvc              # the core has the C extension
        # The core has supervisor and user modes. The program is the same
        # and stays in machine mode, but its random writes to mip and mie
        # can then raise the supervisor interrupts, which the handler has
        # to remove.
        self.smode = smode
        self.r = random.Random(seed)
        self.seed = seed
        self.budget = size          # static instructions left to emit
        self.lines = []
        self.nlabel = 0
        self.reserved = {HANDLER_REG}   # registers a block must not write
        self.subs = []              # (label, link register, body lines)
        self.pmp_locked = {}        # entry -> mode it was locked with
        self.pmp_edges = []         # data offsets where a locked region starts or ends
        # Which forwarding situation hazard() builds next: every program
        # starts somewhere else in the list of 648.
        self.hz = seed * 37
        self.pq = seed * 7          # the same for pair(), of 256

    # ---- helpers
    def illegal_word(self):
        """A word that is not an instruction. One of them is SRET, which a
        core with supervisor mode executes: there, SRET with a non-zero rd
        field takes its place."""
        w = self.r.choice(ILLEGAL_WORDS)
        return 0x102000f3 if self.smode and w == 0x10200073 else w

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
        elif k < 0.985:
            self.emit(f"auipc {self.dst()}, {self.r.getrandbits(20)}")
        else:
            self.emit(self.r.choice(["fence", "wfi", "fence.i"]))

    def muldiv(self):
        op = self.r.choice(M_OPS)
        if self.r.random() < 0.4:
            # Chosen operands: corner values, or a random value against a
            # small one (short quotients, long quotients).
            ra, rb = self.dst(allow_zero=False), self.dst(allow_zero=False)
            va = self.r.choice(M_CORNERS) if self.r.random() < 0.6 else self.r.getrandbits(32)
            vb = self.r.choice(M_CORNERS) if self.r.random() < 0.6 else self.r.getrandbits(self.r.choice([4, 16, 32]))
            self.emit(f"li {ra}, {va:#010x}")
            self.emit(f"li {rb}, {vb:#010x}")       # if ra == rb, both operands are vb
            self.emit(f"{op} {self.dst()}, {ra}, {rb}")
        else:
            self.emit(f"{op} {self.dst()}, {self.src()}, {self.src()}")

    def alias(self):
        """A word of the first region read, stored to, and the word at the
        same place of the second region loaded right behind the store,
        twice: in a cache where the two share a line, the second
        region's word arrives while the store is being written."""
        hot = self.r.choice(HOT)
        def at(region, text):
            base = self.dst(allow_zero=False)
            self.emit(f"la {base}, {region} + {hot}")
            self.budget -= 1
            self.emit(text.format(base=base))
        at("rnd_data", "lw %s, 0({base})" % self.dst())
        for _ in range(self.r.randint(0, 3)):
            self.arith()
        at("rnd_data", "sw %s, 0({base})" % self.src())
        for _ in range(self.r.randint(0, 2)):
            self.arith()
        at("rnd_far", "lw %s, 0({base})" % self.dst())
        for _ in range(self.r.randint(0, 3)):
            self.arith()
        at("rnd_far", "lw %s, 0({base})" % self.dst())

    def mem(self):
        """A load or store through a base register set up just before it."""
        if self.r.random() < 0.06:
            self.alias()
            return
        base = self.dst(allow_zero=False)
        store = self.r.random() < 0.5
        op, size = self.r.choice(STORES if store else LOADS)
        target = self.r.randrange(0, DATA_BYTES, size)       # naturally aligned
        if self.r.random() < 0.25:
            target = self.r.randrange(0, DATA_BYTES - 4)     # any byte offset
        if self.pmp_edges and self.r.random() < 0.3:
            # At or across the edge of a locked PMP region, any alignment.
            target = self.r.choice(self.pmp_edges) + self.r.randint(-5, 4)
            target = min(max(target, 0), DATA_BYTES - 4)
        off = self.imm12()
        # A second region lies FAR_BYTES behind the first: in a
        # direct-mapped cache of that size or a power of two smaller the
        # two share lines, and a program that uses the same place in both
        # makes them take a line from each other. One access in three
        # goes to one of a few words (HOT) in one region or the other,
        # so that such pairs meet within a few instructions. (No PMP
        # entry of the program covers the second region.)
        region = "rnd_data"
        if self.r.random() < 0.33:
            target = self.r.choice(HOT) + (target % 4 if size < 4 else 0)
            target -= target % size
            if self.r.random() < 0.5:
                region = "rnd_far"
        self.emit(f"la {base}, {region} + {target - off}")   # auipc + addi
        self.budget -= 1
        if store:
            self.emit(f"{op} {self.src()}, {off}({base})")
        else:
            self.emit(f"{op} {self.dst()}, {off}({base})")

    def atomic(self):
        """A extension: LR/SC pairs (matching or not), lone SCs, AMOs. The
        address is mostly an aligned word in the data region; sometimes
        misaligned, at the edge of a locked PMP region, or outside RAM."""
        def point(base):
            k = self.r.random()
            if k < 0.06:
                addr = self.r.choice([0x00000000, 0x40000000, 0x7ffffffc, 0x80100000, 0xfffffffc])
                self.emit(f"li {base}, {addr:#x}")
            else:
                target = self.r.randrange(0, DATA_BYTES, 4)
                if k < 0.16:
                    target = self.r.randrange(0, DATA_BYTES - 4)       # any byte offset
                elif self.pmp_edges and k < 0.45:
                    target = (self.r.choice(self.pmp_edges) & ~3) + self.r.choice([-4, 0, 0, 4])
                    target = min(max(target, 0), DATA_BYTES - 4)
                self.emit(f"la {base}, rnd_data + {target}")
            self.budget -= 1

        base = self.dst(allow_zero=False)
        self.reserved.add(int(base[1:]))        # keep the address while it is in use
        point(base)
        k = self.r.random()
        if k < 0.45:
            op = self.r.choice(A_OPS)
            self.emit(f"{op} {self.dst()}, {self.src()}, ({base})")
            if self.r.random() < 0.3:           # another one straight behind it
                self.emit(f"{self.r.choice(A_OPS)} {self.dst()}, {self.src()}, ({base})")
        elif k < 0.60:
            self.emit(f"sc.w {self.dst()}, {self.src()}, ({base})")    # whatever reservation there is
        else:
            self.emit(f"lr.w {self.dst()}, ({base})")
            for _ in range(self.r.choice([0, 0, 1, 2])):
                self.arith()
            if self.r.random() < 0.25:          # ... for a different word
                self.emit(f"addi {base}, {base}, {self.r.choice([4, -4, 8])}")
            if self.r.random() < 0.9:
                self.emit(f"sc.w {self.dst()}, {self.src()}, ({base})")
            if self.r.random() < 0.3:           # the reservation is used up
                self.emit(f"sc.w {self.dst()}, {self.src()}, ({base})")
        self.reserved.discard(int(base[1:]))

    def csr(self):
        k = self.r.random()
        op = self.r.choice(CSR_OPS)
        if k < 0.70:
            # (On a core with S and U modes mstatus is left to irq_ctl():
            # a random value there turns on MPRV with MPP below M, and
            # after that this handler cannot read the instruction it has
            # to skip. scripts/gen_random_s.py is the generator for those
            # bits.)
            name = self.r.choice([c for c in CSR_RW if c != "mstatus"] if self.smode else CSR_RW)
        elif k < 0.90:
            name = self.r.choice(CSR_RO)        # traps if the instruction writes
        else:
            addr = self.r.getrandbits(12)       # most likely does not exist: traps
            while addr in CSR_NEVER:
                addr = self.r.getrandbits(12)
            name = f"{addr:#x}"
        # mip shows requests that arrive at times the reference model only
        # knows to the nearest instruction or two, so its value must not
        # reach a register (directed tests read it under known conditions).
        rd = "x0" if name == "mip" else self.dst()
        # pmpcfg0 only with a 5-bit immediate: that can set A, X, W, R of
        # entry 0 but never a lock bit. An entry locked at random could put
        # the program's own code out of reach.
        if name != "pmpcfg0" and self.r.random() < 0.5:
            self.emit(f"{op} {rd}, {name}, {self.src()}")
        else:
            self.emit(f"{op}i {rd}, {name}, {self.r.choice([0, 0, 1, 8, 31, self.r.randrange(32)])}")

    def irq_ctl(self):
        """Turn interrupts on (mostly) or off."""
        k = self.r.random()
        if k < 0.55:
            self.emit("csrsi mstatus, 8")
        elif k < 0.90:
            reg = self.dst(allow_zero=False)
            self.emit(f"li {reg}, {self.r.choice([0x888, 0x888, 0x008, 0x080, 0x800, 0x088, 0x808, 0x880])}")
            self.emit(f"{self.r.choice(['csrs', 'csrs', 'csrw'])} mie, {reg}")
        else:
            self.emit("csrci mstatus, 8")

    def trap(self):
        """An instruction that raises an exception. The handler skips it."""
        k = self.r.randrange(6)
        if k == 0:
            self.emit("ecall")
        elif k == 1:
            self.emit("ebreak")
        elif k == 2:
            self.emit(f".word {self.illegal_word():#010x}")
        elif k in (3, 4):                                   # access fault
            base = self.dst(allow_zero=False)
            op, _ = self.r.choice(LOADS + STORES)
            # Addresses outside RAM, and (the last four) ones where an access
            # may straddle the first or last byte of RAM.
            addr = self.r.choice([0x00000000, 0x40000000, 0x7fffff00, 0x80100000, 0xfffff000,
                                  0x7ffffffd, 0x7fffffff, 0x800ffffd, 0x800fffff])
            self.emit(f"li {base}, {addr:#x}")
            self.budget -= 1
            reg = self.src() if op[0] == "s" else self.dst()
            # Keep the larger offsets below 0x100 - 4: 0x7fffff00 plus more
            # than that would be inside RAM, where a store could hit code.
            off = self.r.choice([0, 0, 0, 1, 2, 4, self.r.randrange(0, 0xf8)])
            self.emit(f"{op} {reg}, {off}({base})")
        elif not self.rvc:                                  # misaligned jump target
            base = self.dst(allow_zero=False)
            here = self.label()
            self.emit(f"la {base}, {here} + 2")
            self.budget -= 1
            self.emit(f"jalr {self.dst()}, {self.r.choice([0, 1])}({base})")
            self.place(here)
        elif self.r.random() < 0.5:
            # With C the same jump is legal: no trap. The target is forced
            # to an address that is 2 mod 4.
            base = self.dst(allow_zero=False)
            here = self.label()
            self.emit(f"la {base}, {here}")
            self.budget -= 1
            self.emit(f"jalr {self.dst()}, {self.r.choice([0, 1])}({base})")
            self.lines += ["        .balign 4", "        c.nop"]
            self.place(here)
        else:                                               # a 16-bit illegal instruction
            self.emit(f".2byte {self.r.choice(C_ILLEGAL):#06x}")

    def creg(self):
        """One of x8..x15 that may be written, or None."""
        free = [n for n in range(8, 16) if n not in self.reserved]
        return f"x{self.r.choice(free)}" if free else None

    def compressed(self):
        """An explicitly compressed instruction (or a short sequence around
        one). The assembler also compresses ordinary instructions where it
        can, but with random registers that is rare; this makes sure every
        RV32C instruction appears."""
        cr = self.creg()
        if not self.rvc or cr is None:
            return self.arith()
        any8 = lambda: f"x{self.r.randrange(8, 16)}"
        full = lambda: self.dst(allow_zero=False)
        nz = lambda: f"x{self.r.randrange(1, 32)}"
        imm6 = lambda: self.r.choice([self.r.randint(-32, 31), -32, 31, 1, -1])
        k = self.r.randrange(14)
        if k == 0:
            self.emit(f"c.li {full()}, {imm6()}")
        elif k == 1:
            self.emit(f"c.addi {full()}, {imm6() or 1}")
        elif k == 2:
            rd = full()
            if rd == "x2":
                return self.arith()
            self.emit(f"c.lui {rd}, {self.r.choice([self.r.randint(1, 31), self.r.randint(0xfffe0, 0xfffff)]):#x}")
        elif k == 3:
            self.emit(f"c.slli {full()}, {self.r.randint(1, 31)}")
        elif k == 4:
            op = self.r.choice(["c.srli", "c.srai", "c.andi"])
            self.emit(f"{op} {cr}, {imm6() if op == 'c.andi' else self.r.randint(1, 31)}")
        elif k == 5:
            self.emit(f"{self.r.choice(['c.sub', 'c.xor', 'c.or', 'c.and'])} {cr}, {any8()}")
        elif k == 6:
            self.emit(f"{self.r.choice(['c.mv', 'c.add'])} {full()}, {nz()}")
        elif k in (7, 8):                       # c.lw, c.sw
            off = self.r.randrange(0, 128, 4)
            target = self.r.randrange(0, DATA_BYTES, 4)
            if self.pmp_edges and self.r.random() < 0.3:
                target = min(max((self.r.choice(self.pmp_edges) & ~3) + self.r.choice([-4, 0, 4]), 0),
                             DATA_BYTES - 4)
            self.emit(f"la {cr}, rnd_data + {target - off}")
            self.budget -= 1
            if k == 7:
                self.emit(f"c.lw {self.creg()}, {off}({cr})")
            else:
                self.emit(f"c.sw {any8()}, {off}({cr})")
        elif k in (9, 10):                      # the stack-pointer forms
            if 2 in self.reserved:
                return self.arith()
            self.emit(f"la x2, rnd_data + {self.r.randrange(0, DATA_BYTES - 1024, 4)}")
            self.budget -= 1
            j = self.r.randrange(4)
            if j == 0:
                self.emit(f"c.lwsp {full()}, {self.r.randrange(0, 256, 4)}(sp)")
            elif j == 1:
                self.emit(f"c.swsp {self.src()}, {self.r.randrange(0, 256, 4)}(sp)")
            elif j == 2:
                self.emit(f"c.addi4spn {cr}, sp, {self.r.randrange(4, 1024, 4)}")
            else:
                self.emit(f"c.addi16sp sp, {self.r.choice([-512, 496, 16, -16, self.r.randrange(32, 496, 16)])}")
        elif k in (11, 12):                     # control flow over a few instructions
            over = self.label()
            j = self.r.randrange(5)
            if j == 0:
                self.emit(f"c.j {over}")
            elif j == 1:
                self.emit(f"{self.r.choice(['c.beqz', 'c.bnez'])} {any8()}, {over}")
            elif j == 2 and 1 not in self.reserved:
                self.emit(f"c.jal {over}")
            elif 1 not in self.reserved:
                base = full()
                self.emit(f"la {base}, {over}")
                self.budget -= 1
                self.emit(f"{self.r.choice(['c.jr', 'c.jalr'])} {base}")
            else:
                self.emit(f"c.j {over}")
            for _ in range(self.r.randint(0, 3)):
                self.arith()
            self.place(over)
        else:
            self.emit(f".2byte {self.r.choice(C_HINTS):#06x}")

    def pmp_lock(self):
        """Lock one PMP entry over part of the data region. Only called at
        the top level of the program, so these sequences run in the order
        they are generated, which the bookkeeping below relies on.

        Every locked entry gets an address inside the data region, whatever
        its mode: a later TOR entry above it uses that address as its lower
        bound. A TOR entry writes the address below it for the same reason."""
        free = [i for i in range(PMP_ENTRIES) if i not in self.pmp_locked]
        if not free:
            return self.arith()
        i = self.r.choice(free)
        modes = ["na4", "off"] + (["tor", "tor"] if i > 0 else [])
        # pmpaddr[i] cannot be written any more if entry i+1 is a locked TOR
        # entry; it then holds a plain data address, which must not be read
        # as a NAPOT pattern (the region could reach beyond the data).
        if self.pmp_locked.get(i + 1) != "tor":
            modes += ["napot", "napot", "napot"]
        mode = self.r.choice(modes)
        reg = self.dst(allow_zero=False)

        def set_addr(entry, off, napot_bits=None):
            self.emit(f"la {reg}, rnd_data + {off}")
            self.budget -= 1
            self.emit(f"srli {reg}, {reg}, 2")
            if napot_bits is not None:          # region of 8 << napot_bits bytes
                self.emit(f"srli {reg}, {reg}, {napot_bits + 1}")
                self.emit(f"slli {reg}, {reg}, {napot_bits + 1}")
                if napot_bits:
                    self.emit(f"ori {reg}, {reg}, {(1 << napot_bits) - 1}")
            self.emit(f"csrw pmpaddr{entry}, {reg}")

        if mode == "tor":
            lo, hi = (self.r.randrange(0, DATA_BYTES + 4, 4) for _ in range(2))
            if lo > hi and self.r.random() < 0.8:   # mostly a real range, sometimes inverted
                lo, hi = hi, lo
            set_addr(i - 1, lo)
            set_addr(i, hi)
            self.pmp_edges += [lo, hi]
        elif mode == "napot":
            off, bits = self.r.randrange(0, DATA_BYTES, 4), self.r.randint(0, 6)
            set_addr(i, off, bits)
            size = 8 << bits
            self.pmp_edges += [off - off % size, off - off % size + size]
        else:
            off = self.r.randrange(0, DATA_BYTES, 4)
            set_addr(i, off)
            self.pmp_edges += [off, off + 4]
        a = {"off": 0, "tor": 1, "na4": 2, "napot": 3}[mode]
        perms = self.r.choice([0, 1, 1, 3, 3, 5, 7, 2, 6, 4])   # X W R; W without R is reserved
        self.emit(f"li {reg}, {0xff << (8 * i):#x}")
        self.emit(f"csrc pmpcfg0, {reg}")
        self.emit(f"li {reg}, {(0x80 | a << 3 | perms) << (8 * i):#x}")
        self.emit(f"csrs pmpcfg0, {reg}")
        self.pmp_locked[i] = mode

    def hazard(self):
        """One forwarding situation, chosen by a counter rather than by
        chance so that the programs between them reach every combination
        scripts/coverage.py asks for: a producer of one of twelve classes
        writes a register, and the instruction 1, 2 or 3 places behind it
        reads that register in one of eighteen roles, with nothing but
        plain arithmetic on other registers in between.

        Where the register is used as an address, the producer is made to
        deliver a usable one (through a multiply by one, a load of a stored
        pointer, a CSR written just before, ...), so that the access really
        happens. SC writes 0 or 1 and cannot do that: its addresses fault
        (mtval shows the forwarded value), and a jump there is not
        generated at all. JAL, JALR and AUIPC deliver code addresses: those
        are loaded from, stored to at an offset that lands in a pad word,
        or jumped to."""
        n = self.hz
        self.hz += 1
        prod = HZ_PRODUCERS[n % 12]
        role = HZ_ROLES[(n // 12) % 18]
        d = 1 + (n // 216) % 3
        free = [x for x in range(1, 31) if x not in self.reserved]
        if len(free) < 5 or (prod == "sc" and role == "jalr.target"):
            self.arith()
            return
        regs = self.r.sample(free, 5)
        t, u, a, b, s = (f"x{x}" for x in regs)
        self.reserved.update(regs)
        end = self.label()
        slot = lambda: f"rnd_scratch + {4 * self.r.randrange(16)}"
        addr_role = role in ("load.addr", "store.addr", "jalr.target", "lr.addr", "sc.addr", "amo.addr")
        code_prod = prod in ("jal", "jalr", "auipc")
        fixed = addr_role and code_prod     # offsets are counted in instructions
        post = []
        off = "0"
        aop = self.r.choice(A_OPS)

        if fixed:
            self.lines += ["        .option push", "        .option norvc", "        .balign 4"]
        if addr_role:
            # ---- what the address should be, and the instructions before
            # the producer
            if role == "jalr.target":
                sym = end
            elif prod == "lui" and role in ("lr.addr", "sc.addr", "amo.addr"):
                sym = "rnd_data"            # 4 KiB aligned: LUI alone reaches it
            elif self.r.random() < 0.5:
                sym = slot()
            else:
                sym = f"rnd_data + {self.r.randrange(0, DATA_BYTES, 4)}"
            if code_prod and role == "sc.addr":
                # A store into the code must not happen: use up whatever
                # reservation there is, so that the SC under test fails.
                self.emit(f"la {u}, {slot()}")
                self.emit(f"sc.w {a}, x0, ({u})")
            if code_prod and role == "amo.addr":
                aop = self.r.choice(["amoor.w", "amoadd.w", "amoxor.w", "amomaxu.w"])   # with x0: writes back what it read
            if prod in ("mul", "div"):
                self.emit(f"la {a}, {sym}")
                self.emit(f"li {b}, 1")
            elif prod in ("load", "lr", "amo"):
                self.emit(f"la {u}, {slot()}")
                self.emit(f"la {a}, {sym}")
                self.emit(f"sw {a}, 0({u})")
            elif prod == "sc":
                self.emit(f"la {u}, {slot()}")
            elif prod == "csr":
                # mscratch carries the address. An interrupt or an exception
                # between writing and reading it would change it (the
                # handler uses mscratch), so interrupts are off for the
                # moment and nothing in between can trap.
                self.emit(f"la {a}, {sym}")
                self.emit(f"csrrci {s}, mstatus, 8")
                self.emit(f"csrw mscratch, {a}")
                post = [f"andi {s}, {s}, 8", f"csrs mstatus, {s}"]
            elif prod == "jalr":
                self.emit(f"la {a}, 1f")
            # ---- the producer
            if prod == "alu":
                self.emit(f"la {t}, {sym}")
            elif prod == "lui":
                self.emit(f"lui {t}, %hi({sym})")
                off = f"%lo({sym})"
            elif prod == "auipc":
                self.emit(f"auipc {t}, 0")
            elif prod == "load":
                self.emit(f"lw {t}, 0({u})")
            elif prod == "mul":
                self.emit(f"mul {t}, {a}, {b}" if self.r.random() < 0.5 else f"mul {t}, {b}, {a}")
            elif prod == "div":
                self.emit(f"{self.r.choice(['div', 'divu'])} {t}, {a}, {b}")
            elif prod == "jal":
                self.emit(f"jal {t}, 1f")
                self.lines.append("1:")
            elif prod == "jalr":
                self.emit(f"jalr {t}, 0({a})")
                self.lines.append("1:")
            elif prod == "csr":
                self.emit(f"csrr {t}, mscratch")
            elif prod == "lr":
                self.emit(f"lr.w {t}, ({u})")
            elif prod == "sc":
                self.emit(f"sc.w {t}, {self.src()}, ({u})")
                off = str(self.r.randrange(-2048, 2048, 4))
            elif prod == "amo":
                self.emit(f"amoor.w {t}, x0, ({u})")
            for _ in range(d - 1):
                self.arith()
            # ---- the consumer. With a code address in t (fixed): the
            # consumer is 4 * d bytes behind the producer, and t is the
            # producer's own address (AUIPC) or four more (the link value).
            back = 4 * d - (0 if prod == "auipc" else 4)
            if role == "load.addr":
                if fixed:
                    off = str(self.r.choice([-4, 0, 4, 8]))
                self.emit(f"{self.r.choice(LOADS)[0]} {self.dst()}, {off}({t})")
            elif role == "store.addr":
                if fixed:       # into the pad word behind the jump that follows
                    self.emit(f"{self.r.choice(STORES)[0]} {self.src()}, {back + 8}({t})")
                    self.emit(f"j {end}")
                    self.emit(".word 0")
                else:
                    self.emit(f"{self.r.choice(STORES)[0]} {self.src()}, {off}({t})")
            elif role == "jalr.target":
                self.emit(f"jalr {self.dst()}, {back + 4 if fixed else off}({t})")
            elif role == "lr.addr":
                self.emit(f"lr.w {self.dst()}, ({t})")
            elif role == "sc.addr":
                self.emit(f"sc.w {self.dst()}, {self.src()}, ({t})")
            else:
                self.emit(f"{aop} {self.dst()}, {'x0' if fixed else self.src()}, ({t})")
        else:
            # ---- a value: any producer will do
            if role in ("store.data", "sc.data", "amo.data") or prod in ("load", "lr", "sc", "amo"):
                self.emit(f"la {u}, {slot()}")
            if role == "sc.data" or (prod == "sc" and self.r.random() < 0.5):
                self.emit(f"lr.w {a}, ({u})")       # so that the SC stores
            if prod == "jalr":
                self.emit(f"la {a}, 1f")
            if prod == "alu":
                k = self.r.random()
                if k < 0.5:
                    self.emit(f"{self.r.choice(R_OPS)} {t}, {self.src()}, {self.src()}")
                elif k < 0.8:
                    self.emit(f"{self.r.choice(I_OPS)} {t}, {self.src()}, {self.imm12()}")
                else:
                    self.emit(f"{self.r.choice(SH_OPS)} {t}, {self.src()}, {self.r.randrange(32)}")
            elif prod in ("lui", "auipc"):
                self.emit(f"{prod} {t}, {self.r.getrandbits(20)}")
            elif prod == "load":
                op, size = self.r.choice(LOADS)
                self.emit(f"{op} {t}, {self.r.randrange(0, 4, size)}({u})")
            elif prod == "mul":
                self.emit(f"{self.r.choice(M_OPS[:4])} {t}, {self.src()}, {self.src()}")
            elif prod == "div":
                self.emit(f"{self.r.choice(M_OPS[4:])} {t}, {self.src()}, {self.src()}")
            elif prod == "jal":
                self.emit(f"jal {t}, 1f")
                self.lines.append("1:")
            elif prod == "jalr":
                self.emit(f"jalr {t}, 0({a})")
                self.lines.append("1:")
            elif prod == "csr":
                self.emit(f"csrr {t}, {self.r.choice(['mscratch', 'mepc', 'mcause', 'mtval', 'misa', 'mstatus', 'mie'])}")
            elif prod == "lr":
                self.emit(f"lr.w {t}, ({u})")
            elif prod == "sc":
                self.emit(f"sc.w {t}, {self.src()}, ({u})")
            else:
                self.emit(f"{aop} {t}, {self.src()}, ({u})")
            for _ in range(d - 1):
                self.arith()
            first = role.endswith("rs1")
            x, y = (t, self.src()) if first else (self.src(), t)
            if role.startswith("alu"):
                k = self.r.random()
                if not first or k < 0.5:
                    self.emit(f"{self.r.choice(R_OPS)} {self.dst()}, {x}, {y}")
                elif k < 0.8:
                    self.emit(f"{self.r.choice(I_OPS)} {self.dst()}, {t}, {self.imm12()}")
                else:
                    self.emit(f"{self.r.choice(SH_OPS)} {self.dst()}, {t}, {self.r.randrange(32)}")
            elif role == "store.data":
                op, size = self.r.choice(STORES)
                self.emit(f"{op} {t}, {self.r.randrange(0, 4, size)}({u})")
            elif role.startswith("branch"):
                self.emit(f"{self.r.choice(BR_OPS)} {x}, {y}, {end}")
                self.arith()
            elif role.startswith("mul"):
                self.emit(f"{self.r.choice(M_OPS[:4])} {self.dst()}, {x}, {y}")
            elif role.startswith("div"):
                self.emit(f"{self.r.choice(M_OPS[4:])} {self.dst()}, {x}, {y}")
            elif role == "csr.rs1":
                self.emit(f"{self.r.choice(CSR_OPS)} {self.dst()}, mscratch, {t}")
            elif role == "sc.data":
                self.emit(f"sc.w {self.dst()}, {t}, ({u})")
            else:
                self.emit(f"{aop} {self.dst()}, {t}, ({u})")
        self.place(end)
        if fixed:
            self.lines.append("        .option pop")
        for line in post:
            self.emit(line)
        self.reserved.difference_update(regs)

    def one_of(self, cls, u, target, after):
        """One instruction of class `cls` (scripts/coverage.py's classes),
        for pair(): u points at a scratch word, `target` holds the address
        of the label `after`, which the caller places behind it."""
        r = self.r
        same = self.src()
        if cls == "alu":
            self.emit(f"{r.choice(R_OPS)} {self.dst()}, {self.src()}, {self.src()}")
        elif cls in ("lui", "auipc"):
            self.emit(f"{cls} {self.dst()}, {r.getrandbits(20)}")
        elif cls == "load":
            op, size = r.choice(LOADS)
            self.emit(f"{op} {self.dst()}, {r.randrange(0, 4, size)}({u})")
        elif cls == "store":
            op, size = r.choice(STORES)
            self.emit(f"{op} {self.src()}, {r.randrange(0, 4, size)}({u})")
        elif cls == "branch:taken":
            self.emit(f"{r.choice(['beq', 'bge', 'bgeu'])} {same}, {same}, {after}")
            self.emit(".word 0")        # skipped
        elif cls == "branch:not":
            self.emit(f"{r.choice(['bne', 'blt', 'bltu'])} {same}, {same}, {after}")
        elif cls == "jal":
            self.emit(f"jal {self.dst()}, {after}")
            self.emit(".word 0")
        elif cls == "jalr":
            self.emit(f"jalr {self.dst()}, 0({target})")
            self.emit(".word 0")
        elif cls == "mul":
            self.emit(f"{r.choice(M_OPS[:4])} {self.dst()}, {self.src()}, {self.src()}")
        elif cls == "div":
            self.emit(f"{r.choice(M_OPS[4:])} {self.dst()}, {self.src()}, {self.src()}")
        elif cls == "csr":
            self.emit(f"{r.choice(CSR_OPS)} {self.dst()}, {r.choice(['mscratch', 'mepc', 'mcause', 'mtval'])}, {self.src()}")
        elif cls == "lr":
            self.emit(f"lr.w {self.dst()}, ({u})")
        elif cls == "sc":
            self.emit(f"sc.w {self.dst()}, {self.src()}, ({u})")
        elif cls == "amo":
            self.emit(f"{r.choice(A_OPS)} {self.dst()}, {self.src()}, ({u})")
        else:
            self.emit(r.choice(["fence", "wfi", "fence.i"]))

    def pair(self):
        """Two instructions one straight after the other, of classes chosen
        by a counter: every ordered pair of sixteen classes (a load behind
        a taken branch, a JALR behind an SC, ...). Their pointers are set up
        beforehand, so that nothing stands between the two."""
        n = self.pq
        self.pq += 1
        free = [x for x in range(1, 31) if x not in self.reserved]
        if len(free) < 4:
            self.arith()
            return
        regs = self.r.sample(free, 3)
        u, a, b = (f"x{x}" for x in regs)
        self.reserved.update(regs)
        mid, end = self.label(), self.label()
        self.emit(f"la {u}, rnd_scratch + {4 * self.r.randrange(16)}")
        self.emit(f"la {a}, {mid}")
        self.emit(f"la {b}, {end}")
        self.one_of(PAIR_CLASSES[n % 16], u, a, mid)
        self.place(mid)
        self.one_of(PAIR_CLASSES[(n // 16) % 16], u, b, end)
        self.place(end)
        self.reserved.difference_update(regs)

    def branch(self, depth):
        skip = self.label()
        a, b = self.src(), self.src()
        if self.r.random() < 0.25:
            b = a                                            # force eq / ge outcomes
        self.emit(f"{self.r.choice(BR_OPS)} {a}, {b}, {skip}")
        self.block(self.r.randint(1, 6), depth + 1)
        self.place(skip)

    def loop(self, depth):
        free = [n for n in range(1, 31) if n not in self.reserved]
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
        free = [n for n in range(1, 31) if n not in self.reserved]
        link = self.r.choice(free)
        name = self.label()
        self.emit(f"jal x{link}, {name}")
        # Generate the body now, into a side buffer, with the link reserved.
        saved, self.lines = self.lines, []
        self.reserved.add(link)
        for _ in range(self.r.randint(1, 6)):
            k = self.r.random()
            (self.arith() if k < 0.55 else self.muldiv() if k < 0.65 else self.mem() if k < 0.9
             else self.csr() if k < 0.95 else self.trap())
        self.emit(f"jalr {self.dst()}, 0(x{link})")
        self.reserved.discard(link)
        self.subs.append((name, self.lines))
        self.lines = saved

    def block(self, n, depth):
        for _ in range(n):
            if self.budget <= 0:
                return
            k = self.r.random()
            if k < 0.36:
                self.arith()
            elif k < 0.42:
                self.muldiv()
            elif k < 0.49:
                self.compressed()               # (plain arithmetic without C)
            elif k < 0.57:
                self.mem()
            elif k < 0.62:
                self.atomic()
            elif k < 0.68:
                self.csr()
            elif k < 0.72:
                self.trap()
            elif k < 0.75:
                self.irq_ctl()
            elif k < 0.78 and depth == 0:
                self.pmp_lock()
            elif k < 0.85 and depth < 4:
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
               "_start:",
               f"        la x{HANDLER_REG}, {'rnd_vector + 1' if self.seed % 2 else 'rnd_handler'}",
               f"        csrw mtvec, x{HANDLER_REG}"]
        for n in range(1, 32):
            out.append(f"        li x{n}, {self.word():#010x}")
        # Interrupts on, once every register has a defined value (the
        # handler saves and restores x30).
        out += [f"        li x{HANDLER_REG}, 0x888",
                f"        csrw mie, x{HANDLER_REG}",
                "        csrsi mstatus, 8"]
        while self.budget > 0:
            self.block(8, 0)
            # Between the blocks, where every instruction is certain to be
            # executed (inside a block it may be skipped by a branch): the
            # systematic sequences. They do not count against the size of
            # the program; there are 648 + 256 of them to get through,
            # several times over.
            left = self.budget
            for _ in range(4):
                self.hazard()
            self.pair()
            self.pair()
            self.budget = left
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
                "        .balign 4",
                "        .option norvc  # the vector's entries must be four bytes each",
                "rnd_vector:            # vectored mtvec (odd seeds): every entry leads to the handler",
                *["        j rnd_handler"] * 16,
                "rnd_handler:",
                "        # A divide of its own: whatever was in the divider when the",
                "        # trap discarded it must not come out here.",
                f"        csrr x{HANDLER_REG}, mepc",
                f"        divu x{HANDLER_REG}, x{HANDLER_REG}, x{HANDLER_REG}",
                f"        csrr x{HANDLER_REG}, mcause",
                f"        bltz x{HANDLER_REG}, rnd_irq",
                *([f"        csrr x{HANDLER_REG}, mepc       # exception: skip the instruction that trapped",
                   f"        addi x{HANDLER_REG}, x{HANDLER_REG}, 4",
                   f"        csrw mepc, x{HANDLER_REG}",
                   "        mret"] if not self.rvc else
                  ["        csrw mscratch, x30      # exception: skip the instruction that trapped,",
                   "        csrr x30, mepc          # which is 2 bytes long unless its low bits are 11",
                   f"        lhu x{HANDLER_REG}, 0(x30)",
                   f"        andi x{HANDLER_REG}, x{HANDLER_REG}, 3",
                   f"        addi x{HANDLER_REG}, x{HANDLER_REG}, -3",
                   "        addi x30, x30, 2",
                   f"        bnez x{HANDLER_REG}, 1f",
                   "        addi x30, x30, 2",
                   "1:      csrw mepc, x30",
                   "        csrr x30, mscratch",
                   "        mret"]),
                "rnd_irq:               # interrupt: remove the request and resume",
                f"        andi x{HANDLER_REG}, x{HANDLER_REG}, 15",
                f"        addi x{HANDLER_REG}, x{HANDLER_REG}, -3",
                f"        beqz x{HANDLER_REG}, rnd_soft",
                f"        addi x{HANDLER_REG}, x{HANDLER_REG}, -4",
                f"        beqz x{HANDLER_REG}, rnd_timer",
                *([f"        addi x{HANDLER_REG}, x{HANDLER_REG}, -4",
                   f"        beqz x{HANDLER_REG}, rnd_ext",
                   f"        li x{HANDLER_REG}, 0x222         # a supervisor interrupt: clear SEIP, STIP, SSIP",
                   f"        csrc mip, x{HANDLER_REG}",
                   "        mret",
                   "rnd_ext:"] if self.smode else []),
                f"        lui x{HANDLER_REG}, 0x3000        # external: clear extirq",
                f"        sw x0, 0(x{HANDLER_REG})",
                "        mret",
                "rnd_soft:",
                f"        lui x{HANDLER_REG}, 0x2000        # software: clear msip",
                f"        sw x0, 0(x{HANDLER_REG})",
                "        mret",
                "rnd_timer:             # timer: mtimecmp = all ones",
                "        csrw mscratch, x30",
                "        li x30, -1",
                f"        lui x{HANDLER_REG}, 0x2004",
                f"        sw x30, 0(x{HANDLER_REG})",
                f"        sw x30, 4(x{HANDLER_REG})",
                "        csrr x30, mscratch",
                "        mret",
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
        # Sixteen words behind the data region, which no PMP entry of the
        # program ever covers: accesses here always succeed (hazard()).
        out.append("rnd_scratch:")
        for _ in range(16):
            out.append(f"        .word {self.word():#010x}")
        # The second region (mem()): as large as the first.
        out.append(f"        .space {FAR_BYTES - DATA_BYTES - 64}")
        out.append("rnd_far:")
        for _ in range(DATA_BYTES // 4):
            out.append(f"        .word {self.word():#010x}")
        return "\n".join(out) + "\n"


def generate(seed, size=400, rvc=1, smode=0):
    return Gen(seed, size, rvc, smode).program()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("seed", type=int)
    ap.add_argument("--size", type=int, default=400,
                    help="approximate number of static instructions (default 400)")
    ap.add_argument("--rvc", type=int, default=1, choices=[0, 1],
                    help="0: for a core without the C extension (default 1)")
    a = ap.parse_args()
    print(generate(a.seed, a.size, a.rvc), end="")


if __name__ == "__main__":
    main()
