/* rv32_ref.c - reference instruction-set simulator (the golden model).
 *
 * Plain C99, no dependencies. It takes the same arguments as the RTL
 * testbench (tb/tb_top.v), loads the same hex image, prints the same single
 * "RESULT ..." line and, with +trace=<file>, writes the same retire trace, so
 * the two can be compared line by line (scripts/difftest.py).
 *
 *   +hex=<file>        32-bit little-endian words, loaded at RAM_BASE
 *   +tohost=<hexaddr>  a store of 1 there means PASS, another non-zero value
 *                      v means FAIL at test (v >> 1)
 *   +max_cycles=<n>    instruction limit (default 2,000,000)
 *   +trace=<file>      retire trace, one line per retired instruction
 *   +irqlog=<file>     interrupt log written by the testbench (see below)
 *   +rvc=<0|1>         model a core without (0) or with (1, the default) the
 *                      C extension, like the core's RVC parameter
 *
 * Deliberately written as a direct transcription of the ISA manual, sharing
 * no code or structure with the RTL. Extend it with every new core feature.
 *
 * Current scope: RV32IMAC + Zicsr, machine mode only, exceptions, the three
 * machine interrupts and PMP (PMP_ENTRIES entries, 4-byte granularity). Misaligned loads and stores work. There is no way
 * for a program to stop the model except by writing tohost; a program that
 * traps for ever ends with RESULT TIMEOUT.
 *
 * Interrupts. The model has the testbench's device registers (msip,
 * mtimecmp, mtime, extirq; addresses in tb/tb_top.v) but no notion of time,
 * so it cannot decide by itself when an interrupt arrives. The testbench
 * logs that, counted in trace lines:
 *     R <n> <line>   the interrupt generator raised a request before trace
 *                    line n: 0 sets msip, 1 sets mtimecmp to 0, 2 sets extirq
 *     T <n>          the core took an interrupt as trace line n
 * The model takes an interrupt exactly where the log says, and judges it:
 *   - mstatus.MIE must be set and the interrupt taken must be pending and
 *     enabled in mie. Which one is taken (mcause) is the model's own choice
 *     by the spec's priority (external, software, timer), so a core that
 *     picks another shows up as a trace mismatch.
 *   - an interrupt that is pending and enabled must be taken within
 *     IRQ_MAX_LATENCY trace lines (the core may finish what is already past
 *     its execute stage, no more).
 * The timer request is mtime >= mtimecmp and mtime is not comparable (it
 * counts clock cycles in the testbench). The model knows the request is on
 * when mtimecmp is 0 and off when mtimecmp is all ones; in between it accepts
 * a timer interrupt whenever MTIE allows it and reports MTIP as 0, so tests
 * must not read mip or mtime while the timer is armed that way.
 * A violation ends the run with RESULT ERROR.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAM_BASE  0x80000000u
#define RAM_WORDS (1u << 18)
#define RAM_BYTES (RAM_WORDS * 4u)

static int      rvc = 1;            /* the C extension is there (+rvc=) */
static uint8_t  ram[RAM_BYTES];
static uint32_t x[32];
static uint32_t pc = RAM_BASE;

/* ---- machine-mode CSR state ------------------------------------------- */
static uint32_t mstatus_mie, mstatus_mpie;      /* MPP is hardwired to 3 (M) */
static uint32_t mie, mtvec, mscratch, mepc, mcause, mtval;
static uint64_t mcycle, minstret;
static int      minstret_written;   /* a write suppresses that instruction's increment */

/* ---- device registers (same addresses as tb/tb_top.v) ------------------ */
#define MSIP_ADDR     0x02000000u
#define MTIMECMP_ADDR 0x02004000u
#define MTIME_ADDR    0x0200bff8u
#define EXTIRQ_ADDR   0x03000000u
static uint32_t msip, extirq, mtimecmp[2] = { 0xffffffffu, 0xffffffffu }, mtime[2];

#define IRQ_MAX_LATENCY 3           /* see the header comment */

static int timer_known_on(void)  { return mtimecmp[0] == 0 && mtimecmp[1] == 0; }
static int timer_known_off(void) { return mtimecmp[0] == 0xffffffffu && mtimecmp[1] == 0xffffffffu; }

/* ---- physical memory protection ---------------------------------------- */
#define PMP_ENTRIES 4               /* implemented; the other 12 read as zero */
enum { PMP_R = 1, PMP_W = 2, PMP_X = 4, PMP_L = 0x80 };
static uint8_t  pmpcfg[16];
static uint32_t pmpaddr[16];        /* address bits 33:2 */

/* May machine mode access the byte at addr with permission perm? The
 * lowest-numbered entry whose region contains the byte decides: a locked
 * entry applies its R/W/X bits, an unlocked one (or none at all) allows. */
static int pmp_ok(uint32_t addr, int perm) {
    for (int i = 0; i < 16; i++) {
        int      mode = (pmpcfg[i] >> 3) & 3;
        uint64_t lo, hi, pa = pmpaddr[i];
        if (mode == 0) continue;                                /* OFF */
        if (mode == 1) {                                        /* TOR */
            lo = i ? (uint64_t)pmpaddr[i - 1] << 2 : 0;
            hi = pa << 2;
        } else if (mode == 2) {                                 /* NA4 */
            lo = pa << 2;
            hi = lo + 4;
        } else {                                                /* NAPOT */
            int ones = 0;
            while (ones < 32 && ((pa >> ones) & 1)) ones++;
            /* 8 << ones bytes, at the address with those bits cleared */
            lo = ((pa >> ones) << ones) << 2;
            hi = lo + ((uint64_t)8 << ones);
        }
        if (addr >= lo && addr < hi)
            return !(pmpcfg[i] & PMP_L) || (pmpcfg[i] & perm);
    }
    return 1;
}

#define MISA_VALUE (rvc ? 0x40001105u : 0x40001101u)   /* RV32IMAC or RV32IMA */
#define MIE_MASK   0x00000888u      /* MEIE, MTIE, MSIE */

enum { CAUSE_FETCH_MISALIGNED = 0, CAUSE_FETCH_ACCESS = 1, CAUSE_ILLEGAL = 2,
       CAUSE_BREAKPOINT = 3, CAUSE_LOAD_MISALIGNED = 4, CAUSE_LOAD_ACCESS = 5,
       CAUSE_STORE_MISALIGNED = 6, CAUSE_STORE_ACCESS = 7, CAUSE_ECALL_M = 11 };

/* ---- A extension: the reservation made by LR.W -------------------------- */
/* Set by LR, cleared by every SC (successful or not). Nothing else clears
 * it: not a trap, not a store by this hart to the reserved word. The manual
 * allows all of that; this is the choice the core makes. */
static int      resv_valid;
static uint32_t resv_addr;

/* Read a CSR. Returns 0 if it does not exist. */
static int csr_read(uint32_t addr, uint32_t *v) {
    switch (addr) {
    case 0x300: *v = (mstatus_mie << 3) | (mstatus_mpie << 7) | (3u << 11); return 1;
    case 0x301: *v = MISA_VALUE; return 1;
    case 0x304: *v = mie; return 1;
    case 0x305: *v = mtvec; return 1;
    case 0x310: *v = 0; return 1;                       /* mstatush */
    case 0x340: *v = mscratch; return 1;
    case 0x341: *v = mepc; return 1;
    case 0x342: *v = mcause; return 1;
    case 0x343: *v = mtval; return 1;
    case 0x344: *v = ((extirq & 1) << 11) | ((uint32_t)timer_known_on() << 7) | ((msip & 1) << 3); return 1;
    case 0x7a0: case 0x7a1: case 0x7a2: *v = 0; return 1; /* tselect, tdata1/2: no triggers */
    case 0x3a0: case 0x3a1: case 0x3a2: case 0x3a3: {      /* pmpcfg0-3, four entries each */
        const uint8_t *c = &pmpcfg[4 * (addr - 0x3a0)];
        *v = (uint32_t)c[0] | (uint32_t)c[1] << 8 | (uint32_t)c[2] << 16 | (uint32_t)c[3] << 24;
        return 1;
    }
    case 0xb00: case 0xc00: *v = (uint32_t)mcycle; return 1;
    case 0xb80: case 0xc80: *v = (uint32_t)(mcycle >> 32); return 1;
    case 0xb02: case 0xc02: *v = (uint32_t)minstret; return 1;
    case 0xb82: case 0xc82: *v = (uint32_t)(minstret >> 32); return 1;
    case 0xf11: case 0xf12: case 0xf13: case 0xf14: case 0xf15: *v = 0; return 1;
    default:
        if (addr >= 0x3b0 && addr <= 0x3bf) { *v = pmpaddr[addr - 0x3b0]; return 1; }
        return 0;
    }
}

/* Write a CSR that exists and is not read-only, applying WARL rules. */
static void csr_write(uint32_t addr, uint32_t v) {
    switch (addr) {
    case 0x300: mstatus_mie = (v >> 3) & 1; mstatus_mpie = (v >> 7) & 1; break;
    case 0x304: mie = v & MIE_MASK; break;
    case 0x305: mtvec = v & ~2u; break;                 /* modes 0 (direct) and 1 (vectored) */
    case 0x340: mscratch = v; break;
    case 0x341: mepc = v & (rvc ? ~1u : ~3u); break;    /* IALIGN = 16 with C, else 32 */
    case 0x342: mcause = v & 0x8000001fu; break;
    case 0x343: mtval = v; break;
    case 0xb00: mcycle = (mcycle & 0xffffffff00000000ull) | v; break;
    case 0xb80: mcycle = (mcycle & 0xffffffffull) | ((uint64_t)v << 32); break;
    case 0xb02: minstret = (minstret & 0xffffffff00000000ull) | v; minstret_written = 1; break;
    case 0xb82: minstret = (minstret & 0xffffffffull) | ((uint64_t)v << 32); minstret_written = 1; break;
    case 0x3a0: case 0x3a1: case 0x3a2: case 0x3a3:
        for (int j = 0; j < 4; j++) {
            int     i = 4 * (int)(addr - 0x3a0) + j;
            uint8_t c = (uint8_t)(v >> (8 * j)) & (PMP_L | 0x18 | PMP_X | PMP_W | PMP_R);
            if (!(c & PMP_R)) c &= (uint8_t)~PMP_W;     /* W without R is reserved: W is dropped */
            if (i < PMP_ENTRIES && !(pmpcfg[i] & PMP_L)) pmpcfg[i] = c;
        }
        break;
    default:
        if (addr >= 0x3b0 && addr <= 0x3bf) {
            /* Locked entries cannot be written, nor can the address below
             * a locked TOR entry (it is that entry's lower bound). */
            int i = (int)(addr - 0x3b0);
            int next_tor_locked = i < 15 && (pmpcfg[i + 1] & PMP_L) && ((pmpcfg[i + 1] >> 3) & 3) == 1;
            if (i < PMP_ENTRIES && !(pmpcfg[i] & PMP_L) && !next_tor_locked) pmpaddr[i] = v;
        }
        break;                                          /* misa, mstatush, mip, triggers: writes ignored */
    }
}

static int in_ram(uint32_t addr) { return (uint32_t)(addr - RAM_BASE) < RAM_BYTES; }

/* The word of a device register, or NULL. addr is word-aligned. */
static uint32_t *dev_word(uint32_t addr) {
    switch (addr) {
    case MSIP_ADDR:         return &msip;
    case EXTIRQ_ADDR:       return &extirq;
    case MTIMECMP_ADDR:     return &mtimecmp[0];
    case MTIMECMP_ADDR + 4: return &mtimecmp[1];
    case MTIME_ADDR:        return &mtime[0];
    case MTIME_ADDR + 4:    return &mtime[1];
    default:                return NULL;
    }
}

/* Is there something at this byte address: RAM or a device register? */
static int mapped(uint32_t addr) { return in_ram(addr) || dev_word(addr & ~3u) != NULL; }

/* Can this byte be loaded (PMP_R) or stored to (PMP_W)? */
static int can_access(uint32_t addr, int perm) { return mapped(addr) && pmp_ok(addr, perm); }

static uint32_t read_byte(uint32_t addr) {          /* addr is mapped */
    if (in_ram(addr)) return ram[addr - RAM_BASE];
    return (*dev_word(addr & ~3u) >> (8 * (addr & 3))) & 0xff;
}

static void write_byte(uint32_t addr, uint32_t v) { /* addr is mapped */
    if (in_ram(addr)) { ram[addr - RAM_BASE] = (uint8_t)v; return; }
    uint32_t *w = dev_word(addr & ~3u);
    int sh = 8 * (addr & 3);
    *w = (*w & ~(0xffu << sh)) | ((v & 0xff) << sh);
    msip &= 1; extirq &= 1;                         /* one-bit registers */
}

static uint32_t sext(uint32_t v, int bits) {
    uint32_t m = 1u << (bits - 1);
    return (v ^ m) - m;
}

/* ---- C extension -------------------------------------------------------- */
/* The 32-bit instruction a 16-bit one stands for, or 0 if it is not an
 * instruction (0 is itself illegal as a 32-bit word). RV32C without F and D.
 * Written from the instruction listings of the manual's "C" chapter. */
#define BIT(v, n)       (((v) >> (n)) & 1u)
#define BITS(v, hi, lo) (((v) >> (lo)) & ((1u << ((hi) - (lo) + 1)) - 1))
static uint32_t enc_i(uint32_t imm, uint32_t rs1, uint32_t f3, uint32_t rd, uint32_t op) {
    return (imm & 0xfff) << 20 | rs1 << 15 | f3 << 12 | rd << 7 | op;
}
static uint32_t enc_s(uint32_t imm, uint32_t rs2, uint32_t rs1, uint32_t f3) {
    return BITS(imm, 11, 5) << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | BITS(imm, 4, 0) << 7 | 0x23;
}
static uint32_t enc_r(uint32_t f7, uint32_t rs2, uint32_t rs1, uint32_t f3, uint32_t rd) {
    return f7 << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | rd << 7 | 0x33;
}
static uint32_t enc_j(uint32_t imm, uint32_t rd) {
    return BIT(imm, 20) << 31 | BITS(imm, 10, 1) << 21 | BIT(imm, 11) << 20 | BITS(imm, 19, 12) << 12 | rd << 7 | 0x6f;
}
static uint32_t enc_b(uint32_t imm, uint32_t rs1, uint32_t f3) {
    return BIT(imm, 12) << 31 | BITS(imm, 10, 5) << 25 | rs1 << 15 | f3 << 12 | BITS(imm, 4, 1) << 8 | BIT(imm, 11) << 7 | 0x63;
}
static uint32_t sext(uint32_t v, int bits);

static uint32_t expand_c(uint32_t c) {
    uint32_t quadrant = c & 3, f3 = BITS(c, 15, 13);
    uint32_t r = BITS(c, 11, 7), r2 = BITS(c, 6, 2);            /* full register fields */
    uint32_t ra = 8 + BITS(c, 9, 7), rb = 8 + BITS(c, 4, 2);    /* the three-bit ones: x8-x15 */
    uint32_t imm6 = sext(BIT(c, 12) << 5 | BITS(c, 6, 2), 6);
    uint32_t off_j = sext(BIT(c, 12) << 11 | BIT(c, 11) << 4 | BITS(c, 10, 9) << 8 | BIT(c, 8) << 10 |
                          BIT(c, 7) << 6 | BIT(c, 6) << 7 | BITS(c, 5, 3) << 1 | BIT(c, 2) << 5, 12);
    uint32_t off_b = sext(BIT(c, 12) << 8 | BITS(c, 11, 10) << 3 | BITS(c, 6, 5) << 6 |
                          BITS(c, 4, 3) << 1 | BIT(c, 2) << 5, 9);
    uint32_t uimm;

    if (quadrant == 0) {
        uint32_t off_w = BITS(c, 12, 10) << 3 | BIT(c, 6) << 2 | BIT(c, 5) << 6;
        switch (f3) {
        case 0:                                                 /* C.ADDI4SPN */
            uimm = BITS(c, 12, 11) << 4 | BITS(c, 10, 7) << 6 | BIT(c, 6) << 2 | BIT(c, 5) << 3;
            return uimm ? enc_i(uimm, 2, 0, rb, 0x13) : 0;
        case 2: return enc_i(off_w, ra, 2, rb, 0x03);           /* C.LW */
        case 6: return enc_s(off_w, rb, ra, 2);                 /* C.SW */
        default: return 0;                                      /* reserved, C.FLD, C.FLW, C.FSD, C.FSW */
        }
    }
    if (quadrant == 1) {
        switch (f3) {
        case 0: return enc_i(imm6, r, 0, r, 0x13);              /* C.NOP, C.ADDI */
        case 1: return enc_j(off_j, 1);                         /* C.JAL (RV32 only) */
        case 2: return enc_i(imm6, 0, 0, r, 0x13);              /* C.LI */
        case 3:
            if (r == 2) {                                       /* C.ADDI16SP */
                uint32_t v = sext(BIT(c, 12) << 9 | BIT(c, 6) << 4 | BIT(c, 5) << 6 |
                                  BITS(c, 4, 3) << 7 | BIT(c, 2) << 5, 10);
                return v ? enc_i(v, 2, 0, 2, 0x13) : 0;
            }
            return imm6 ? ((imm6 & 0xfffff) << 12 | r << 7 | 0x37) : 0;    /* C.LUI */
        case 4:
            switch (BITS(c, 11, 10)) {
            case 0: return BIT(c, 12) ? 0 : enc_i(r2, ra, 5, ra, 0x13);             /* C.SRLI */
            case 1: return BIT(c, 12) ? 0 : enc_i(0x400 | r2, ra, 5, ra, 0x13);     /* C.SRAI */
            case 2: return enc_i(imm6, ra, 7, ra, 0x13);                            /* C.ANDI */
            default:
                if (BIT(c, 12)) return 0;                       /* C.SUBW, C.ADDW: RV64; rest reserved */
                switch (BITS(c, 6, 5)) {
                case 0: return enc_r(0x20, rb, ra, 0, ra);      /* C.SUB */
                case 1: return enc_r(0x00, rb, ra, 4, ra);      /* C.XOR */
                case 2: return enc_r(0x00, rb, ra, 6, ra);      /* C.OR  */
                default: return enc_r(0x00, rb, ra, 7, ra);     /* C.AND */
                }
            }
        case 5: return enc_j(off_j, 0);                         /* C.J */
        case 6: return enc_b(off_b, ra, 0);                     /* C.BEQZ */
        default: return enc_b(off_b, ra, 1);                    /* C.BNEZ */
        }
    }
    switch (f3) {                                               /* quadrant 2 */
    case 0: return BIT(c, 12) ? 0 : enc_i(r2, r, 1, r, 0x13);   /* C.SLLI */
    case 2:                                                     /* C.LWSP */
        uimm = BIT(c, 12) << 5 | BITS(c, 6, 4) << 2 | BITS(c, 3, 2) << 6;
        return r ? enc_i(uimm, 2, 2, r, 0x03) : 0;
    case 4:
        if (!BIT(c, 12)) {
            if (r2 == 0) return r ? enc_i(0, r, 0, 0, 0x67) : 0;    /* C.JR */
            return enc_r(0, r2, 0, 0, r);                       /* C.MV */
        }
        if (r2 == 0) return r ? enc_i(0, r, 0, 1, 0x67)         /* C.JALR */
                              : 0x00100073;                     /* C.EBREAK */
        return enc_r(0, r2, r, 0, r);                           /* C.ADD */
    case 6:                                                     /* C.SWSP */
        uimm = BITS(c, 12, 9) << 2 | BITS(c, 8, 7) << 6;
        return enc_s(uimm, r2, 2, 2);
    default: return 0;                                          /* C.FLDSP, C.FLWSP, C.FSDSP, C.FSWSP */
    }
}

static const char *arg_val(int argc, char **argv, const char *key) {
    size_t n = strlen(key);
    for (int i = 1; i < argc; i++)
        if (strncmp(argv[i], key, n) == 0) return argv[i] + n;
    return NULL;
}

int main(int argc, char **argv) {
    const char *hex    = arg_val(argc, argv, "+hex=");
    const char *th     = arg_val(argc, argv, "+tohost=");
    const char *mc     = arg_val(argc, argv, "+max_cycles=");
    const char *trname = arg_val(argc, argv, "+trace=");
    const char *irqname = arg_val(argc, argv, "+irqlog=");
    const char *rvcarg  = arg_val(argc, argv, "+rvc=");
    if (rvcarg) rvc = atoi(rvcarg) != 0;
    uint32_t tohost = th ? (uint32_t)strtoul(th, NULL, 16) : 0xffffffffu;
    uint64_t max_insns = mc ? strtoull(mc, NULL, 10) : 2000000ull;
    FILE *tr = NULL;

    if (!hex) { printf("RESULT ERROR missing +hex=<file>\n"); return 0; }
    FILE *f = fopen(hex, "r");
    if (!f) { printf("RESULT ERROR cannot open %s\n", hex); return 0; }
    {
        uint32_t w, i = 0;
        while (i < RAM_WORDS && fscanf(f, "%x", &w) == 1) {
            ram[4*i] = (uint8_t)w; ram[4*i+1] = (uint8_t)(w >> 8);
            ram[4*i+2] = (uint8_t)(w >> 16); ram[4*i+3] = (uint8_t)(w >> 24);
            i++;
        }
        fclose(f);
    }
    if (trname && !(tr = fopen(trname, "w"))) {
        printf("RESULT ERROR cannot open trace %s\n", trname); return 0;
    }

    /* The interrupt log, in file order (which is time order). */
    struct irq_event { char kind; uint64_t n; int line; } *ev = NULL;
    size_t ev_n = 0, ev_i = 0;
    if (irqname) {
        FILE *lf = fopen(irqname, "r");
        char kind; unsigned long long cnt; size_t cap = 0;
        if (!lf) { printf("RESULT ERROR cannot open interrupt log %s\n", irqname); return 0; }
        while (fscanf(lf, " %c %llu", &kind, &cnt) == 2) {
            int line = 0;
            if (kind == 'R' && fscanf(lf, "%d", &line) != 1) break;
            if (ev_n == cap) {
                cap = cap ? 2 * cap : 256;
                ev = realloc(ev, cap * sizeof *ev);
                if (!ev) { printf("RESULT ERROR out of memory\n"); return 0; }
            }
            ev[ev_n].kind = kind; ev[ev_n].n = cnt; ev[ev_n].line = line; ev_n++;
        }
        fclose(lf);
    }
    int irq_missed = 0;                   /* lines on which a due interrupt was not taken */
    const char *irq_error = NULL;

    uint64_t n = 0;                       /* trace lines so far (retired + trapped) */
    for (;; n++) {
        /* Fetch. pc is even; without C it is a multiple of four (misaligned
         * targets trap at the jump). The instruction is one 16-bit parcel,
         * or two if the low bits of the first are 11; the second may lie in
         * the next word, and fetching it can fail separately. `raw` is the
         * instruction as fetched, `insn` what is executed (the expansion of
         * a compressed instruction). */
        int      fetch_ok = in_ram(pc) && pmp_ok(pc, PMP_X);
        uint32_t fetch_bad = pc;        /* the address that could not be fetched */
        uint32_t raw = 0, insn = 0, len = 4;
        int      c_illegal = 0;
        if (fetch_ok) {
            raw = read_byte(pc) | read_byte(pc + 1) << 8;
            if (rvc && (raw & 3) != 3) {
                len = 2;
                insn = expand_c(raw);
                c_illegal = insn == 0;
            } else if (in_ram(pc + 2) && pmp_ok(pc + 2, PMP_X)) {
                raw |= read_byte(pc + 2) << 16 | read_byte(pc + 3) << 24;
                insn = raw;
            } else {
                fetch_ok = 0; fetch_bad = pc + 2; raw = 0;
            }
        }
        uint32_t opcode = insn & 0x7f, rd = (insn >> 7) & 31, f3 = (insn >> 12) & 7;
        uint32_t rs1 = (insn >> 15) & 31, rs2 = (insn >> 20) & 31, f7 = insn >> 25;
        uint32_t a = x[rs1], b = x[rs2];
        uint32_t imm_i = sext(insn >> 20, 12);
        uint32_t imm_s = sext((f7 << 5) | rd, 12);
        uint32_t imm_b = sext(((insn >> 31) << 12) | (((insn >> 7) & 1) << 11) |
                              (((insn >> 25) & 0x3f) << 5) | (((insn >> 8) & 0xf) << 1), 13);
        uint32_t imm_u = insn & 0xfffff000u;
        uint32_t imm_j = sext(((insn >> 31) << 20) | (((insn >> 12) & 0xff) << 12) |
                              (((insn >> 20) & 1) << 11) | (((insn >> 21) & 0x3ff) << 1), 21);

        /* trap: -1 = none, otherwise the exception cause; tval goes to mtval */
        int      trap = -1, wr_rd = 0;
        uint32_t tval = 0;
        uint32_t rdv = 0, npc = pc + len;
        uint32_t maddr = 0, rmask = 0, wmask = 0, mrdata = 0, mwdata = 0;
        int      csr_wen = 0;
        uint32_t csr_addr = 0, csr_wdata = 0;

        mcycle++;                       /* not comparable with the RTL: it counts instructions here */
        if (++mtime[0] == 0) mtime[1]++;  /* nor is this */
        minstret_written = 0;

        /* ---- interrupts: apply the log up to this trace line ---- */
        {
            int take = 0;
            while (ev_i < ev_n && ev[ev_i].n <= n) {
                if (ev[ev_i].kind == 'R') {
                    if (ev[ev_i].line == 0) msip = 1;
                    else if (ev[ev_i].line == 1) mtimecmp[0] = mtimecmp[1] = 0;
                    else extirq = 1;
                    ev_i++;
                } else if (ev[ev_i].n < n || take) {
                    irq_error = "interrupt log does not follow the trace";
                    break;
                } else {
                    take = 1;
                    ev_i++;
                }
            }
            int ext_due  = (extirq & 1) && (mie & 0x800);
            int soft_due = (msip & 1)   && (mie & 0x008);
            int tmr_due  = timer_known_on() && (mie & 0x080);
            if (!irq_error && take) {
                uint32_t cause = 0;
                if (!mstatus_mie) irq_error = "interrupt taken with mstatus.MIE clear";
                else if (ext_due)  cause = 11;
                else if (soft_due) cause = 3;
                else if ((mie & 0x080) && !timer_known_off()) cause = 7;
                else irq_error = "interrupt taken but none is pending and enabled";
                if (!irq_error) {
                    mepc = pc; mcause = 0x80000000u | cause; mtval = 0;
                    mstatus_mpie = mstatus_mie; mstatus_mie = 0;
                    npc = (mtvec & ~3u) + ((mtvec & 1) ? 4 * cause : 0);   /* vectored mode */
                    if (tr)
                        fprintf(tr, "%08x 00000000 00 00000000 00000000 0 0 00000000 00000000 %08x 1 %08x 00000000 0 000 00000000\n",
                                pc, npc, mcause);
                    if (n >= max_insns) { printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n); break; }
                    pc = npc;
                    irq_missed = 0;
                    continue;
                }
            } else if (!irq_error && mstatus_mie && (ext_due || soft_due || tmr_due)) {
                if (++irq_missed >= IRQ_MAX_LATENCY)
                    irq_error = "an interrupt that is pending and enabled was not taken";
            } else {
                irq_missed = 0;
            }
            if (irq_error) {
                printf("RESULT ERROR %s, at trace line %llu pc=%08x\n", irq_error,
                       (unsigned long long)n + 1, pc);
                break;
            }
        }

#define TRAP(c, v) do { trap = (c); tval = (v); } while (0)
#define ILLEGAL()  TRAP(CAUSE_ILLEGAL, raw)

        if (!fetch_ok) { TRAP(CAUSE_FETCH_ACCESS, fetch_bad); goto done; }
        if (c_illegal) { ILLEGAL(); goto done; }

        switch (opcode) {
        case 0x37: rdv = imm_u; wr_rd = 1; break;                       /* LUI   */
        case 0x17: rdv = pc + imm_u; wr_rd = 1; break;                  /* AUIPC */
        case 0x6f: rdv = pc + len; wr_rd = 1; npc = pc + imm_j; break;  /* JAL   */
        case 0x67:                                                      /* JALR  */
            if (f3 != 0) { ILLEGAL(); break; }
            rdv = pc + len; wr_rd = 1; npc = (a + imm_i) & ~1u;
            break;
        case 0x63: {                                                    /* BRANCH */
            int t;
            switch (f3) {
            case 0: t = a == b; break;
            case 1: t = a != b; break;
            case 4: t = (int32_t)a <  (int32_t)b; break;
            case 5: t = (int32_t)a >= (int32_t)b; break;
            case 6: t = a <  b; break;
            case 7: t = a >= b; break;
            default: t = 0; ILLEGAL(); break;
            }
            if (t) npc = pc + imm_b;
            break;
        }
        /* Loads and stores may be misaligned. An access that crosses a
         * word boundary is two bus accesses, low word first; each can fail
         * on its own (mtval = first failing byte address, which is the
         * access address or the start of the second word). A store whose
         * second half fails has already written its first half. */
        case 0x03: {                                                    /* LOAD */
            uint32_t addr = a + imm_i, size, v = 0;
            uint32_t second = (addr & ~3u) + 4;
            if (f3 == 0 || f3 == 4) size = 1;
            else if (f3 == 1 || f3 == 5) size = 2;
            else if (f3 == 2) size = 4;
            else { ILLEGAL(); break; }
            if (!can_access(addr, PMP_R)) { TRAP(CAUSE_LOAD_ACCESS, addr); break; }
            if ((addr & 3) + size > 4 && !can_access(second, PMP_R)) { TRAP(CAUSE_LOAD_ACCESS, second); break; }
            for (uint32_t i = 0; i < size; i++)
                v |= read_byte(addr + i) << (8 * i);
            maddr = addr; rmask = (1u << size) - 1; mrdata = v;
            if (size == 1 && f3 == 0) v = sext(v, 8);
            if (size == 2 && f3 == 1) v = sext(v, 16);
            rdv = v; wr_rd = 1;
            break;
        }
        case 0x23: {                                                    /* STORE */
            uint32_t addr = a + imm_s, size;
            uint32_t second = (addr & ~3u) + 4;
            if (f3 > 2) { ILLEGAL(); break; }
            size = 1u << f3;
            if (!can_access(addr, PMP_W)) { TRAP(CAUSE_STORE_ACCESS, addr); break; }
            for (uint32_t i = 0; i < size; i++) {
                if (addr + i == second && !can_access(second, PMP_W)) { TRAP(CAUSE_STORE_ACCESS, second); break; }
                write_byte(addr + i, b >> (8 * i));
            }
            if (trap >= 0) break;
            maddr = addr; wmask = (1u << size) - 1;
            mwdata = (size == 4) ? b : (b & ((1u << (8 * size)) - 1));
            break;
        }
        case 0x13: {                                                    /* OP-IMM */
            uint32_t sh = rs2;
            switch (f3) {
            case 0: rdv = a + imm_i; break;
            case 1: if (f7 != 0) ILLEGAL(); rdv = a << sh; break;
            case 2: rdv = (int32_t)a < (int32_t)imm_i; break;
            case 3: rdv = a < imm_i; break;
            case 4: rdv = a ^ imm_i; break;
            case 5:
                if (f7 == 0x00) rdv = a >> sh;
                else if (f7 == 0x20) rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
                else ILLEGAL();
                break;
            case 6: rdv = a | imm_i; break;
            case 7: rdv = a & imm_i; break;
            }
            wr_rd = 1;
            break;
        }
        case 0x33: {                                                    /* OP */
            uint32_t sh = b & 31;
            if (f7 == 0x00) {
                switch (f3) {
                case 0: rdv = a + b; break;
                case 1: rdv = a << sh; break;
                case 2: rdv = (int32_t)a < (int32_t)b; break;
                case 3: rdv = a < b; break;
                case 4: rdv = a ^ b; break;
                case 5: rdv = a >> sh; break;
                case 6: rdv = a | b; break;
                case 7: rdv = a & b; break;
                }
            } else if (f7 == 0x01) {                                    /* M extension */
                int32_t sa = (int32_t)a, sb = (int32_t)b;
                int overflow = a == 0x80000000u && b == 0xffffffffu;   /* -2^31 / -1 */
                switch (f3) {
                case 0: rdv = a * b; break;                                                     /* MUL    */
                case 1: rdv = (uint32_t)((uint64_t)((int64_t)sa * (int64_t)sb) >> 32); break;   /* MULH   */
                case 2: rdv = (uint32_t)((uint64_t)((int64_t)sa * (int64_t)(uint64_t)b) >> 32); break; /* MULHSU */
                case 3: rdv = (uint32_t)(((uint64_t)a * (uint64_t)b) >> 32); break;             /* MULHU  */
                case 4: rdv = b == 0 ? 0xffffffffu : overflow ? a : (uint32_t)(sa / sb); break; /* DIV    */
                case 5: rdv = b == 0 ? 0xffffffffu : a / b; break;                              /* DIVU   */
                case 6: rdv = b == 0 ? a : overflow ? 0 : (uint32_t)(sa % sb); break;           /* REM    */
                case 7: rdv = b == 0 ? a : a % b; break;                                        /* REMU   */
                }
            } else if (f7 == 0x20 && f3 == 0) {
                rdv = a - b;
            } else if (f7 == 0x20 && f3 == 5) {
                rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
            } else {
                ILLEGAL();
            }
            wr_rd = 1;
            break;
        }
        case 0x2f: {                                                    /* AMO: LR, SC, AMO*.W */
            uint32_t f5 = insn >> 27, addr = a, old = 0, v;
            int is_lr = f5 == 0x02, is_sc = f5 == 0x03;
            /* aq and rl (insn[26:25]) are ordering hints: ignored. */
            if (f3 != 2) { ILLEGAL(); break; }
            if (is_lr ? rs2 != 0 : !(is_sc || f5 == 0x01 || (f5 & 3) == 0)) { ILLEGAL(); break; }
            /* The address must be aligned; that is checked before anything else. */
            if (addr & 3) { TRAP(is_lr ? CAUSE_LOAD_MISALIGNED : CAUSE_STORE_MISALIGNED, addr); break; }
            if (is_lr) {
                if (!can_access(addr, PMP_R)) { TRAP(CAUSE_LOAD_ACCESS, addr); break; }
                for (int i = 0; i < 4; i++) old |= read_byte(addr + i) << (8 * i);
                resv_valid = 1; resv_addr = addr;
                maddr = addr; rmask = 0xf; mrdata = old;
                rdv = old; wr_rd = 1;
                break;
            }
            if (is_sc) {
                /* Without a reservation for this word SC does nothing but
                 * write 1 to rd; it does not even fault. */
                int ok = resv_valid && resv_addr == addr;
                if (ok && !can_access(addr, PMP_W)) { TRAP(CAUSE_STORE_ACCESS, addr); break; }
                resv_valid = 0;
                if (ok) {
                    for (int i = 0; i < 4; i++) write_byte(addr + i, b >> (8 * i));
                    maddr = addr; wmask = 0xf; mwdata = b;
                }
                rdv = !ok; wr_rd = 1;
                break;
            }
            /* AMO: both halves need the word to be writable (PMP never
             * grants W without R), and a failure is a store fault. */
            if (!can_access(addr, PMP_W)) { TRAP(CAUSE_STORE_ACCESS, addr); break; }
            for (int i = 0; i < 4; i++) old |= read_byte(addr + i) << (8 * i);
            switch (f5) {
            case 0x01: v = b; break;                                    /* AMOSWAP */
            case 0x00: v = old + b; break;                              /* AMOADD  */
            case 0x04: v = old ^ b; break;                              /* AMOXOR  */
            case 0x0c: v = old & b; break;                              /* AMOAND  */
            case 0x08: v = old | b; break;                              /* AMOOR   */
            case 0x10: v = (int32_t)old < (int32_t)b ? old : b; break;  /* AMOMIN  */
            case 0x14: v = (int32_t)old > (int32_t)b ? old : b; break;  /* AMOMAX  */
            case 0x18: v = old < b ? old : b; break;                    /* AMOMINU */
            default:   v = old > b ? old : b; break;                    /* AMOMAXU */
            }
            for (int i = 0; i < 4; i++) write_byte(addr + i, v >> (8 * i));
            maddr = addr; rmask = 0xf; wmask = 0xf; mrdata = old; mwdata = v;
            rdv = old; wr_rd = 1;
            break;
        }
        case 0x0f:                                                      /* MISC-MEM */
            /* FENCE (f3=0) and FENCE.I (f3=1) are no-ops in this model; all
             * other fields are reserved and must be ignored. */
            if (f3 > 1) ILLEGAL();
            break;
        case 0x73:                                                      /* SYSTEM */
            if (f3 == 0) {
                if      (insn == 0x00000073) TRAP(CAUSE_ECALL_M, 0);    /* ECALL  */
                else if (insn == 0x00100073) TRAP(CAUSE_BREAKPOINT, 0); /* EBREAK */
                else if (insn == 0x30200073) {                          /* MRET   */
                    npc = mepc;
                    mstatus_mie = mstatus_mpie;
                    mstatus_mpie = 1;
                }
                else if (insn == 0x10500073) { /* WFI: a no-op */ }
                else ILLEGAL();
            } else if (f3 == 4) {
                ILLEGAL();
            } else {                                                    /* CSRRW/S/C[I] */
                uint32_t addr = insn >> 20, old = 0;
                uint32_t src = (f3 & 4) ? rs1 : a;                      /* zimm or register */
                /* CSRRW always writes; CSRRS/C write unless rs1 is x0 (zimm is 0). */
                int writes = ((f3 & 3) == 1) || rs1 != 0;
                if (!csr_read(addr, &old) || (writes && (addr >> 10) == 3)) { ILLEGAL(); break; }
                rdv = old; wr_rd = 1;
                if (writes) {
                    csr_wdata = ((f3 & 3) == 1) ? src : ((f3 & 3) == 2) ? (old | src) : (old & ~src);
                    csr_wen = 1; csr_addr = addr;
                    csr_write(addr, csr_wdata);
                }
            }
            break;
        default:
            ILLEGAL();
        }

        /* Without the C extension a jump to an address that is not a multiple
         * of four is an instruction-address-misaligned exception, raised on
         * the jump itself. (MRET cannot do this: mepc[1:0] is always zero.) */
        if (!rvc && trap < 0 && (npc & 3)) TRAP(CAUSE_FETCH_MISALIGNED, npc);

    done:
        if (trap >= 0) {
            /* Take the exception: nothing the instruction did is kept. */
            mepc = pc; mcause = (uint32_t)trap; mtval = tval;
            mstatus_mpie = mstatus_mie; mstatus_mie = 0;
            npc = mtvec & ~3u;          /* exceptions always go to BASE */
            if (tr)
                fprintf(tr, "%08x %08x 00 00000000 00000000 0 0 00000000 00000000 %08x 1 %08x %08x 0 000 00000000\n",
                        pc, raw, npc, (uint32_t)trap, tval);
            if (n >= max_insns) { printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n); break; }
            pc = npc;
            continue;
        }
        if (!minstret_written) minstret++;

        if (wr_rd && rd != 0) x[rd] = rdv; else { rd = 0; rdv = 0; }
        if (tr)
            fprintf(tr, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x 0 00000000 00000000 %x %03x %08x\n",
                    pc, raw, rd, rdv, maddr, rmask, wmask, mrdata, mwdata, npc,
                    csr_wen, csr_addr, csr_wdata);

        if (wmask && maddr == tohost && mwdata != 0) {
            if (mwdata == 1) printf("RESULT PASS cycles=%llu\n", (unsigned long long)n);
            else printf("RESULT FAIL testnum=%u cycles=%llu\n", mwdata >> 1, (unsigned long long)n);
            break;
        }
        if (n >= max_insns) {
            printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n);
            break;
        }
        pc = npc;
    }
    if (tr) fclose(tr);
    free(ev);
    return 0;
}
