#!/usr/bin/env python3
"""Generate a random program that runs in machine, supervisor and user mode
under Sv32 paging, for a core built with SUPERVISOR = 1.

Usage: scripts/gen_random_s.py <seed> [--size N] > prog.S

Like scripts/gen_random.py, the same seed always gives the same program and
correctness is judged by comparing the retire trace with the reference
model. That generator covers the instruction set; this one is about
privilege and translation, and its programs are straight-line code (plus
forward branches) so that they always end.

The image (everything at fixed offsets from 0x8000_0000, one section):

  0x00000  boot code, the machine and supervisor trap handlers, the body
  0x08000  tohost
  0x09000  the handlers' save areas
  0x10000  page tables: two root tables (A and B), a second-level table for
           the user alias of the code, two second-level tables of data pages
  0x20000  eight data pages; the last one holds nothing but `jr x30`

The same code is reachable in three ways: at its physical address in machine
mode, at the same address through a supervisor megapage that maps all of RAM
(in every page table), and at 0x4000_0000 through user pages. The body
changes mode by a "system call" (x29 = 2, 3, 4 for U, S, M, then ECALL): the
handler returns to the next instruction at the alias of that mode. So one
body runs in all three modes, switching at random places.

What the body does:
  * arithmetic, to keep the registers changing
  * loads, stores, LR/SC and AMOs at addresses from a pool: data pages
    through second-level entries with every kind of permission (valid or
    not, R/W/X, user or supervisor, A and D set or clear), through
    megapages (user, supervisor, misaligned), through pointers that are
    not allowed, entries that lie beyond 4 GiB or where there is no memory,
    at page ends so that an access spans two pages, at the identity mapping
    and at addresses with no mapping at all
  * jumps to data pages (page faults on the fetch, or one `jr x30` executed
    there when the page is executable for the current mode)
  * rewrites of page-table entries, each followed by SFENCE.VMA
  * CSR instructions: the mstatus/sstatus bits that govern translation
    (MPRV with MPP, SUM, MXR), interrupt enables and delegation, the
    supervisor software interrupt, counter enables, the scratch and trap
    registers, and satp (the other root table, or no translation)
  * ECALL, EBREAK, WFI, illegal instructions, SFENCE.VMA
  * forward branches

Traps are handled in machine mode or, where medeleg/mideleg say so (set at
random at the start and changed by the body), by an identical handler in
supervisor mode. A handler skips the instruction that trapped (every
instruction that can trap is four bytes long: .option norvc), returns to
x30 after a failed jump, and removes the request of an interrupt. The
machine interrupts come from the testbench at random times (+irq=<seed>).
PMP entry 0 covers part of the data pages with random permissions, entry 1
allows everything else.

Registers: x29 (system call number), x30 (where to go on after a jump that
may fail) and x31 (the handlers' scratch) are not used by the body's
arithmetic; the handlers preserve everything.

What the programs deliberately never do, because the reference model has no
TLB and the comparison would then fail for a reason that is no bug: change a
page-table entry without SFENCE.VMA, set mstatus.TVM (SFENCE.VMA would trap
in supervisor mode after the entry was written), or raise STIP or SEIP
(a supervisor-mode handler cannot remove them).
"""
import argparse
import random

RAM = 0x80000000
USER = 0x40000000           # user alias of the code pages
CODE_PAGES = 8              # the body must fit in 0x8000 bytes
OFF_TOHOST, OFF_SAVE = 0x8000, 0x9000
OFF_ROOT_A, OFF_ROOT_B, OFF_L0_CODE, OFF_L0_A, OFF_L0_B = 0x10000, 0x11000, 0x12000, 0x13000, 0x14000
OFF_DATA = 0x20000
DATA_PAGES = 8              # the last is the page of `jr x30`
EXEC_PAGE = DATA_PAGES - 1

V, R, W, X, U, G, A, D = 1, 2, 4, 8, 16, 32, 64, 128

# Root-table slots (virtual address = slot << 22).
SLOT_KERNEL = RAM >> 22     # megapage: all of RAM, supervisor, RWX
SLOT_CODE = USER >> 22      # pointer: the user alias of the code
SLOT_DATA = 0x040           # pointer: the data pages, 4 KiB each
SLOT_MEGA = 0x030           # megapages of RAM with varying permissions
SLOT_MEGA2 = 0x031
SLOT_BAD = 0x032            # 0x032..0x038: entries that cannot be used (see root())
DATA_VA = SLOT_DATA << 22

BODY_REGS = list(range(1, 29))
R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and", "mul", "mulhu", "divu", "rem"]
ILLEGAL_WORDS = [0x00000000, 0xffffffff, 0x04a50533, 0x00053503, 0x0000007f, 0x34004073,
                 0x30200073 | (1 << 15)]    # the last: MRET with a non-zero rs1 field


def pte(ppn, flags):
    return ((ppn << 10) | flags) & 0xffffffff


class Gen:
    def __init__(self, seed, size):
        self.r = random.Random(0x5000000 + seed)
        self.seed = seed
        self.size = size
        self.lines = []
        self.nlabel = 0

    def emit(self, text):
        self.lines.append("        " + text)

    def label(self):
        self.nlabel += 1
        return f"L{self.nlabel}"

    def reg(self):
        return self.r.choice(BODY_REGS)

    # ------------------------------------------------------- page tables
    def leaf_flags(self, executable=False):
        """Flags of a second-level entry for a data page: mostly usable,
        often with something missing."""
        r = self.r
        k = r.randrange(12)
        if k == 0:
            return r.choice([0, R | W | U | A | D & ~V, W | V | A | D, W | X | V | U | A | D])  # invalid or reserved
        f = V
        f |= r.choice([R, R, R | W, R | W, R | W, 0 if executable else R])
        if executable:
            f |= X if r.randrange(4) else 0
        if r.randrange(3):
            f |= U
        if r.randrange(6):
            f |= A
        if r.randrange(4):
            f |= D
        if r.randrange(8) == 0:
            f |= G
        if f & (R | W | X) == 0:
            f |= R
        return f

    def data_entry(self, index):
        """Second-level entry `index` of a data table. Entries 24 to 31 map
        the page of `jr x30` and may be executable; nothing stores there.
        The others map data pages 0 to 6 and are never executable."""
        if index >= 24:
            return pte((RAM + OFF_DATA) // 4096 + EXEC_PAGE, self.leaf_flags(executable=True) & ~W)
        page = self.r.randrange(EXEC_PAGE)
        return pte((RAM + OFF_DATA) // 4096 + page, self.leaf_flags())

    def mega_entry(self):
        """A megapage of RAM (or not quite): user or supervisor, sometimes
        misaligned, sometimes lacking A or D. Never executable."""
        r = self.r
        f = V | R | r.choice([W, W, 0]) | r.choice([U, U, 0]) | (A if r.randrange(5) else 0) | (D if r.randrange(4) else 0)
        ppn = RAM >> 12
        if r.randrange(6) == 0:
            ppn |= r.choice([1, 0x200, 0x3ff])      # low bits set: a misaligned megapage
        return pte(ppn, f)

    def root(self, l0_data):
        t = [0] * 1024
        t[SLOT_KERNEL] = pte(RAM >> 12, V | R | W | X | A | D)
        t[SLOT_CODE] = pte((RAM + OFF_L0_CODE) >> 12, V)
        t[SLOT_DATA] = pte((RAM + l0_data) >> 12, V)
        t[SLOT_MEGA] = self.mega_entry()
        t[SLOT_MEGA2] = self.mega_entry()
        t[SLOT_BAD + 0] = pte((RAM + l0_data) >> 12, V | A)             # a pointer with A set
        t[SLOT_BAD + 1] = pte(RAM >> 12, V | W | A | D)                 # W without R
        t[SLOT_BAD + 2] = pte((RAM + OFF_ROOT_A) >> 12, V)              # a table of pointers: no third level
        t[SLOT_BAD + 3] = pte(0x100000 | (RAM >> 12), V | R | W | U | A | D)   # a megapage beyond 4 GiB
        t[SLOT_BAD + 4] = pte(0x30000, V | R | W | U | A | D)           # a megapage where there is no memory
        t[SLOT_BAD + 5] = pte(0x30000, V)                               # a table where there is no memory
        t[SLOT_BAD + 6] = pte(0x100000 | (RAM >> 12), V)                # a table beyond 4 GiB
        return t

    def tables(self):
        self.l0 = {OFF_L0_A: [self.data_entry(i) if i < 32 else 0 for i in range(1024)],
                   OFF_L0_B: [self.data_entry(i) if i < 32 else 0 for i in range(1024)]}
        self.roots = {OFF_ROOT_A: self.root(OFF_L0_A), OFF_ROOT_B: self.root(OFF_L0_B)}
        self.l0_code = [pte((RAM >> 12) + i, V | R | X | U | A | D) if i < 16 else 0 for i in range(1024)]

    # ------------------------------------------------------ address pool
    def page_off(self, size_align=True):
        """An offset in a page: often at an end, so that an access reaches
        into the next page or stays just inside."""
        r = self.r
        k = r.randrange(8)
        if k == 0:
            return r.choice([0, 1, 2, 3])
        if k <= 2:
            return r.choice([4092, 4093, 4094, 4095, 4088])
        return r.randrange(0, 4096, 4) if size_align or r.randrange(4) else r.randrange(4096)

    def data_addr(self, store):
        """A virtual address to load from (or, `store`, that may be written:
        never one that can reach the page of `jr x30`, the code or the page
        tables, whatever the tables say)."""
        r = self.r
        k = r.randrange(20)
        off = self.page_off(size_align=False)
        if k < 9:                                   # the data pages, 4 KiB entries
            # (Entry 23 is left out for stores: an access at its end would
            # reach into entry 24.)
            index = r.randrange(23) if store else r.randrange(32)
            if index == 31:
                off = min(off, 4088)
            return DATA_VA + 4096 * index + off
        if k < 13:                                  # ... through a megapage
            return ((SLOT_MEGA if k < 11 else SLOT_MEGA2) << 22) + OFF_DATA + 4096 * r.randrange(EXEC_PAGE - 1) + off
        if k < 15:                                  # ... through the kernel's megapage (identity)
            return RAM + OFF_DATA + 4096 * r.randrange(EXEC_PAGE - 1) + off
        if k < 18:                                  # entries that cannot be used
            slot = SLOT_BAD + r.randrange(7)
            # Slot +2 reads root table A as a second-level table: only the
            # indices of its pointers, which fault.
            index = r.choice([SLOT_CODE, SLOT_DATA, SLOT_BAD, SLOT_BAD + 2]) if slot == SLOT_BAD + 2 else r.randrange(1024)
            return (slot << 22) + 4096 * index + (off & ~3)
        if k == 18:                                 # no entry at all
            return r.choice([0x20000000, 0x00400000, 0xc0000000, 0x7fc00000]) + off
        return DATA_VA + 4096 * r.randrange(32, 64) + off   # second-level entry that is zero

    def li(self, reg, value):
        self.emit(f"li x{reg}, 0x{value & 0xffffffff:x}")

    # ------------------------------------------------------------ the body
    def arith(self):
        r = self.r
        for _ in range(r.randrange(1, 4)):
            if r.randrange(3):
                self.emit(f"{r.choice(R_OPS)} x{self.reg()}, x{self.reg()}, x{self.reg()}")
            else:
                self.emit(f"addi x{self.reg()}, x{self.reg()}, {r.randrange(-2048, 2048)}")

    def risky(self, text):
        """An instruction that may trap: four bytes, so that the handler can
        skip it without looking at it."""
        self.emit(".option push")
        self.emit(".option norvc")
        self.emit(text)
        self.emit(".option pop")

    def mem(self):
        r = self.r
        store = r.randrange(2) == 0
        base = self.reg()
        addr = self.data_addr(store)
        disp = r.choice([0, 0, 0, 4, -4, 8, 1, -1, 2])
        self.li(base, addr - disp)
        for _ in range(r.randrange(1, 4)):
            if store:
                # (The data register may be the base register: any value will do.)
                self.risky(f"{r.choice(['sb', 'sh', 'sw', 'sw'])} x{self.reg()}, {disp}(x{base})")
            else:
                dst = r.choice([x for x in BODY_REGS if x != base])
                self.risky(f"{r.choice(['lb', 'lbu', 'lh', 'lhu', 'lw', 'lw'])} x{dst}, {disp}(x{base})")

    def atomic(self):
        r = self.r
        base = self.reg()
        addr = self.data_addr(True)
        if r.randrange(8):
            addr &= ~3
            if addr & 0xfff == 0xffc and r.randrange(2):
                addr -= 4
        self.li(base, addr)
        others = [x for x in BODY_REGS if x != base]
        k = r.randrange(4)
        if k == 0:
            self.risky(f"lr.w x{r.choice(others)}, (x{base})")
            self.risky(f"sc.w x{r.choice(others)}, x{self.reg()}, (x{base})")
        elif k == 1:
            self.risky(f"sc.w x{r.choice(others)}, x{self.reg()}, (x{base})")
        else:
            op = r.choice(["amoswap.w", "amoadd.w", "amoxor.w", "amoand.w", "amoor.w",
                           "amomin.w", "amomax.w", "amominu.w", "amomaxu.w"])
            self.risky(f"{op} x{r.choice(others)}, x{self.reg()}, (x{base})")

    def jump(self):
        """Jump to a data page. If the fetch faults the handler continues at
        x30; if it does not, the page says `jr x30`."""
        r = self.r
        t = self.reg()
        back = self.label()
        k = r.randrange(8)
        if k < 5:
            target = DATA_VA + 4096 * r.randrange(24, 32) + r.randrange(0, 4092, 4)
        elif k == 5:
            target = DATA_VA + 4096 * r.randrange(0, 24) + r.randrange(0, 4092, 4)    # never executable
        elif k == 6:
            target = ((SLOT_BAD + r.choice([0, 1, 3, 4, 5, 6])) << 22) + r.randrange(0, 4092, 4)
        else:
            # No entry; no memory. (Not an address whose bits 29:15 are all
            # zero: the handlers take those for the code itself.)
            target = r.choice([0x20000000, 0xc0400000, RAM + 0x00200000])
        self.emit(f"la x30, {back}")
        self.li(t, target | r.randrange(2))         # bit 0 of a JALR target is ignored
        self.risky(f"jr x{t}")
        self.emit(".balign 4")
        self.lines.append(f"{back}:")

    def pte_edit(self):
        """Rewrite an entry of a data table or a megapage entry, through the
        identity mapping, then SFENCE.VMA."""
        r = self.r
        t, v = r.sample(BODY_REGS, 2)
        if r.randrange(4):
            table = r.choice([OFF_L0_A, OFF_L0_B])
            index = r.randrange(32)
            value = self.data_entry(index)
        else:
            table = r.choice([OFF_ROOT_A, OFF_ROOT_B])
            index = r.choice([SLOT_MEGA, SLOT_MEGA2])
            value = self.mega_entry()
        self.li(t, RAM + table + 4 * index)
        self.li(v, value)
        self.risky(f"sw x{v}, 0(x{t})")
        k = r.randrange(3)
        self.risky("sfence.vma" if k == 0 else f"sfence.vma x{self.reg()}, x0" if k == 1 else
                   f"sfence.vma x{self.reg()}, x{self.reg()}")

    def csr(self):
        r = self.r
        t = self.reg()
        k = r.randrange(16)
        if k < 4:       # translation controls and interrupt enables in mstatus / sstatus
            bits = r.choice([0x20000, 0x20000, 0x40000, 0x80000, 0x8, 0x2, 0x80, 0x20, 0x100, 0x800, 0x1000, 0x1800,
                             0x60000, 0xc0000, 0xe0000, 0x2000a])
            self.li(t, bits)
            self.emit(f"{r.choice(['csrs', 'csrc'])} {r.choice(['mstatus', 'mstatus', 'sstatus'])}, x{t}")
        elif k < 6:     # interrupt enables
            self.li(t, r.choice([0x2, 0x8, 0x80, 0x800, 0x888, 0x88a, 0xaaa]))
            self.emit(f"{r.choice(['csrs', 'csrs', 'csrc'])} {r.choice(['mie', 'mie', 'sie'])}, x{t}")
        elif k < 8:     # the supervisor software interrupt
            self.li(t, 2)
            self.emit(f"{r.choice(['csrs', 'csrs', 'csrc'])} {r.choice(['mip', 'sip', 'sip'])}, x{t}")
        elif k == 8:    # delegation
            if r.randrange(2):
                self.li(t, r.choice([0, 2, 0x222]))
                self.emit(f"csrw mideleg, x{t}")
            else:
                self.li(t, self.medeleg())
                self.emit(f"csrw medeleg, x{t}")
        elif k == 9:    # satp: the other table, the same one again, or none
            root = r.choice([OFF_ROOT_A, OFF_ROOT_B])
            self.li(t, ((RAM + root) >> 12) | (0x80000000 if r.randrange(5) else 0))
            self.emit(f"csrw satp, x{t}")
        elif k == 10:   # counter enables, and the counter they guard
            self.li(t, r.randrange(8))
            self.emit(f"csrw {r.choice(['mcounteren', 'scounteren'])}, x{t}")
            self.emit(f"csrr x{self.reg()}, {r.choice(['instret', 'instreth'])}")
        elif k < 14:    # read anything
            # (Not mip: when the machine interrupts' requests arrive is only
            # known to the reference model to an instruction or two. sip
            # shows the supervisor bits alone, which only the program sets.)
            name = r.choice(["mstatus", "sstatus", "mie", "sie", "sip", "sip", "medeleg", "mideleg", "satp",
                             "mepc", "sepc", "mcause", "scause", "mtval", "stval", "mscratch", "sscratch",
                             "misa", "mcounteren", "scounteren", "instret", "stvec", "mtvec", "pmpcfg0", "pmpaddr0"])
            self.emit(f"csrr x{self.reg()}, {name}")
        else:           # registers a handler rewrites anyway
            name = r.choice(["sscratch", "mscratch", "sepc", "mepc", "scause", "mcause", "stval", "mtval"])
            self.emit(f"{r.choice(['csrrw', 'csrrs', 'csrrc'])} x{self.reg()}, {name}, x{self.reg()}")

    def medeleg(self):
        r = self.r
        return r.choice([0, 0xb1ff, 0xb3ff, 0xb000, 0x0100, 0x00ff, r.randrange(1 << 16) & 0xb3ff])

    def system(self):
        r = self.r
        k = r.randrange(6)
        if k == 0:
            self.risky("ecall")
        elif k == 1:
            self.risky("ebreak")
        elif k == 2:
            self.risky("wfi")
        elif k == 3:
            self.risky("sfence.vma")
        else:
            self.risky(f".word 0x{r.choice(ILLEGAL_WORDS):08x}")

    def switch(self):
        """Continue in user (2), supervisor (3) or machine (4) mode."""
        self.emit(f"li x29, {self.r.choice([2, 2, 3, 3, 4])}")
        self.risky("ecall")
        self.emit("li x29, 0")

    def branch(self, depth):
        r = self.r
        over = self.label()
        self.emit(f"{r.choice(['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu'])} x{self.reg()}, x{self.reg()}, {over}")
        self.block(r.randrange(1, 4), depth + 1)
        self.lines.append(f"{over}:")

    def block(self, n, depth):
        r = self.r
        for _ in range(n):
            k = r.randrange(100)
            if k < 20:
                self.arith()
            elif k < 50:
                self.mem()
            elif k < 58:
                self.atomic()
            elif k < 66:
                self.jump()
            elif k < 74:
                self.pte_edit()
            elif k < 86:
                self.csr()
            elif k < 90:
                self.system()
            elif k < 96:
                self.switch()
            elif depth < 2:
                self.branch(depth)
            else:
                self.arith()

    # ------------------------------------------------------- the program
    def handler(self, m):
        """The trap handler of machine mode (`m`) or supervisor mode. Both
        do the same; see the module comment."""
        x = "m" if m else "s"
        e = self.emit
        self.lines.append(f"{x}_handler:")
        e(f"csrrw x31, {x}scratch, x31")
        e(f"la x31, {x}_save")
        e("sw x30, 0(x31)")
        e(f"csrr x30, {x}cause")
        e(f"bltz x30, {x}_irq")
        e("addi x31, x30, -1")
        e(f"beqz x31, {x}_fetch")                   # 1: instruction access fault
        e("addi x31, x30, -12")
        e(f"beqz x31, {x}_fetch")                   # 12: instruction page fault
        e("addi x31, x30, -8")
        e("sltiu x31, x31, 4")
        e(f"beqz x31, {x}_skip")                    # not 8..11: skip the instruction
        e(f"beqz x29, {x}_skip")                    # a plain ECALL
        e("addi x31, x29, -1")
        e(f"bnez x31, {x}_switch")
        e("li x30, 1")                              # x29 = 1: the end
        e("la x31, tohost")
        e("sw x30, 0(x31)")
        e("j .")
        self.lines.append(f"{x}_switch:")           # continue after the ECALL in the mode x29 asks for
        e(f"csrr x30, {x}epc")
        e("addi x30, x30, 4")
        e("slli x30, x30, 17")
        e("srli x30, x30, 17")                      # its offset in the code
        e("addi x31, x29, -2")
        e(f"beqz x31, {x}_to_user")
        e("li x31, 0x80000000")
        e("or x30, x30, x31")
        e(f"csrw {x}epc, x30")
        if m:
            # MPRV must be off before MPP is anything but M, or this
            # handler's own loads and stores would be translated. (MRET to
            # a lower mode clears it anyway.)
            e("li x30, 0x1800")                     # MPP = M
            e("addi x31, x29, -3")
            e("bnez x31, 1f")
            e("li x31, 0x21800")
            e("csrc mstatus, x31")
            e("li x30, 0x800")                      # MPP = S
            self.lines.append("1:")
            e("csrs mstatus, x30")
        else:
            e("li x31, 0x100")                      # SPP = S (machine mode is out of reach from here)
            e("csrs sstatus, x31")
        e(f"j {x}_ret")
        self.lines.append(f"{x}_to_user:")
        e(f"li x31, 0x{USER:x}")
        e("or x30, x30, x31")
        e(f"csrw {x}epc, x30")
        e(f"li x31, {'0x21800' if m else '0x100'}")     # MPP = U (and MPRV off, as above)
        e(f"csrc {x}status, x31")
        e(f"j {x}_ret")
        self.lines.append(f"{x}_fetch:")
        e(f"csrr x30, {x}epc")
        e("slli x31, x30, 2")
        e("srli x31, x31, 17")
        e(f"bnez x31, {x}_resume")
        # The code itself could not be fetched where it was being executed
        # (the user alias without translation, say): go on at the same
        # instruction through the identity mapping, in this handler's mode.
        e("slli x30, x30, 17")
        e("srli x30, x30, 17")
        e("li x31, 0x80000000")
        e("or x30, x30, x31")
        e(f"csrw {x}epc, x30")
        e(f"li x31, {'0x1800' if m else '0x100'}")
        e(f"csrs {x}status, x31")
        e(f"j {x}_ret")
        self.lines.append(f"{x}_resume:")           # a jump that failed: x30 says where to go on
        e(f"la x31, {x}_save")
        e("lw x30, 0(x31)")
        e(f"csrw {x}epc, x30")
        e(f"j {x}_ret")
        self.lines.append(f"{x}_skip:")
        e(f"csrr x30, {x}epc")
        e("addi x30, x30, 4")
        e(f"csrw {x}epc, x30")
        self.lines.append(f"{x}_ret:")
        e(f"la x31, {x}_save")
        e("lw x30, 0(x31)")
        e(f"csrrw x31, {x}scratch, x31")
        e(f"{x}ret")
        self.lines.append(f"{x}_irq:")              # remove the request
        if m:
            e("andi x30, x30, 0xff")
            e("addi x31, x30, -3")
            e("bnez x31, 1f")
            e("li x31, 0x02000000")                 # msip
            e("sw x0, 0(x31)")
            e("j m_ret")
            self.lines.append("1:")
            e("addi x31, x30, -7")
            e("bnez x31, 1f")
            e("li x31, 0x02004000")                 # mtimecmp back to all ones
            e("li x30, -1")
            e("sw x30, 0(x31)")
            e("sw x30, 4(x31)")
            e("j m_ret")
            self.lines.append("1:")
            e("addi x31, x30, -11")
            e("bnez x31, 1f")
            e("li x31, 0x03000000")                 # extirq
            e("sw x0, 0(x31)")
            e("j m_ret")
            self.lines.append("1:")
            e("li x31, 0x222")                      # a supervisor interrupt that is not delegated
            e("csrc mip, x31")
            e("j m_ret")
        else:
            e("csrci sip, 2")
            e("j s_ret")

    def program(self):
        r = self.r
        e = self.emit
        self.tables()
        self.lines += [f"// Random supervisor/paging program, seed {self.seed}. Generated by scripts/gen_random_s.py.",
                       "        .section .text.init",
                       "        .globl _start",
                       "        .option norvc",
                       # The tables are placed with .org; the linker must
                       # not shorten the code in front of them afterwards.
                       "        .option norelax",
                       "_start:"]
        e("la x31, m_handler")
        e("csrw mtvec, x31")
        e("la x31, s_handler")
        e("csrw stvec, x31")
        # PMP: entry 0 is part of the data pages with random permissions
        # (often whole pages, the page of `jr x30` among them, so that
        # loads, stores and fetches below machine mode are refused there,
        # and machine mode's own when MPRV is set); entry 1 is everything,
        # allowed. Neither is locked.
        base = RAM + OFF_DATA
        mode = r.randrange(8)
        if mode == 0:       # off
            pmpaddr, cfg = base >> 2, 0
        elif mode == 1:     # NA4: one word, at the end of a page as often as not
            pmpaddr = (base + 4096 * r.randrange(DATA_PAGES) + r.choice([0, 4092, 2048])) >> 2
            cfg = 0x10
        else:               # NAPOT: 8 bytes to 16 KiB, at the start or the end of its slot
            k = r.choice([0, 3, 6, 9, 9, 9, 10, 10, 11])
            size = 8 << k
            slot = max(size, 4096)
            at = base + slot * r.randrange(DATA_PAGES * 4096 // slot) + r.choice([0, slot - size])
            pmpaddr = (at >> 2) | ((1 << k) - 1)
            cfg = 0x18
        cfg |= r.choice([0, 1, 1, 3, 3, 3, 5, 7])
        self.li(31, pmpaddr)
        e("csrw pmpaddr0, x31")
        self.li(31, 0x7fffffff)
        e("csrw pmpaddr1, x31")
        self.li(31, (0x1f << 8) | cfg)
        e("csrw pmpcfg0, x31")
        self.li(31, self.medeleg())
        e("csrw medeleg, x31")
        self.li(31, r.choice([0, 2, 2, 0x222]))
        e("csrw mideleg, x31")
        self.li(31, r.choice([0x888, 0x88a, 0xaaa, 0x80a, 0x082]))
        e("csrw mie, x31")
        self.li(31, r.randrange(8))
        e("csrw mcounteren, x31")
        self.li(31, r.randrange(8))
        e("csrw scounteren, x31")
        self.li(31, ((RAM + r.choice([OFF_ROOT_A, OFF_ROOT_B])) >> 12) | 0x80000000)
        e("csrw satp, x31")
        for x in range(1, 29):
            self.li(x, r.choice([0, 1, 0xffffffff, 0x80000000, r.getrandbits(32), r.getrandbits(32)]))
        e("li x29, 0")
        e("li x30, 0")
        e("li x31, 0")
        if r.randrange(2):
            e("csrsi mstatus, 8")                   # MIE
        e(".option rvc")
        self.lines.append("body:")
        self.block(self.size, 0)
        e("li x29, 1")                              # the end, whatever the mode
        self.risky("ecall")
        e("j .")
        # Align while the assembler still knows that the code before may end
        # at 2 mod 4 (after .option norvc it no longer pads), and check it:
        # a trap vector must be a multiple of four.
        e(".balign 4")
        e(".option norvc")
        self.handler(True)
        self.handler(False)

        # ---- everything else, at fixed offsets
        out = self.lines
        out.append(f"        .org 0x{OFF_TOHOST:x}")
        out.append("        .globl tohost\ntohost: .word 0, 0")
        out.append(f"        .org 0x{OFF_SAVE:x}")
        out.append("m_save: .word 0, 0\ns_save: .word 0, 0")

        def table(off, words):
            out.append(f"        .org 0x{off:x}")
            i = 0
            while i < 1024:                         # runs of zeros as .fill
                if words[i] == 0:
                    j = i
                    while j < 1024 and words[j] == 0:
                        j += 1
                    out.append(f"        .fill {j - i}, 4, 0")
                    i = j
                else:
                    out.append(f"        .word 0x{words[i]:08x}")
                    i += 1
        table(OFF_ROOT_A, self.roots[OFF_ROOT_A])
        table(OFF_ROOT_B, self.roots[OFF_ROOT_B])
        table(OFF_L0_CODE, self.l0_code)
        table(OFF_L0_A, self.l0[OFF_L0_A])
        table(OFF_L0_B, self.l0[OFF_L0_B])
        out.append(f"        .org 0x{OFF_DATA:x}")
        for _ in range(EXEC_PAGE * 4096 // 4 // 8):
            out.append("        .word " + ", ".join(f"0x{r.getrandbits(32):08x}" for _ in range(8)))
        out.append("        .fill 1024, 4, 0x000f0067      // jr x30")
        out.append("        .fill 1024, 4, 0               // (so that an access at the page's end has somewhere to go)")
        return "\n".join(out) + "\n"


def generate(seed, size=250):
    return Gen(seed, size).program()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("seed", type=int)
    ap.add_argument("--size", type=int, default=250)
    a = ap.parse_args()
    print(generate(a.seed, a.size), end="")


if __name__ == "__main__":
    main()
