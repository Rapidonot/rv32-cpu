/* opt.c - rcc's optimiser: a peephole pass over each function's assembly
 * (roadmap X2b, docs/CC.md "Optimisation").
 *
 * gen.c writes a stack machine's code, in which every operand goes through
 * memory below sp and every local is loaded and stored at each use. This
 * pass takes the lines of one function, works out which registers are live
 * after each instruction (a backward data-flow over the function's jumps
 * and branches), and rewrites the code with a few rules, each of which
 * keeps what the function does as long as the liveness is right:
 *
 *   pushpop   a push of a0 and its pop with only straight-line code between
 *             that does not touch sp becomes a register move
 *   copy      after "mv R, X" later reads of R read X while neither changes
 *   coalesce  "op X, ...; mv R, X" with X dead after it becomes "op R, ..."
 *   dead      an instruction (not a load, store or jump) whose result is
 *             not live is deleted
 *   addr      "addi X, B, K" then a load or store at 0(X): at K(B)
 *   imm       "li X, K" then an operation reading X: its immediate form
 *   forward   a load from K(fp) after a store or load of the same word at
 *             K(fp), with no store or call between: a move
 *   branch    "slt a0, X, Y; bnez a0, L" and the like: "blt X, Y, L"
 *   far       "bCC X, Y, 1f; j L; 1:" becomes "b!CC X, Y, L" when in reach
 *   canon     "add X, Y, zero" and the like become "mv X, Y"
 *   jump      a jump to the next label, and code no jump reaches, deleted
 *
 * Then the scalar locals whose address is not taken are given callee-saved
 * registers (promote, below), and the rules run again.
 *
 * Every rule works inside a straight run of instructions (no label, jump
 * or call in it). Anything the pass does not recognise is taken to read
 * and write every register. Loads are never deleted (one may read a
 * device). `rcc -O0` leaves the code as gen.c wrote it.
 */
#include "rcc.h"

int opt_level = 1;


enum { K_INSN, K_LABEL, K_OTHER, K_DEAD };

/* classes of instruction */
enum { C_R3, C_I2, C_U1, C_M2, C_LD, C_ST, C_BR2, C_BR1, C_J, C_CALL, C_JALR, C_RET, C_UNKNOWN };

typedef struct {
    char *text;          /* the line as written (labels, directives) */
    int kind;
    int cls;
    char op[8];
    char a[3][48];       /* operands as written; a memory operand "K(B)" is split: a[1] K, a[2] B */
    int na;
    unsigned use, def;
    unsigned live;       /* live after this instruction */
} Ins;

static Ins *ins;
static int nins, cap;

static char *regnames[32] = {"zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "fp", "s1", "a0", "a1", "a2",
                             "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9",
                             "s10", "s11", "t3", "t4", "t5", "t6"};
#define R_ZERO 0
#define R_RA 1
#define R_SP 2
#define R_FP 8
#define R_A0 10
#define R_A1 11
#define ALL 0xffffffffu
#define ARGS 0x3fc00u                     /* a0..a7 */
#define CALLER 0xf003fce2u                /* ra, t0..t6, a0..a7 */
#define AT_RET 0x0ffc0e1eu                /* ra, sp, gp, tp, fp, s1..s11, a0, a1 */

static unsigned ret_regs = AT_RET;        /* read by ret: a1 only for an 8-byte result */

/* a register's number from its ABI name, or -1 (called for every operand:
 * read the name instead of comparing it with all 32) */
static int reg(char *s) {
    int c = s[0], d = s[1];
    if (!c || !d) return -1;
    if (d >= '0' && d <= '9') {
        int n = d - '0';
        if (s[2]) {
            if (c != 's' || d != '1' || s[2] < '0' || s[2] > '1' || s[3]) return -1;
            return 26 + (s[2] - '0');                 /* s10, s11 */
        }
        if (c == 'a') return n <= 7 ? 10 + n : -1;
        if (c == 't') return n <= 2 ? 5 + n : n <= 6 ? 25 + n : -1;
        if (c == 's') return n == 0 ? R_FP : n == 1 ? 9 : 16 + n;
        return -1;
    }
    if (s[2]) return strcmp(s, "zero") ? -1 : 0;
    if (c == 'r' && d == 'a') return 1;
    if (c == 's' && d == 'p') return 2;
    if (c == 'g' && d == 'p') return 3;
    if (c == 't' && d == 'p') return 4;
    if (c == 'f' && d == 'p') return R_FP;
    return -1;
}

static unsigned bit(char *s) {
    int r = reg(s);
    return r > 0 ? 1u << r : 0;
}

static int in(char *op, char *list) {
    /* is op one of the space-separated words of list */
    int n = strlen(op);
    for (char *p = list; *p;) {
        char *e = strchr(p, ' ');
        int len = e ? e - p : (int)strlen(p);
        if (len == n && !strncmp(p, op, n)) return 1;
        if (!e) break;
        p = e + 1;
    }
    return 0;
}

static void classify(Ins *x) {
    char *o = x->op;
    if (in(o, "add sub mul mulh mulhu mulhsu div divu rem remu and or xor sll srl sra slt sltu") && x->na == 3) x->cls = C_R3;
    else if (in(o, "addi andi ori xori slli srli srai slti sltiu") && x->na == 3) x->cls = C_I2;
    else if (in(o, "li la lui") && x->na == 2) x->cls = C_U1;
    else if (in(o, "mv neg not seqz snez sltz sgtz") && x->na == 2) x->cls = C_M2;
    else if (in(o, "lw lh lhu lb lbu") && x->na == 3) x->cls = C_LD;
    else if (in(o, "sw sh sb") && x->na == 3) x->cls = C_ST;
    else if (in(o, "beq bne blt bge bltu bgeu") && x->na == 3) x->cls = C_BR2;
    else if (in(o, "beqz bnez") && x->na == 2) x->cls = C_BR1;
    else if (!strcmp(o, "j") && x->na == 1) x->cls = C_J;
    else if (!strcmp(o, "call") && x->na == 1) x->cls = C_CALL;
    else if (!strcmp(o, "jalr") && x->na == 1) x->cls = C_JALR;
    else if (!strcmp(o, "ret") && x->na == 0) x->cls = C_RET;
    else x->cls = C_UNKNOWN;
    unsigned u = 0, d = 0;
    switch (x->cls) {
    case C_R3: d = bit(x->a[0]); u = bit(x->a[1]) | bit(x->a[2]); break;
    case C_I2: d = bit(x->a[0]); u = bit(x->a[1]); break;
    case C_U1: d = bit(x->a[0]); break;
    case C_M2: d = bit(x->a[0]); u = bit(x->a[1]); break;
    case C_LD: d = bit(x->a[0]); u = bit(x->a[2]); break;
    case C_ST: u = bit(x->a[0]) | bit(x->a[2]); break;
    case C_BR2: u = bit(x->a[0]) | bit(x->a[1]); break;
    case C_BR1: u = bit(x->a[0]); break;
    case C_J: break;
    case C_CALL: u = ARGS | (1u << R_SP); d = CALLER; break;
    case C_JALR: u = ARGS | (1u << R_SP) | bit(x->a[0]); d = CALLER; break;
    case C_RET: u = ret_regs; break;
    default: u = ALL; d = ALL; break;
    }
    /* a register named but not known (or x0) reads and writes nothing */
    x->use = u & ~1u;
    x->def = d & ~1u;
}

static void parse_insn(Ins *x, char *line) {
    char *p = line + 1;                     /* after the tab */
    int n = 0;
    while (*p && *p != ' ' && n < 7) x->op[n++] = *p++;
    x->op[n] = 0;
    x->na = 0;
    while (*p == ' ') p++;
    while (*p && x->na < 3) {
        char *e = strstr(p, ", ");
        int len = e ? e - p : (int)strlen(p);
        if (len >= 47) { x->na = 9; break; }
        memcpy(x->a[x->na], p, len);
        x->a[x->na][len] = 0;
        x->na++;
        if (!e) { p += len; break; }
        p = e + 2;
    }
    if (*p) x->na = 9;                      /* more than three operands: unknown */
    /* a memory operand K(B) as the second of two: split into a[1], a[2] */
    if (x->na == 2 && in(x->op, "lw lh lhu lb lbu sw sh sb")) {
        char *lp = strchr(x->a[1], '(');
        int len = strlen(x->a[1]);
        if (lp && x->a[1][len - 1] == ')' && len < 47) {
            x->a[1][len - 1] = 0;
            strcpy(x->a[2], lp + 1);
            *lp = 0;
            if (!x->a[1][0]) strcpy(x->a[1], "0");
            x->na = 3;
        }
    }
    classify(x);
}

void opt_line(char *line) {
    if (nins == cap) {
        cap = cap ? cap * 2 : 256;
        ins = xrealloc(ins, sizeof(Ins) * cap);
    }
    Ins *x = &ins[nins++];
    memset(x, 0, sizeof(Ins));
    x->text = line;
    int len = strlen(line);
    if (line[0] == '\t' && line[1] != '.' && line[1]) {
        x->kind = K_INSN;
        parse_insn(x, line);
    } else if (len && line[len - 1] == ':' && line[0] != '\t') {
        x->kind = K_LABEL;
    } else {
        x->kind = K_OTHER;
    }
}

/* ---- the function's control flow ---- */

static int is_control(Ins *x) {
    return x->kind == K_INSN && (x->cls == C_BR2 || x->cls == C_BR1 || x->cls == C_J || x->cls == C_CALL ||
                                 x->cls == C_JALR || x->cls == C_RET || x->cls == C_UNKNOWN);
}

static char *target(Ins *x) {
    if (x->cls == C_J) return x->a[0];
    if (x->cls == C_BR1) return x->a[1];
    if (x->cls == C_BR2) return x->a[2];
    return 0;
}

static int *labels, nlabels, caplab;   /* indices of the label lines */

/* the index of the label a jump at i goes to, or -1 when not in this function */
static int find_label(int i, char *t) {
    int n = strlen(t);
    if (n >= 2 && (t[n - 1] == 'f' || t[n - 1] == 'b') && t[0] >= '0' && t[0] <= '9') {
        /* a numeric local label: the next (f) or previous (b) definition */
        char name[48];
        memcpy(name, t, n - 1);
        name[n - 1] = ':';
        name[n] = 0;
        if (t[n - 1] == 'f') {
            for (int k = 0; k < nlabels; k++)
                if (labels[k] > i && !strcmp(ins[labels[k]].text, name)) return labels[k];
        } else {
            for (int k = nlabels - 1; k >= 0; k--)
                if (labels[k] <= i && !strcmp(ins[labels[k]].text, name)) return labels[k];
        }
        return -1;
    }
    for (int k = 0; k < nlabels; k++) {
        char *x = ins[labels[k]].text;
        if (!strncmp(x, t, n) && x[n] == ':' && !x[n + 1]) return labels[k];
    }
    return -1;
}

static int *tgt;                /* tgt[i]: the label instruction i may jump to; -1 none; -2 unknown */
static int captgt;

static void find_targets(void) {
    if (captgt < nins + 1) {
        captgt = nins + 1;
        tgt = xrealloc(tgt, sizeof(int) * captgt);
    }
    nlabels = 0;
    for (int i = 0; i < nins; i++) {
        if (ins[i].kind != K_LABEL) continue;
        if (nlabels == caplab) {
            caplab = caplab ? caplab * 2 : 64;
            labels = xrealloc(labels, sizeof(int) * caplab);
        }
        labels[nlabels++] = i;
    }
    for (int i = 0; i < nins; i++) {
        tgt[i] = -1;
        if (ins[i].kind != K_INSN) continue;
        char *t = target(&ins[i]);
        if (t) {
            tgt[i] = find_label(i, t);
            if (tgt[i] < 0) tgt[i] = -2;
        }
    }
}

static unsigned live_in(int i) {
    if (i >= nins) return ALL;
    Ins *x = &ins[i];
    if (x->kind != K_INSN) return x->live;           /* labels, directives, deleted: pass through */
    return x->use | (x->live & ~x->def);
}

/* what is live after instruction i, from its successors */
static unsigned live_out(int i) {
    Ins *x = &ins[i];
    if (x->kind != K_INSN) return live_in(i + 1);
    unsigned l = 0;
    if (x->cls == C_RET) return 0;
    if (x->cls == C_UNKNOWN) return ALL;
    if (x->cls != C_J) l |= live_in(i + 1);
    if (tgt[i] == -2) l |= ALL;
    else if (tgt[i] >= 0) l |= live_in(tgt[i]);
    return l;
}

static void liveness(void) {
    for (int i = 0; i < nins; i++) ins[i].live = 0;
    for (int changed = 1; changed;) {
        changed = 0;
        for (int i = nins - 1; i >= 0; i--) {
            unsigned l = live_out(i);
            if (l != ins[i].live) {
                ins[i].live = l;
                changed = 1;
            }
        }
    }
}

/* After a rewrite inside the straight run containing i: recompute that
 * run's liveness from what is live at its end (which a rewrite keeps). */
static void relive(int i) {
    int s = i, e = i;
    while (s > 0 && ins[s - 1].kind != K_LABEL && !is_control(&ins[s - 1])) s--;
    while (e < nins - 1 && !is_control(&ins[e]) && ins[e + 1].kind != K_LABEL) e++;
    for (int k = e; k >= s; k--) ins[k].live = live_out(k);
}

/* ---- rewriting ---- */

static void set_text(Ins *x) {
    /* rebuild the line from op and operands, and the uses and defs */
    char buf[200];
    classify(x);
    if (x->cls == C_LD || x->cls == C_ST) snprintf(buf, sizeof buf, "\t%s %s, %s(%s)", x->op, x->a[0], x->a[1], x->a[2]);
    else if (x->na == 3) snprintf(buf, sizeof buf, "\t%s %s, %s, %s", x->op, x->a[0], x->a[1], x->a[2]);
    else if (x->na == 2) snprintf(buf, sizeof buf, "\t%s %s, %s", x->op, x->a[0], x->a[1]);
    else if (x->na == 1) snprintf(buf, sizeof buf, "\t%s %s", x->op, x->a[0]);
    else snprintf(buf, sizeof buf, "\t%s", x->op);
    x->text = strndup_(buf, strlen(buf));
}

static void kill(int i) {
    ins[i].kind = K_DEAD;
    ins[i].use = ins[i].def = 0;
}

static void make(int i, char *op, char *a0, char *a1, char *a2) {
    Ins *x = &ins[i];
    x->kind = K_INSN;
    strcpy(x->op, op);
    x->na = 0;
    if (a0) { strcpy(x->a[0], a0); x->na = 1; }
    if (a1) { strcpy(x->a[1], a1); x->na = 2; }
    if (a2) { strcpy(x->a[2], a2); x->na = 3; }
    set_text(x);
}

/* the next instruction after i in the same straight run, or -1 */
static int next_in_run(int i) {
    if (is_control(&ins[i])) return -1;
    for (int k = i + 1; k < nins; k++) {
        if (ins[k].kind == K_DEAD || ins[k].kind == K_OTHER) continue;
        if (ins[k].kind == K_LABEL) return -1;
        return k;
    }
    return -1;
}

static int prev_in_run(int i) {
    for (int k = i - 1; k >= 0; k--) {
        if (ins[k].kind == K_DEAD || ins[k].kind == K_OTHER) continue;
        if (ins[k].kind == K_LABEL || is_control(&ins[k])) return -1;
        return k;
    }
    return -1;
}

static int is_op(Ins *x, char *op, char *a0, char *a1, char *a2) {
    if (x->kind != K_INSN || strcmp(x->op, op)) return 0;
    if (a0 && (x->na < 1 || strcmp(x->a[0], a0))) return 0;
    if (a1 && (x->na < 2 || strcmp(x->a[1], a1))) return 0;
    if (a2 && (x->na < 3 || strcmp(x->a[2], a2))) return 0;
    return 1;
}

/* Rewrite the register operands of x that x reads and that are named r to
 * name s. Returns 1 if any was. */
static int replace_uses(Ins *x, char *r, char *s) {
    int first, last, any = 0;
    switch (x->cls) {
    case C_R3: case C_I2: case C_M2: first = 1; last = x->cls == C_R3 ? 2 : 1; break;
    case C_LD: first = 2; last = 2; break;
    case C_ST: first = 0; last = 2; break;
    case C_BR2: first = 0; last = 1; break;
    case C_BR1: first = 0; last = 0; break;
    default: return 0;
    }
    for (int k = first; k <= last; k++) {
        if (x->cls == C_ST && k == 1) continue;    /* the offset */
        if (!strcmp(x->a[k], r)) {
            strcpy(x->a[k], s);
            any = 1;
        }
    }
    if (any) set_text(x);
    return any;
}

static int parse_imm(char *s, long long *v) {
    char *end;
    if (!*s) return 0;
    long long x = strtol(s, &end, 0);
    if (*end) return 0;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) x = (int)strtoul(s, &end, 16);   /* 0x80000000 is negative */
    *v = x;
    return 1;
}

static int fits12(long long v) { return v >= -2048 && v <= 2047; }

/* -- pushpop -- */
static char *temps[] = {"t0", "t1", "t2", "t3", "t4", "t5", "t6", "a1", "a2", "a3", "a4", "a5", "a6", "a7", 0};

static int rule_pushpop(int i) {
    /* push: addi sp, sp, -4N; sw src_k, 4k(sp) for k < N (N = 1 or 2) */
    if (!is_op(&ins[i], "addi", "sp", "sp", 0)) return 0;
    int words;
    if (!strcmp(ins[i].a[2], "-4")) words = 1;
    else if (!strcmp(ins[i].a[2], "-8")) words = 2;
    else return 0;
    int ps[2], src[2];
    int k = i;
    for (int w = 0; w < words; w++) {
        k = next_in_run(k);
        if (k < 0 || ins[k].cls != C_ST || strcmp(ins[k].op, "sw") || strcmp(ins[k].a[2], "sp") ||
            atoi(ins[k].a[1]) != 4 * w || reg(ins[k].a[0]) <= 0)
            return 0;
        ps[w] = k;
        src[w] = reg(ins[k].a[0]);
    }
    /* the code between, up to the pop */
    unsigned refs = 0;
    int j = next_in_run(k);
    while (j >= 0) {
        Ins *x = &ins[j];
        if (x->cls == C_LD && !strcmp(x->a[2], "sp") && !strcmp(x->op, "lw") && !strcmp(x->a[1], "0")) break;
        if (is_control(x) || ((x->use | x->def) & (1u << R_SP))) return 0;
        refs |= x->use | x->def;
        j = next_in_run(j);
    }
    if (j < 0) return 0;
    int pl[2], dst[2];
    k = j;
    for (int w = 0; w < words; w++) {
        if (w) k = next_in_run(k);
        if (k < 0 || !is_op(&ins[k], "lw", 0, 0, "sp") || atoi(ins[k].a[1]) != 4 * w || reg(ins[k].a[0]) <= 0)
            return 0;
        pl[w] = k;
        dst[w] = reg(ins[k].a[0]);
    }
    int pa = next_in_run(k);
    if (pa < 0 || !is_op(&ins[pa], "addi", "sp", "sp", words == 1 ? "4" : "8")) return 0;
    if (words == 2 && (dst[0] == dst[1] || dst[0] == R_SP || dst[1] == R_SP)) return 0;
    /* a register to carry each word across: the destination itself if the
     * code between does not touch it, else one it does not touch and that
     * is dead after the pop */
    int t[2];
    unsigned taken = 0;
    for (int w = 0; w < words; w++) {
        t[w] = -1;
        if (!(refs & (1u << dst[w])) && !(words == 2 && w == 0 && dst[0] == src[1])) t[w] = dst[w];
    }
    for (int w = 0; w < words; w++) taken |= 1u << dst[w];
    for (int w = 0; w < words; w++) {
        if (t[w] >= 0) continue;
        for (int c = 0; temps[c]; c++) {
            int r = reg(temps[c]);
            unsigned b = 1u << r;
            if ((refs & b) || (taken & b) || (ins[pa].live & b)) continue;
            if (words == 2 && r == src[1 - w]) continue;
            t[w] = r;
            taken |= b;
            break;
        }
        if (t[w] < 0) return 0;
    }
    /* the push: copy into the carriers; the pop: copy out */
    kill(i);
    for (int w = 0; w < words; w++) {
        if (t[w] == src[w]) kill(ps[w]);
        else make(ps[w], "mv", regnames[t[w]], regnames[src[w]], 0);
    }
    if (words == 2 && t[0] == src[1]) return 0;      /* not reached: excluded above */
    for (int w = 0; w < words; w++) {
        if (t[w] == dst[w]) kill(pl[w]);
        else make(pl[w], "mv", regnames[dst[w]], regnames[t[w]], 0);
    }
    kill(pa);
    relive(pa);
    return 1;
}

/* -- copy -- */
static int rule_copy(int i) {
    Ins *m = &ins[i];
    if (m->kind != K_INSN || strcmp(m->op, "mv") || m->cls != C_M2) return 0;
    int r = reg(m->a[0]), x = reg(m->a[1]);
    if (r <= 0 || x < 0 || r == x || r == R_SP || r == R_FP || r == R_RA) return 0;
    char rs[8], xs[8];
    strcpy(rs, m->a[0]);
    strcpy(xs, m->a[1]);
    int any = 0;
    for (int j = next_in_run(i); j >= 0; j = next_in_run(j)) {
        Ins *y = &ins[j];
        any |= replace_uses(y, rs, xs);
        if (y->def & ((1u << r) | (x ? 1u << x : 0))) break;
        if (y->cls == C_UNKNOWN) break;
    }
    if (any) relive(i);
    return any;
}

/* -- coalesce -- */
static int rule_coalesce(int i) {
    Ins *m = &ins[i];
    if (m->kind != K_INSN || strcmp(m->op, "mv") || m->cls != C_M2) return 0;
    int r = reg(m->a[0]), x = reg(m->a[1]);
    if (r <= 0 || x <= 0 || r == x || r == R_SP || r == R_FP || r == R_RA || x == R_SP || x == R_FP) return 0;
    if (m->live & (1u << x)) return 0;
    int p = prev_in_run(i);
    if (p < 0) return 0;
    Ins *d = &ins[p];
    if (!(d->cls == C_R3 || d->cls == C_I2 || d->cls == C_U1 || d->cls == C_M2 || d->cls == C_LD)) return 0;
    if (reg(d->a[0]) != x) return 0;
    strcpy(d->a[0], regnames[r]);
    set_text(d);
    kill(i);
    relive(p);
    return 1;
}

/* -- dead -- */
static int rule_dead(int i) {
    Ins *x = &ins[i];
    if (x->kind != K_INSN) return 0;
    if (!(x->cls == C_R3 || x->cls == C_I2 || x->cls == C_U1 || x->cls == C_M2)) return 0;
    int d = reg(x->a[0]);
    if (d < 0 || d == R_SP || d == R_FP || d == R_RA) return 0;
    if (d > 0 && (x->live & (1u << d)) && !(x->cls == C_M2 && !strcmp(x->op, "mv") && !strcmp(x->a[0], x->a[1])))
        return 0;
    kill(i);
    relive(i);
    return 1;
}

/* -- addr -- */
static int rule_addr(int i) {
    Ins *a = &ins[i];
    if (!is_op(a, "addi", 0, 0, 0) || a->cls != C_I2) return 0;
    int x = reg(a->a[0]), b = reg(a->a[1]);
    long long k;
    if (x <= 0 || b < 0 || x == b || x == R_SP || x == R_FP || !parse_imm(a->a[2], &k)) return 0;
    int any = 0;
    for (int j = next_in_run(i); j >= 0; j = next_in_run(j)) {
        Ins *y = &ins[j];
        long long o;
        if ((y->cls == C_LD || y->cls == C_ST) && reg(y->a[2]) == x && parse_imm(y->a[1], &o) && fits12(k + o)) {
            snprintf(y->a[1], 48, "%d", (int)(k + o));
            strcpy(y->a[2], a->a[1]);
            set_text(y);
            any = 1;
        }
        if (y->def & ((1u << x) | (b ? 1u << b : 0))) break;
        if (y->cls == C_UNKNOWN) break;
    }
    if (any) relive(i);
    return any;
}

/* -- imm -- */

/* *r = k op c for an operation with an immediate, as the machine does it */
static int fold(char *op, long long k, long long c, long long *r) {
    int a = (int)k;
    unsigned u = (unsigned)a;
    int ci = (int)c;
    if (!strcmp(op, "addi")) *r = (int)(u + (unsigned)ci);
    else if (!strcmp(op, "andi")) *r = a & ci;
    else if (!strcmp(op, "ori")) *r = a | ci;
    else if (!strcmp(op, "xori")) *r = a ^ ci;
    else if (!strcmp(op, "slli")) *r = (int)(u << (ci & 31));
    else if (!strcmp(op, "srli")) *r = (int)(u >> (ci & 31));
    else if (!strcmp(op, "srai")) *r = a < 0 ? (int)~(~u >> (ci & 31)) : (int)(u >> (ci & 31));
    else if (!strcmp(op, "slti")) *r = a < ci;
    else if (!strcmp(op, "sltiu")) *r = u < (unsigned)ci;
    else return 0;
    return 1;
}
static int rule_imm(int i) {
    Ins *l = &ins[i];
    if (!is_op(l, "li", 0, 0, 0) || l->cls != C_U1) return 0;
    int x = reg(l->a[0]);
    long long k;
    if (x <= 0 || !parse_imm(l->a[1], &k)) return 0;
    char xs[8];
    strcpy(xs, l->a[0]);
    int any = 0;
    for (int j = next_in_run(i); j >= 0; j = next_in_run(j)) {
        Ins *y = &ins[j];
        long long c;
        if (y->cls == C_I2 && reg(y->a[1]) == x && parse_imm(y->a[2], &c) && fold(y->op, k, c, &c)) {
            /* both operands known: the result is a constant */
            char num[24], d[48];
            snprintf(num, sizeof num, "%d", (int)c);
            strcpy(d, y->a[0]);
            make(j, "li", d, num, 0);
            any = 1;
        } else if (y->cls == C_M2 && reg(y->a[1]) == x && in(y->op, "not neg seqz snez")) {
            int a = (int)k;
            c = !strcmp(y->op, "not") ? ~a : !strcmp(y->op, "neg") ? (int)(0u - (unsigned)a) :
                !strcmp(y->op, "seqz") ? a == 0 : a != 0;
            char num[24], d[48];
            snprintf(num, sizeof num, "%d", (int)c);
            strcpy(d, y->a[0]);
            make(j, "li", d, num, 0);
            any = 1;
        } else if (k == 0) {
            any |= replace_uses(y, xs, "zero");
        } else if (y->cls == C_R3) {
            int r1 = reg(y->a[1]) == x, r2 = reg(y->a[2]) == x;
            char *other = r2 ? y->a[1] : y->a[2];
            char *iop = 0;
            long long imm = k;
            if (r1 && r2) {
                /* both operands the constant: leave it */
            } else if (r2 || (r1 && in(y->op, "add and or xor mul"))) {
                if (!strcmp(y->op, "add") || !strcmp(y->op, "and") || !strcmp(y->op, "or") ||
                    !strcmp(y->op, "xor") || !strcmp(y->op, "slt") || !strcmp(y->op, "sltu")) {
                    if (fits12(k) && (r2 || in(y->op, "add and or xor"))) {
                        iop = !strcmp(y->op, "add") ? "addi" : !strcmp(y->op, "and") ? "andi" :
                              !strcmp(y->op, "or") ? "ori" : !strcmp(y->op, "xor") ? "xori" :
                              !strcmp(y->op, "slt") ? "slti" : "sltiu";
                    }
                } else if (!strcmp(y->op, "sub") && r2 && fits12(-k)) {
                    iop = "addi";
                    imm = -k;
                } else if (r2 && in(y->op, "sll srl sra")) {
                    iop = !strcmp(y->op, "sll") ? "slli" : !strcmp(y->op, "srl") ? "srli" : "srai";
                    imm = k & 31;
                } else if (r2 && !strcmp(y->op, "remu") && k > 0 && !(k & (k - 1)) && fits12(k - 1)) {
                    iop = "andi";                   /* unsigned x % 2^n */
                    imm = k - 1;
                } else if (r2 && !strcmp(y->op, "divu") && k > 0 && !(k & (k - 1))) {
                    iop = "srli";                   /* unsigned x / 2^n */
                    imm = 0;
                    while ((1LL << imm) != k) imm++;
                } else if (!strcmp(y->op, "mul") && k > 0 && !(k & (k - 1)) && k < 0x40000000) {
                    iop = "slli";
                    imm = 0;
                    while ((1LL << imm) != k) imm++;
                }
            }
            if (iop) {
                char num[24], src[48];
                snprintf(num, sizeof num, "%d", (int)imm);
                strcpy(src, other);
                make(j, iop, y->a[0], src, num);
                any = 1;
            }
        }
        if (y->def & (1u << x)) break;
        if (y->cls == C_UNKNOWN) break;
    }
    if (any) relive(i);
    return any;
}

/* -- forward -- */
static int rule_forward(int i) {
    Ins *s = &ins[i];
    if (s->kind != K_INSN || (s->cls != C_ST && s->cls != C_LD) || strcmp(s->a[2], "fp")) return 0;
    if (strcmp(s->op, "sw") && strcmp(s->op, "lw")) return 0;
    int x = reg(s->a[0]);
    if (x < 0 || x == R_FP) return 0;
    int any = 0;
    for (int j = next_in_run(i); j >= 0; j = next_in_run(j)) {
        Ins *y = &ins[j];
        if (y->cls == C_ST || y->cls == C_UNKNOWN) break;
        if (is_op(y, "lw", 0, s->a[1], "fp")) {
            char d[48];
            strcpy(d, y->a[0]);
            make(j, "mv", d, s->a[0], 0);
            any = 1;
        }
        if (y->def & ((x ? 1u << x : 0) | (1u << R_FP))) break;
    }
    if (any) relive(i);
    return any;
}

/* -- branch -- */
static int rule_branch(int i) {
    Ins *b = &ins[i];
    if (b->kind != K_INSN || b->cls != C_BR1) return 0;
    int r = reg(b->a[0]);
    if (r <= 0 || (b->live & (1u << r))) return 0;
    /* r must also be dead where the branch goes (b->live covers both ways) */
    int p = prev_in_run(i);
    if (p < 0) return 0;
    Ins *d = &ins[p];
    if (d->cls != C_R3 && d->cls != C_M2 && d->cls != C_I2) return 0;
    if (reg(d->a[0]) != r) return 0;
    int nz = !strcmp(b->op, "bnez");
    char lab[48], x[48], y[48];
    strcpy(lab, b->a[1]);
    strcpy(x, d->a[1]);
    if (d->na == 3) strcpy(y, d->a[2]);
    if (!strcmp(d->op, "slt") || !strcmp(d->op, "sltu")) {
        int u = !strcmp(d->op, "sltu");
        make(i, nz ? (u ? "bltu" : "blt") : (u ? "bgeu" : "bge"), x, y, lab);
    } else if (!strcmp(d->op, "sub")) {
        make(i, nz ? "bne" : "beq", x, y, lab);
    } else if (!strcmp(d->op, "xor")) {
        make(i, nz ? "bne" : "beq", x, y, lab);
    } else if (!strcmp(d->op, "seqz")) {
        make(i, nz ? "beqz" : "bnez", x, lab, 0);
    } else if (!strcmp(d->op, "snez") || !strcmp(d->op, "mv")) {
        make(i, nz ? "bnez" : "beqz", x, lab, 0);
    } else if (!strcmp(d->op, "xori") && !strcmp(d->a[2], "1")) {
        /* a <= b is (b < a) ^ 1: only when what is flipped is a comparison */
        int q = prev_in_run(p);
        if (q < 0 || (strcmp(ins[q].op, "slt") && strcmp(ins[q].op, "sltu")) || reg(ins[q].a[0]) != reg(x))
            return 0;
        make(i, nz ? "beqz" : "bnez", x, lab, 0);
    } else {
        return 0;
    }
    kill(p);
    relive(i);
    return 1;
}

/* -- canon: an operation that only copies becomes mv -- */
static int rule_canon(int i) {
    Ins *x = &ins[i];
    char d[48], src[48];
    if (x->cls == C_R3 && in(x->op, "add or xor sub sll srl sra") && !strcmp(x->a[2], "zero")) strcpy(src, x->a[1]);
    else if (x->cls == C_R3 && in(x->op, "add or xor") && !strcmp(x->a[1], "zero")) strcpy(src, x->a[2]);
    else if (x->cls == C_I2 && in(x->op, "addi ori xori slli srli srai") && !strcmp(x->a[2], "0")) strcpy(src, x->a[1]);
    else if (x->cls == C_I2 && !strcmp(x->a[1], "zero")) {
        long long c, r;
        if (!parse_imm(x->a[2], &c) || !fold(x->op, 0, c, &r)) return 0;
        char num[24];
        snprintf(num, sizeof num, "%d", (int)r);
        strcpy(d, x->a[0]);
        make(i, "li", d, num, 0);
        relive(i);
        return 1;
    }
    else return 0;
    strcpy(d, x->a[0]);
    make(i, "mv", d, src, 0);
    relive(i);
    return 1;
}

/* -- far: "bCC X, Y, 1f; j L; 1:" becomes "b!CC X, Y, L" when L is surely
 * within a branch's reach (4 KiB: counted as 8 bytes a line, for the
 * pseudo-instructions that take two) -- */
static char *negate(char *op) {
    if (!strcmp(op, "beq")) return "bne";
    if (!strcmp(op, "bne")) return "beq";
    if (!strcmp(op, "blt")) return "bge";
    if (!strcmp(op, "bge")) return "blt";
    if (!strcmp(op, "bltu")) return "bgeu";
    if (!strcmp(op, "bgeu")) return "bltu";
    if (!strcmp(op, "beqz")) return "bnez";
    if (!strcmp(op, "bnez")) return "beqz";
    return 0;
}

static int rule_far(int i) {
    Ins *b = &ins[i];
    if (b->cls != C_BR1 && b->cls != C_BR2) return 0;
    int j = i + 1;
    while (j < nins && (ins[j].kind == K_DEAD || ins[j].kind == K_OTHER)) j++;
    if (j >= nins || ins[j].kind != K_INSN || ins[j].cls != C_J || tgt[j] < 0) return 0;
    int l = j + 1;
    while (l < nins && (ins[l].kind == K_DEAD || ins[l].kind == K_OTHER)) l++;
    if (l >= nins || tgt[i] != l) return 0;
    int lo = i < tgt[j] ? i : tgt[j], hi = i < tgt[j] ? tgt[j] : i, lines = 0;
    for (int k = lo; k <= hi; k++)
        if (ins[k].kind == K_INSN) lines++;
    if (lines * 8 > 4000) return 0;
    char lab[48], a0[48], a1[48];
    strcpy(lab, ins[j].a[0]);
    strcpy(a0, b->a[0]);
    if (b->cls == C_BR2) {
        strcpy(a1, b->a[1]);
        make(i, negate(b->op), a0, a1, lab);
    } else {
        make(i, negate(b->op), a0, lab, 0);
    }
    tgt[i] = tgt[j];
    kill(j);
    return 1;
}

/* -- thread: a branch to a branch on the same register and the same
 * condition goes straight to that one's target (the && and || of gen.c
 * branch to a label where their value is tested again) -- */
static int rule_thread(int i) {
    Ins *b = &ins[i];
    if (b->cls != C_BR1 || tgt[i] < 0) return 0;
    int k = tgt[i];
    while (k < nins && ins[k].kind != K_INSN) k++;
    if (k >= nins || ins[k].cls != C_BR1 || strcmp(ins[k].a[0], b->a[0]) || tgt[k] < 0) return 0;
    int nt;
    if (!strcmp(ins[k].op, b->op)) {
        nt = tgt[k];                         /* taken there too */
    } else {
        /* not taken there: go on after it, to a label that follows it */
        nt = k + 1;
        while (nt < nins && ins[nt].kind == K_DEAD) nt++;
        if (nt >= nins || ins[nt].kind != K_LABEL) return 0;
    }
    if (nt == tgt[i]) return 0;
    int lo = i < nt ? i : nt, hi = i < nt ? nt : i, lines = 0;
    for (int q = lo; q <= hi; q++)
        if (ins[q].kind == K_INSN) lines++;
    if (lines * 8 > 4000) return 0;
    /* the label's name, as a jump names it */
    char lab[48];
    int n = strlen(ins[nt].text) - 1;
    if (n >= 47) return 0;
    memcpy(lab, ins[nt].text, n);
    lab[n] = 0;
    if (lab[0] >= '0' && lab[0] <= '9') {
        /* a numeric label: only if it is the next of its name after i */
        if (nt < i) return 0;
        for (int q = i + 1; q < nt; q++)
            if (ins[q].kind == K_LABEL && !strcmp(ins[q].text, ins[nt].text)) return 0;
        lab[n] = 'f';
        lab[n + 1] = 0;
    }
    strcpy(b->a[1], lab);
    set_text(b);
    tgt[i] = nt;
    return 1;
}

/* -- bool: snez or seqz of a value that is already 0 or 1 -- */
static int rule_bool(int i) {
    Ins *x = &ins[i];
    if (x->cls != C_M2 || strcmp(x->op, "snez")) return 0;
    int p = prev_in_run(i);
    if (p < 0) return 0;
    Ins *d = &ins[p];
    if (reg(d->a[0]) != reg(x->a[1]) || reg(d->a[0]) <= 0) return 0;
    if (!in(d->op, "snez seqz slt sltu slti sltiu")) return 0;
    if (d->cls != C_M2 && d->cls != C_R3 && d->cls != C_I2) return 0;
    char a[48], b[48];
    strcpy(a, x->a[0]);
    strcpy(b, x->a[1]);
    make(i, "mv", a, b, 0);
    relive(i);
    return 1;
}

/* -- offset: "addi X, X, K" then a load or store at 0(X), X not read after
 * (or the load replaces it): the offset takes K -- */
static int rule_offset(int i) {
    Ins *a = &ins[i];
    if (a->cls != C_I2 || strcmp(a->op, "addi") || strcmp(a->a[0], a->a[1])) return 0;
    int x = reg(a->a[0]);
    long long k, o;
    if (x <= 0 || x == R_SP || x == R_FP || !parse_imm(a->a[2], &k)) return 0;
    int j = next_in_run(i);
    if (j < 0) return 0;
    Ins *y = &ins[j];
    if ((y->cls != C_LD && y->cls != C_ST) || reg(y->a[2]) != x || !parse_imm(y->a[1], &o) || !fits12(k + o)) return 0;
    if (y->cls == C_ST && reg(y->a[0]) == x) return 0;          /* stores X itself */
    if (!(y->cls == C_LD && reg(y->a[0]) == x) && (y->live & (1u << x))) return 0;
    snprintf(y->a[1], 48, "%d", (int)(k + o));
    set_text(y);
    kill(i);
    relive(j);
    return 1;
}

/* -- jump -- */
static int rule_jump(int i) {
    Ins *j = &ins[i];
    if (j->kind != K_INSN) return 0;
    if (j->cls == C_J) {
        for (int k = i + 1; k < nins; k++) {
            if (ins[k].kind == K_DEAD || ins[k].kind == K_OTHER) continue;
            if (ins[k].kind != K_LABEL) break;
            if (k == tgt[i]) {
                kill(i);
                return 1;
            }
        }
    }
    if (j->cls == C_J || j->cls == C_RET) {
        /* nothing reaches what follows until the next label */
        int any = 0;
        for (int k = i + 1; k < nins && ins[k].kind != K_LABEL; k++) {
            if (ins[k].kind == K_INSN) {
                kill(k);
                any = 1;
            }
        }
        return any;
    }
    return 0;
}

static int sweep(int (*rule)(int)) {
    int any = 0;
    for (int i = 0; i < nins; i++)
        if (ins[i].kind == K_INSN && rule(i)) any = 1;
    return any;
}

/* ---- promote: scalar locals into s1..s11 ----
 *
 * gen.c names the locals that may live in a register (opt_local: 4 bytes,
 * not an aggregate, not on the caller's stack) and a save area for the
 * registers (opt_begin). After the peephole rules, a local qualifies if
 * every access to its four bytes is a whole-word "lw/sw X, K(fp)" and no
 * "addi R, fp, ..." computes an address inside it (its address is not
 * taken). The most used get a callee-saved register each; the accesses
 * become moves, the rules run again, and the registers used are saved and
 * restored where gen.c left the markers #rcc-save and #rcc-restore. */
static int save_base;          /* fp offset of the save area; 0: do not promote */
static int *cands, *csize, *cuns, ncands, capc;
static unsigned promoted;      /* s registers given out */
static int sreg[11] = {9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27};
/* temporaries a function that calls nothing may keep locals in (not t0 and
 * t5, which the epilogue and large frames use, nor a0 and a1, the result) */
static char *leaf_regs[] = {"t3", "t4", "t6", "a7", "a6", "a5", "a4", "a3", "a2", "t2", "t1", 0};

/* A function that calls nothing and, once its locals are in temporaries,
 * touches neither sp nor fp needs no frame: its prologue (before the
 * #rcc-save marker) and epilogue (after #rcc-restore, but the ret) go. */
static void frameless(void) {
    for (int n = 0; n < 11; n++)
        if (promoted & (1u << sreg[n])) return;
    int ms = -1, mr = -1;
    for (int i = 0; i < nins; i++) {
        if (ins[i].kind == K_OTHER && !strcmp(ins[i].text, "#rcc-save")) ms = i;
        if (ins[i].kind == K_OTHER && !strcmp(ins[i].text, "#rcc-restore")) mr = i;
    }
    if (ms < 0 || mr < ms) return;
    for (int i = ms + 1; i < mr; i++) {
        Ins *x = &ins[i];
        if (x->kind != K_INSN) continue;
        if (x->cls == C_CALL || x->cls == C_JALR || x->cls == C_UNKNOWN) return;
        if ((x->use | x->def) & ((1u << R_SP) | (1u << R_FP))) return;
    }
    int ret = -1;
    for (int i = mr + 1; i < nins; i++)
        if (ins[i].kind == K_INSN && ins[i].cls == C_RET) { ret = i; break; }
    if (ret < 0) return;
    for (int i = 0; i < ms; i++)
        if (ins[i].kind == K_INSN) kill(i);
    for (int i = mr + 1; i < ret; i++)
        if (ins[i].kind == K_INSN) kill(i);
}

void opt_begin(int base, int result_words) {
    save_base = base;
    ret_regs = AT_RET;
    if (result_words < 2) ret_regs &= ~(1u << R_A1);
    if (result_words < 1) ret_regs &= ~(1u << R_A0);
    ncands = 0;
    promoted = 0;
}

void opt_local(int offset, int size, int is_unsigned) {
    if (ncands == capc) {
        capc = capc ? capc * 2 : 32;
        cands = xrealloc(cands, sizeof(int) * capc);
        csize = xrealloc(csize, sizeof(int) * capc);
        cuns = xrealloc(cuns, sizeof(int) * capc);
    }
    cands[ncands] = offset;
    csize[ncands] = size;
    cuns[ncands++] = is_unsigned;
}

/* room for one more line after i (the jump targets are found again after) */
static void insert_after(int i) {
    if (nins == cap) {
        cap = cap * 2;
        ins = xrealloc(ins, sizeof(Ins) * cap);
    }
    memmove(&ins[i + 2], &ins[i + 1], sizeof(Ins) * (nins - i - 1));
    nins++;
    memset(&ins[i + 1], 0, sizeof(Ins));
    ins[i + 1].kind = K_DEAD;
    ins[i + 1].text = "";
}

static int promote(void) {
    /* fp may be read only as a base, by addi (checked per local below), or
     * by the epilogue's mv */
    for (int i = 0; i < nins; i++) {
        Ins *x = &ins[i];
        if (x->kind != K_INSN || !(x->use & (1u << R_FP))) continue;
        if (x->cls == C_LD && reg(x->a[2]) == R_FP) continue;
        if (x->cls == C_ST && reg(x->a[2]) == R_FP && reg(x->a[0]) != R_FP) continue;
        if (x->cls == C_ST && reg(x->a[2]) == R_SP) continue;              /* the prologue saves fp */
        if (x->cls == C_I2 && !strcmp(x->op, "addi") && reg(x->a[1]) == R_FP) continue;
        if (x->cls == C_M2 && !strcmp(x->op, "mv") && reg(x->a[1]) == R_FP) continue;
        if (x->cls == C_RET) continue;
        return 0;
    }
    int *uses = xcalloc(ncands + 1, sizeof(int));
    for (int c = 0; c < ncands; c++) {
        int k0 = cands[c], csz = csize[c];
        for (int i = 0; i < nins && uses[c] >= 0; i++) {
            Ins *x = &ins[i];
            long long o;
            if (x->kind != K_INSN) continue;
            if ((x->cls == C_LD || x->cls == C_ST) && reg(x->a[2]) == R_FP) {
                if (!parse_imm(x->a[1], &o)) { uses[c] = -1; break; }
                int sz = x->op[1] == 'w' ? 4 : x->op[1] == 'h' ? 2 : 1;
                if (o + sz <= k0 || o >= k0 + csz) continue;
                /* only whole accesses of its own size; loads extended as its type is */
                if (o != k0 || sz != csz) uses[c] = -1;
                else if (x->cls == C_LD && csz < 4 && (x->op[2] == 'u') != (cuns[c] != 0)) uses[c] = -1;
                else uses[c]++;
            } else if (x->cls == C_I2 && !strcmp(x->op, "addi") && reg(x->a[1]) == R_FP) {
                if (!parse_imm(x->a[2], &o)) { uses[c] = -1; break; }
                if (o >= k0 && o < k0 + 4) uses[c] = -1;          /* its address taken */
            }
        }
    }
    /* the registers to give out: in a function that calls nothing, first
     * the temporaries it does not use at all (nothing else can change them
     * and they need not be saved), then s1..s11 */
    int give[32], ngive = 0, leaf = 1;
    unsigned refd = 0;
    for (int i = 0; i < nins; i++) {
        Ins *x = &ins[i];
        if (x->kind != K_INSN) continue;
        refd |= x->use | x->def;
        if (x->cls == C_CALL || x->cls == C_JALR || x->cls == C_UNKNOWN) leaf = 0;
    }
    if (leaf)
        for (int k = 0; leaf_regs[k]; k++)
            if (!(refd & (1u << reg(leaf_regs[k])))) give[ngive++] = reg(leaf_regs[k]);
    for (int k = 0; k < 11; k++) give[ngive++] = sreg[k];
    /* the most used first */
    int any = 0;
    for (int n = 0; n < ngive; n++) {
        int best = -1;
        for (int c = 0; c < ncands; c++)
            if (uses[c] > 0 && (best < 0 || uses[c] > uses[best])) best = c;
        if (best < 0) break;
        char off[24];
        snprintf(off, sizeof off, "%d", cands[best]);
        char *s = regnames[give[n]];
        int csz = csize[best];
        for (int i = 0; i < nins; i++) {
            Ins *x = &ins[i];
            if (x->kind != K_INSN || (x->cls != C_LD && x->cls != C_ST) || reg(x->a[2]) != R_FP ||
                strcmp(x->a[1], off))
                continue;
            char r[48];
            strcpy(r, x->a[0]);
            if (x->cls == C_LD) {
                make(i, "mv", r, s, 0);
            } else if (csz == 4) {
                make(i, "mv", s, r, 0);
            } else if (csz == 1 && cuns[best]) {
                make(i, "andi", s, r, "255");
            } else {
                /* the register holds the value as a load of its type would give it */
                char *sh = csz == 1 ? "24" : "16";
                make(i, "slli", s, r, sh);
                insert_after(i);
                make(i + 1, cuns[best] ? "srli" : "srai", s, s, sh);
                i++;
            }
        }
        promoted |= 1u << give[n];
        uses[best] = 0;
        any = 1;
    }
    free(uses);
    return any;
}



static void optimize(void) {
    find_targets();
    for (int round = 0; round < 50; round++) {
        int any = 0;
        liveness();
        any |= sweep(rule_jump);
        if (any) {
            find_targets();
            liveness();
        }
        any |= sweep(rule_far);
        if (any) liveness();
        any |= sweep(rule_thread);
        any |= sweep(rule_canon);
        any |= sweep(rule_bool);
        any |= sweep(rule_offset);
        any |= sweep(rule_pushpop);
        any |= sweep(rule_addr);
        any |= sweep(rule_imm);
        any |= sweep(rule_forward);
        any |= sweep(rule_copy);
        any |= sweep(rule_coalesce);
        any |= sweep(rule_branch);
        any |= sweep(rule_dead);
        if (!any) break;
    }
}

/* Write the lines collected since the last flush, optimised if 'fn' says
 * they are a function's (and the optimiser is on), and forget them. */
void opt_flush(FILE *out, int fn) {
    if (fn && opt_level > 0) {
        optimize();
        if (save_base) {
            if (promote()) {
                find_targets();
                optimize();
            }
            frameless();
        }
    }
    for (int i = 0; i < nins; i++) {
        if (ins[i].kind == K_DEAD) continue;
        if (!strncmp(ins[i].text, "#rcc-", 5)) {
            int restore = !strcmp(ins[i].text, "#rcc-restore");
            for (int n = 0; n < 11; n++)
                if (promoted & (1u << sreg[n]) && ins[i].kind == K_OTHER)
                    fprintf(out, "\t%s %s, %d(fp)\n", restore ? "lw" : "sw", regnames[sreg[n]], save_base + 4 * n);
            continue;
        }
        fputs(ins[i].text, out);
        fputc('\n', out);
    }
    nins = 0;
    if (fn) opt_begin(0, 2);
}
