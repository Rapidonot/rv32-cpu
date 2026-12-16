/* as - an assembler and linker for what rcc writes (ROADMAP W3, part 2).
 *
 *   as [-l lib.elf lib.sym] [-u] [-o out] file.s
 *
 * rcc (cc/) writes RV32IM assembly for the GNU assembler; inside this
 * system there is no GNU assembler, so this program takes its place for
 * rcc's output and for nothing else: the instructions and pseudo-
 * instructions rcc emits, the directives .text .section .bss .globl
 * .balign .byte .word .zero (and .type .size .option, which say nothing
 * it needs), labels, the numeric labels 1: with 1f and 1b, and operands
 * that are a number, a symbol or a symbol plus or minus a number. No
 * compressed instructions, no relocation operators, one input file.
 *
 * It writes a program the kernel can run (os/kernel/exec.c: an ELF file,
 * each segment on pages of its own): the code at BASE, the constants on
 * the next page, the data and the zeroed data on the page after that.
 * With -l the program is linked with the C library as one file made
 * beforehand: lib.elf's segments are copied in front of the program's,
 * the entry point is lib.elf's (its crt0, which calls main at BASE: the
 * first thing in the code here is a jump to the program's main), and the
 * names the program does not define are looked up in lib.sym, lines of
 * "address name". -u gives the names found nowhere the address 0 instead
 * of an error (for comparing the bytes with the GNU assembler's).
 *
 * Two passes over the lines. The first gives every label its place; a
 * branch to a label more than 4 KiB away takes two instructions (the
 * opposite branch over a jump, as the GNU assembler does it), which
 * moves what follows, so the first pass is repeated until no branch
 * changes. The second pass writes the bytes.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define BASE 0x00400000u
#define PAGE 4096u
enum { TEXT, RODATA, DATA, BSS, NSEC };

static const char *file = "?";
static int lineno, lineskip;         /* lineskip: lines put in front of the file's own */

static void die(const char *msg, const char *what) {
    fprintf(stderr, "as: %s:%d: %s%s%s\n", file, lineno, msg, what ? " " : "", what ? what : "");
    exit(1);
}

static void *must(void *p) {
    if (!p) { fprintf(stderr, "as: out of memory\n"); exit(1); }
    return p;
}

/* ---- symbols ---- */
struct sym { char *name; int sec; uint32_t value; int defined; struct sym *next; };
#define NHASH 1024
static struct sym *hash[NHASH];

static struct sym *lookup(const char *name, int create) {
    unsigned h = 0;
    for (const char *s = name; *s; s++) h = h * 31 + (unsigned char)*s;
    struct sym *y;
    for (y = hash[h % NHASH]; y; y = y->next)
        if (strcmp(y->name, name) == 0) return y;
    if (!create) return 0;
    y = must(calloc(1, sizeof *y));
    y->name = must(malloc(strlen(name) + 1));
    strcpy(y->name, name);
    y->sec = -1;
    y->next = hash[h % NHASH];
    hash[h % NHASH] = y;
    return y;
}

/* Numeric labels, in the order they come: number, section, offset. */
struct num { int n, sec; uint32_t off; };
static struct num *nums;
static int nnums, capnums, numi;     /* numi: how many the pass has gone by */

/* ---- sections ---- */
static uint32_t size[NSEC], base[NSEC], align[NSEC];
static uint8_t *bytes[NSEC];
static int sec, pass;                /* pass 0 places the labels, pass 1 writes */
static uint8_t *longbr;              /* per branch, in order: does it need two instructions? */
static int nbr, capbr, bri, grew;

static uint32_t here(void) { return base[sec] + size[sec]; }

static void put8(uint32_t v) {
    if (pass && sec != BSS) bytes[sec][size[sec]] = (uint8_t)v;
    else if (pass && v) die("a value in .bss", 0);
    size[sec]++;
}
static void put32(uint32_t v) { put8(v); put8(v >> 8); put8(v >> 16); put8(v >> 24); }

static void balign(uint32_t n) {
    if (n == 0 || (n & (n - 1))) die("bad alignment", 0);
    if (n > align[sec]) align[sec] = n;
    while (size[sec] % n) {
        if (sec == TEXT && n >= 4 && size[sec] % 4 == 0) put32(0x00000013);      /* nop */
        else put8(0);
    }
}

/* ---- operands ---- */
static const char *const regs[32] = { "zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1",
    "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11", "t3", "t4",
    "t5", "t6" };

static int reg(const char *s) {
    if (strcmp(s, "fp") == 0) return 8;
    for (int i = 0; i < 32; i++)
        if (strcmp(s, regs[i]) == 0) return i;
    if (s[0] == 'x' && s[1] >= '0' && s[1] <= '9') {
        char *end;
        long n = strtol(s + 1, &end, 10);
        if (!*end && n < 32) return (int)n;
    }
    die("not a register:", s);
    return 0;
}

static int is_number(const char *s) {
    return (*s >= '0' && *s <= '9') || ((*s == '-' || *s == '+') && s[1] >= '0' && s[1] <= '9');
}

static uint32_t number(const char *s, char **end) {
    int neg = 0;
    if (*s == '-' || *s == '+') neg = *s++ == '-';
    uint32_t v = 0;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        for (s += 2;; s++) {
            int d = *s >= '0' && *s <= '9' ? *s - '0' : *s >= 'a' && *s <= 'f' ? *s - 'a' + 10
                  : *s >= 'A' && *s <= 'F' ? *s - 'A' + 10 : -1;
            if (d < 0) break;
            v = v * 16 + (uint32_t)d;
        }
    } else {
        while (*s >= '0' && *s <= '9') v = v * 10 + (uint32_t)(*s++ - '0');
    }
    *end = (char *)s;
    return neg ? 0u - v : v;
}

static int allow_undefined;

/* The value of "number", "symbol", "symbol+number", "symbol-number", "1f"
 * or "1b". In the first pass a name not seen yet is 0. */
static uint32_t value(const char *s) {
    char *end;
    if (is_number(s)) {
        uint32_t v = number(s, &end);
        if ((*end == 'f' || *end == 'b') && !end[1]) {
            if (*end == 'f') {
                for (int i = numi; i < nnums; i++)
                    if (nums[i].n == (int)v) return base[nums[i].sec] + nums[i].off;
                if (pass) die("no such label ahead:", s);
                return here();
            }
            for (int i = numi - 1; i >= 0; i--)
                if (nums[i].n == (int)v) return base[nums[i].sec] + nums[i].off;
            die("no such label behind:", s);
        }
        if (*end) die("bad number:", s);
        return v;
    }
    char name[128];
    size_t n = 0;
    while (s[n] && s[n] != '+' && s[n] != '-') n++;
    if (n == 0 || n >= sizeof name) die("bad operand:", s);
    memcpy(name, s, n);
    name[n] = 0;
    uint32_t add = 0;
    if (s[n]) {
        add = number(s + n, &end);
        if (*end) die("bad operand:", s);
    }
    struct sym *y = lookup(name, 0);
    if (!y || !y->defined) {
        if (pass && !allow_undefined) die("undefined:", name);
        return pass ? add : here();
    }
    return (y->sec < 0 ? 0 : base[y->sec]) + y->value + add;
}

/* ---- instructions ---- */
static uint32_t rtype(uint32_t f7, int rs2, int rs1, uint32_t f3, int rd, uint32_t op) {
    return f7 << 25 | (uint32_t)rs2 << 20 | (uint32_t)rs1 << 15 | f3 << 12 | (uint32_t)rd << 7 | op;
}
static uint32_t itype(uint32_t imm, int rs1, uint32_t f3, int rd, uint32_t op) {
    return (imm & 0xfff) << 20 | (uint32_t)rs1 << 15 | f3 << 12 | (uint32_t)rd << 7 | op;
}
static uint32_t stype(uint32_t imm, int rs2, int rs1, uint32_t f3) {
    return (imm >> 5 & 0x7f) << 25 | (uint32_t)rs2 << 20 | (uint32_t)rs1 << 15 | f3 << 12 | (imm & 0x1f) << 7 | 0x23;
}
static uint32_t btype(uint32_t off, int rs2, int rs1, uint32_t f3) {
    return (off >> 12 & 1) << 31 | (off >> 5 & 0x3f) << 25 | (uint32_t)rs2 << 20 | (uint32_t)rs1 << 15 | f3 << 12 |
           (off >> 1 & 0xf) << 8 | (off >> 11 & 1) << 7 | 0x63;
}
static uint32_t jtype(uint32_t off, int rd) {
    return (off >> 20 & 1) << 31 | (off >> 1 & 0x3ff) << 21 | (off >> 11 & 1) << 20 | (off >> 12 & 0xff) << 12 |
           (uint32_t)rd << 7 | 0x6f;
}

static int fits12(uint32_t v) { return (int32_t)v >= -2048 && (int32_t)v <= 2047; }

static uint32_t imm12(const char *s) {
    uint32_t v = value(s);
    if (!fits12(v)) die("does not fit twelve bits:", s);
    return v;
}

/* "imm(reg)": the register, and the offset through *imm. */
static int memop(char *s, uint32_t *imm) {
    char *open = strchr(s, '('), *close = strchr(s, ')');
    if (!open || !close || close < open || close[1]) die("expected offset(register):", s);
    *open = 0;
    *close = 0;
    *imm = open == s ? 0 : imm12(s);
    return reg(open + 1);
}

/* A pair of instructions that reaches any address from here: the upper
 * twenty bits relative to this place, then op with the lower twelve. */
static void far(uint32_t target, int rd, uint32_t second) {
    uint32_t off = target - here();
    put32((off + 0x800) >> 12 << 12 | (uint32_t)rd << 7 | 0x17);                 /* auipc */
    put32(second | (off & 0xfff) << 20);
}

static void branch(uint32_t f3, int rs1, int rs2, const char *label) {
    if (bri == nbr) {
        if (nbr == capbr) longbr = must(realloc(longbr, (size_t)(capbr = capbr ? capbr * 2 : 256)));
        longbr[nbr++] = 0;
    }
    uint32_t off = value(label) - here();
    if (!longbr[bri] && !((int32_t)off >= -4096 && (int32_t)off <= 4094)) {
        if (pass) die("branch out of reach:", label);
        longbr[bri] = 1;
        grew = 1;
    }
    if (longbr[bri]) {                              /* the opposite branch over a jump */
        put32(btype(8, rs2, rs1, f3 ^ 1));
        put32(jtype(value(label) - here(), 0));
    } else {
        put32(btype(off, rs2, rs1, f3));
    }
    bri++;
}

struct op { const char *name; int kind; uint32_t a, b; };
enum { R, I, SH, LD, ST, BR, BRZ, BRS, MISC };
static const struct op ops[] = {
    { "add", R, 0, 0 }, { "sub", R, 0, 0x20 }, { "sll", R, 1, 0 }, { "slt", R, 2, 0 }, { "sltu", R, 3, 0 },
    { "xor", R, 4, 0 }, { "srl", R, 5, 0 }, { "sra", R, 5, 0x20 }, { "or", R, 6, 0 }, { "and", R, 7, 0 },
    { "mul", R, 0, 1 }, { "mulh", R, 1, 1 }, { "mulhsu", R, 2, 1 }, { "mulhu", R, 3, 1 }, { "div", R, 4, 1 },
    { "divu", R, 5, 1 }, { "rem", R, 6, 1 }, { "remu", R, 7, 1 },
    { "addi", I, 0, 0 }, { "slti", I, 2, 0 }, { "sltiu", I, 3, 0 }, { "xori", I, 4, 0 }, { "ori", I, 6, 0 },
    { "andi", I, 7, 0 },
    { "slli", SH, 1, 0 }, { "srli", SH, 5, 0 }, { "srai", SH, 5, 0x20 },
    { "lb", LD, 0, 0 }, { "lh", LD, 1, 0 }, { "lw", LD, 2, 0 }, { "lbu", LD, 4, 0 }, { "lhu", LD, 5, 0 },
    { "sb", ST, 0, 0 }, { "sh", ST, 1, 0 }, { "sw", ST, 2, 0 },
    { "beq", BR, 0, 0 }, { "bne", BR, 1, 0 }, { "blt", BR, 4, 0 }, { "bge", BR, 5, 0 }, { "bltu", BR, 6, 0 },
    { "bgeu", BR, 7, 0 },
    { "bgt", BRS, 4, 0 }, { "ble", BRS, 5, 0 }, { "bgtu", BRS, 6, 0 }, { "bleu", BRS, 7, 0 },   /* operands swapped */
    { "beqz", BRZ, 0, 0 }, { "bnez", BRZ, 1, 0 }, { "bltz", BRZ, 4, 0 }, { "bgez", BRZ, 5, 0 },
    { "blez", BRZ, 5, 1 }, { "bgtz", BRZ, 4, 1 },                                               /* b: zero first */
};

static void need(int have, int want, const char *name) {
    if (have != want) die("wrong number of operands for", name);
}

static void instruction(const char *name, char **a, int n) {
    if (sec != TEXT) die("an instruction outside .text:", name);
    for (size_t i = 0; i < sizeof ops / sizeof ops[0]; i++) {
        const struct op *o = &ops[i];
        if (strcmp(o->name, name)) continue;
        uint32_t imm;
        int r;
        switch (o->kind) {
        case R:   need(n, 3, name); put32(rtype(o->b, reg(a[2]), reg(a[1]), o->a, reg(a[0]), 0x33)); return;
        case I:   need(n, 3, name); put32(itype(imm12(a[2]), reg(a[1]), o->a, reg(a[0]), 0x13)); return;
        case SH:
            need(n, 3, name);
            imm = value(a[2]);
            if (imm > 31) die("bad shift:", a[2]);
            put32(itype(o->b << 5 | imm, reg(a[1]), o->a, reg(a[0]), 0x13));
            return;
        case LD:  need(n, 2, name); r = memop(a[1], &imm); put32(itype(imm, r, o->a, reg(a[0]), 0x03)); return;
        case ST:  need(n, 2, name); r = memop(a[1], &imm); put32(stype(imm, reg(a[0]), r, o->a)); return;
        case BR:  need(n, 3, name); branch(o->a, reg(a[0]), reg(a[1]), a[2]); return;
        case BRS: need(n, 3, name); branch(o->a, reg(a[1]), reg(a[0]), a[2]); return;
        case BRZ:
            need(n, 2, name);
            if (o->b) branch(o->a, 0, reg(a[0]), a[1]);
            else branch(o->a, reg(a[0]), 0, a[1]);
            return;
        }
    }
    if (!strcmp(name, "li")) {
        need(n, 2, name);
        uint32_t v = value(a[1]);
        int rd = reg(a[0]);
        if (fits12(v)) { put32(itype(v, 0, 0, rd, 0x13)); return; }
        put32((v + 0x800) >> 12 << 12 | (uint32_t)rd << 7 | 0x37);                 /* lui */
        if (v & 0xfff) put32(itype(v, rd, 0, rd, 0x13));
    } else if (!strcmp(name, "la")) {
        need(n, 2, name);
        int rd = reg(a[0]);
        far(value(a[1]), rd, itype(0, rd, 0, rd, 0x13));
    } else if (!strcmp(name, "call")) {
        need(n, 1, name);
        far(value(a[0]), 1, itype(0, 1, 0, 1, 0x67));
    } else if (!strcmp(name, "j")) {
        need(n, 1, name);
        put32(jtype(value(a[0]) - here(), 0));
    } else if (!strcmp(name, "jal")) {
        need(n, 1, name);
        put32(jtype(value(a[0]) - here(), 1));
    } else if (!strcmp(name, "jalr")) {
        need(n, 1, name);
        put32(itype(0, reg(a[0]), 0, 1, 0x67));
    } else if (!strcmp(name, "jr")) {
        need(n, 1, name);
        put32(itype(0, reg(a[0]), 0, 0, 0x67));
    } else if (!strcmp(name, "ret")) {
        need(n, 0, name);
        put32(itype(0, 1, 0, 0, 0x67));
    } else if (!strcmp(name, "nop")) {
        need(n, 0, name);
        put32(0x13);
    } else if (!strcmp(name, "mv")) {
        need(n, 2, name);
        put32(itype(0, reg(a[1]), 0, reg(a[0]), 0x13));
    } else if (!strcmp(name, "not")) {
        need(n, 2, name);
        put32(itype(0xfff, reg(a[1]), 4, reg(a[0]), 0x13));
    } else if (!strcmp(name, "neg")) {
        need(n, 2, name);
        put32(rtype(0x20, reg(a[1]), 0, 0, reg(a[0]), 0x33));
    } else if (!strcmp(name, "seqz")) {
        need(n, 2, name);
        put32(itype(1, reg(a[1]), 3, reg(a[0]), 0x13));
    } else if (!strcmp(name, "snez")) {
        need(n, 2, name);
        put32(rtype(0, reg(a[1]), 0, 3, reg(a[0]), 0x33));
    } else if (!strcmp(name, "sltz")) {
        need(n, 2, name);
        put32(rtype(0, 0, reg(a[1]), 2, reg(a[0]), 0x33));
    } else if (!strcmp(name, "sgtz")) {
        need(n, 2, name);
        put32(rtype(0, reg(a[1]), 0, 2, reg(a[0]), 0x33));
    } else {
        die("unknown instruction:", name);
    }
}

static void directive(const char *name, char **a, int n) {
    if (!strcmp(name, ".text")) sec = TEXT;
    else if (!strcmp(name, ".bss")) sec = BSS;
    else if (!strcmp(name, ".section")) {
        need(n, 1, name);
        if (!strcmp(a[0], ".rodata")) sec = RODATA;
        else if (!strcmp(a[0], ".data")) sec = DATA;
        else if (!strcmp(a[0], ".text")) sec = TEXT;
        else if (!strcmp(a[0], ".bss")) sec = BSS;
        else die("unknown section:", a[0]);
    } else if (!strcmp(name, ".balign")) {
        need(n, 1, name);
        balign(value(a[0]));
    } else if (!strcmp(name, ".byte")) {
        for (int i = 0; i < n; i++) put8(value(a[i]));
    } else if (!strcmp(name, ".word")) {
        for (int i = 0; i < n; i++) put32(value(a[i]));
    } else if (!strcmp(name, ".zero")) {
        need(n, 1, name);
        for (uint32_t k = value(a[0]); k; k--) put8(0);
    } else if (strcmp(name, ".globl") && strcmp(name, ".type") && strcmp(name, ".size") &&
               strcmp(name, ".option")) {
        die("unknown directive:", name);
    }
}

static void label(const char *name) {
    if (*name >= '0' && *name <= '9') {
        if (numi == nnums) {
            if (nnums == capnums) nums = must(realloc(nums, sizeof *nums * (size_t)(capnums = capnums ? capnums * 2 : 256)));
            nnums++;
        }
        nums[numi].n = atoi(name);
        nums[numi].sec = sec;
        nums[numi].off = size[sec];
        numi++;
        return;
    }
    struct sym *y = lookup(name, 1);
    if (y->defined == 2) die("defined twice:", name);
    y->defined = 1;
    y->sec = sec;
    y->value = size[sec];
}

/* One pass over the text (which is not changed: each line is copied). */
static void run(const char *text) {
    char line[512];
    sec = TEXT;
    lineno = -lineskip;
    bri = numi = 0;
    for (int i = 0; i < NSEC; i++) size[i] = 0;
    while (*text) {
        size_t n = 0;
        while (text[n] && text[n] != '\n') n++;
        if (n >= sizeof line) die("line too long", 0);
        memcpy(line, text, n);
        line[n] = 0;
        text += n + (text[n] == '\n');
        lineno++;
        char *s = line;
        while (*s == ' ' || *s == '\t') s++;
        char *hash_ = strchr(s, '#');
        if (hash_) *hash_ = 0;
        char *colon = strchr(s, ':');
        if (colon && !colon[1] && !strchr(s, ' ') && !strchr(s, '\t')) {          /* a label alone on its line, as rcc writes them */
            *colon = 0;
            label(s);
            continue;
        }
        if (!*s) continue;
        char *name = s;
        while (*s && *s != ' ' && *s != '\t') s++;
        if (*s) *s++ = 0;
        char *args[8];
        int nargs = 0;
        for (;;) {
            while (*s == ' ' || *s == '\t') s++;
            if (!*s) break;
            if (nargs == 8) die("too many operands", 0);
            args[nargs++] = s;
            while (*s && *s != ',') s++;
            char *end = s;
            if (*s) s++;
            while (end > args[nargs - 1] && (end[-1] == ' ' || end[-1] == '\t' || end[-1] == '\r')) end--;
            *end = 0;
        }
        if (*name == '.') directive(name, args, nargs);
        else instruction(name, args, nargs);
    }
}

static char *slurp(const char *path, long *len) {
    FILE *f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "as: cannot open %s\n", path); exit(1); }
    long cap = 1 << 16, n = 0;
    char *buf = must(malloc((size_t)cap + 1));
    for (;;) {
        size_t got = fread(buf + n, 1, (size_t)(cap - n), f);
        n += (long)got;
        if (n < cap) break;
        buf = must(realloc(buf, (size_t)(cap *= 2) + 1));
    }
    fclose(f);
    buf[n] = 0;
    if (len) *len = n;
    return buf;
}

/* ---- the ELF file ---- */
struct ehdr {
    uint8_t  ident[16];
    uint16_t type, machine;
    uint32_t version, entry, phoff, shoff, flags;
    uint16_t ehsize, phentsize, phnum, shentsize, shnum, shstrndx;
};
struct phdr { uint32_t type, offset, vaddr, paddr, filesz, memsz, flags, align; };

static uint32_t up(uint32_t v, uint32_t a) { return (v + a - 1) / a * a; }

int main(int argc, char **argv) {
    const char *out = "a.out", *lib = 0, *libsym = 0, *in = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
        else if (!strcmp(argv[i], "-l") && i + 2 < argc) { lib = argv[++i]; libsym = argv[++i]; }
        else if (!strcmp(argv[i], "-u")) allow_undefined = 1;
        else if (argv[i][0] != '-' && !in) in = argv[i];
        else { fprintf(stderr, "usage: as [-l lib.elf lib.sym] [-u] [-o out] file.s\n"); return 1; }
    }
    if (!in) { fprintf(stderr, "usage: as [-l lib.elf lib.sym] [-u] [-o out] file.s\n"); return 1; }

    /* The library's names: absolute addresses. */
    if (libsym) {
        char *t = slurp(libsym, 0), *end;
        file = libsym;
        for (char *s = t; *s;) {
            uint32_t addr = 0;
            for (end = s; *end && *end != ' ' && *end != '\n'; end++)
                addr = addr * 16 + (uint32_t)(*end <= '9' ? *end - '0' : (*end | 32) - 'a' + 10);
            while (*end == ' ') end++;
            char *nl = strchr(end, '\n');
            if (nl) *nl = 0;
            if (*end) {
                struct sym *y = lookup(end, 1);
                y->defined = 2;
                y->value = addr;
            }
            if (!nl) break;
            s = nl + 1;
        }
    }

    file = in;
    char *text = slurp(in, 0);
    /* The program's first instruction is a jump to main: that is where
     * the library's crt0 calls. */
    char *whole = must(malloc(strlen(text) + 64));
    strcpy(whole, lib ? "\t.text\n\tj main\n" : "");
    strcat(whole, text);
    lineskip = lib ? 2 : 0;

    for (int i = 0; i < NSEC; i++) align[i] = 1;
    /* Until a pass moves nothing. The first knows no label ahead of its
     * use, so there are two at least. Sizes do not depend on the bases. */
    for (int round = 0;; round++) {
        grew = 0;
        run(whole);
        if (round && !grew) break;
        if (round > 100) die("the branches do not settle", 0);
    }
    base[TEXT] = BASE;
    base[RODATA] = up(base[TEXT] + size[TEXT], PAGE);
    base[DATA] = up(base[RODATA] + size[RODATA], PAGE);
    base[BSS] = up(base[DATA] + size[DATA], align[BSS]);
    for (int i = 0; i < BSS; i++) bytes[i] = must(calloc(1, size[i] + 1));
    uint32_t want[NSEC];
    memcpy(want, size, sizeof want);
    pass = 1;
    run(whole);
    for (int i = 0; i < NSEC; i++)
        if (size[i] != want[i]) die("the two passes disagree", 0);

    /* The file: the header, the program headers, the library's segments
     * as they are in its file, then the program's three. */
    struct ehdr eh;
    struct phdr ph[16];
    int nph = 0;
    uint8_t *libbytes = 0;
    long liblen = 0;
    memset(&eh, 0, sizeof eh);
    memcpy(eh.ident, "\x7f" "ELF\1\1\1", 7);
    eh.type = 2;
    eh.machine = 243;
    eh.version = 1;
    eh.entry = BASE;
    eh.phoff = sizeof eh;
    eh.ehsize = sizeof eh;
    eh.phentsize = sizeof ph[0];
    uint32_t off = PAGE;                  /* the first segment's place in the file */
    if (lib) {
        libbytes = (uint8_t *)slurp(lib, &liblen);
        struct ehdr *le = (struct ehdr *)(void *)libbytes;
        if (liblen < (long)sizeof *le || memcmp(le->ident, "\x7f" "ELF", 4) || le->phnum > 8) die("not a library:", lib);
        eh.entry = le->entry;
        for (int i = 0; i < le->phnum; i++) {
            struct phdr *p = (struct phdr *)(void *)(libbytes + le->phoff + (uint32_t)i * sizeof *p);
            if (p->type != 1 || p->memsz == 0) continue;
            if (p->vaddr + p->memsz > BASE) die("the library reaches into the program's place", 0);
            ph[nph] = *p;
            ph[nph].offset = off;
            ph[nph].paddr = p->offset;     /* where to copy from; put right below */
            off = up(off + p->filesz, PAGE);
            nph++;
        }
    }
    int first = nph;
    static const uint32_t flags[3] = { 5, 4, 6 };
    for (int i = 0; i < 3; i++) {
        uint32_t mem = size[i] + (i == DATA ? base[BSS] - (base[DATA] + size[DATA]) + size[BSS] : 0);
        if (!mem) continue;
        memset(&ph[nph], 0, sizeof ph[0]);
        ph[nph].type = 1;
        ph[nph].offset = off;
        ph[nph].vaddr = base[i];
        ph[nph].filesz = size[i];
        ph[nph].memsz = mem;
        ph[nph].flags = flags[i];
        ph[nph].align = PAGE;
        ph[nph].paddr = (uint32_t)i;       /* which section; put right below */
        off = up(off + size[i], PAGE);
        nph++;
    }
    eh.phnum = (uint16_t)nph;

    FILE *f = fopen(out, "wb");
    if (!f) { fprintf(stderr, "as: cannot write %s\n", out); return 1; }
    static uint8_t zero[PAGE];
    uint32_t at = 0;
    struct phdr outph[16];
    memcpy(outph, ph, sizeof ph);
    for (int i = 0; i < nph; i++) outph[i].paddr = outph[i].vaddr;
    at += (uint32_t)fwrite(&eh, 1, sizeof eh, f);
    at += (uint32_t)fwrite(outph, 1, sizeof ph[0] * (size_t)nph, f);
    for (int i = 0; i < nph; i++) {
        at += (uint32_t)fwrite(zero, 1, ph[i].offset - at, f);
        const uint8_t *from = i < first ? libbytes + ph[i].paddr : bytes[ph[i].paddr];
        at += (uint32_t)fwrite(from, 1, ph[i].filesz, f);
    }
    if (fclose(f) != 0 || at != ph[nph - 1].offset + ph[nph - 1].filesz) {
        fprintf(stderr, "as: cannot write %s\n", out);
        return 1;
    }
    return 0;
}
