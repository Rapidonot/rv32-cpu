/* gen.c - rcc's code generator: syntax tree to RV32IM assembly.
 *
 * A stack machine. Every expression leaves its value in a0; a binary
 * operator evaluates one side, pushes it on the stack, evaluates the
 * other and pops the first into a1. An expression of array, struct or
 * function type has its address as its value. Nothing is kept in
 * registers between statements, so the code is slow but simple to check.
 *
 * Frame of a function (fp is the stack pointer at entry; it grows down):
 *   fp + 4k        the (k+8)-th argument, passed on the stack by the caller
 *   fp - 32 .. -4  a variadic function's a0..a7, so that all its arguments
 *                  lie in one array (va_start points into it)
 *   fp - va - 4    saved ra, fp - va - 8 the caller's fp (va: 32 or 0)
 *   below          locals, 16-byte aligned overall
 * Scratch registers: a1 (second operand), t1 (address of a store),
 * t2 (saved value), t3 (called address), t5 (large offsets).
 */
#include "rcc.h"
#include <stdarg.h>

static FILE *out;
static int depth;           /* bytes pushed by the stack machine */
static int count;
static Obj *fn;
static int va;              /* 32 for a variadic function, else 0 */

/* Every line goes to opt.c, which keeps a function's lines until its end,
 * optimises them and writes them out (opt_flush). */
static void emit(char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    buf[0] = '\t';
    vsnprintf(buf + 1, sizeof buf - 1, fmt, ap);
    va_end(ap);
    opt_line(strndup_(buf, strlen(buf)));
}

/* text of one or more whole lines, each ending in a newline */
static void outf(char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    char *p = buf;
    while (*p) {
        char *e = strchr(p, '\n');
        int len = e ? e - p : (int)strlen(p);
        opt_line(strndup_(p, len));
        p += len;
        if (e) p++;
    }
}

static void push(void) {
    emit("addi sp, sp, -4");
    emit("sw a0, 0(sp)");
    depth += 4;
}

static void pop(char *reg) {
    emit("lw %s, 0(sp)", reg);
    emit("addi sp, sp, 4");
    depth -= 4;
}

/* a long long is in a0 (low word) and a1 (high word); on the stack the
 * low word is at the lower address, as in memory */
static void push64(void) {
    emit("addi sp, sp, -8");
    emit("sw a0, 0(sp)");
    emit("sw a1, 4(sp)");
    depth += 8;
}

static void pop64(char *lo, char *hi) {
    emit("lw %s, 0(sp)", lo);
    emit("lw %s, 4(sp)", hi);
    emit("addi sp, sp, 8");
    depth -= 8;
}

static void push_t(Type *t) {
    if (is8(t)) push64();
    else push();
}

/* Call a function of libgcc (64-bit multiply, divide, shifts) with sp
 * 16-byte aligned. Its arguments are in a0..a3 already. */
static void libcall(char *name) {
    int pad = (16 - depth % 16) % 16;
    if (pad) emit("addi sp, sp, -%d", pad);
    emit("call %s", name);
    if (pad) emit("addi sp, sp, %d", pad);
}

static char *sym(Obj *v) { return v->asm_name ? v->asm_name : v->name; }

static void fp_addr(char *reg, int off) {
    if (off >= -2048 && off < 2048) {
        emit("addi %s, fp, %d", reg, off);
    } else {
        emit("li t5, %d", off);
        emit("add %s, fp, t5", reg);
    }
}

/* Jump to label L when a0 is zero (or non-zero), with a reach of 1 MiB:
 * a conditional branch reaches only 4 KiB. */
static void jump_if_zero(char *l) {
    emit("bnez a0, 1f");
    emit("j %s", l);
    outf("1:\n");
}

static void jump_if_nonzero(char *l) {
    emit("beqz a0, 1f");
    emit("j %s", l);
    outf("1:\n");
}

static int is_aggregate(Type *t) {
    return t->kind == TY_ARRAY || t->kind == TY_STRUCT || t->kind == TY_UNION || t->kind == TY_FUNC;
}

/* a0 holds an address: load the value of type t from it. */
static void load(Type *t) {
    if (is_aggregate(t)) return;
    if (is8(t)) {
        emit("lw a1, 4(a0)");
        emit("lw a0, 0(a0)");
        return;
    }
    if (t->size == 1) emit(t->is_unsigned ? "lbu a0, 0(a0)" : "lb a0, 0(a0)");
    else if (t->size == 2) emit(t->is_unsigned ? "lhu a0, 0(a0)" : "lh a0, 0(a0)");
    else emit("lw a0, 0(a0)");
}

/* Store a0 (a value, or for a struct its address) at the address in t1;
 * a0 keeps the stored value (for a struct, the destination's address). */
static void store(Type *t) {
    if (t->kind == TY_STRUCT || t->kind == TY_UNION) {
        int k = 0;
        for (; k + 4 <= t->size; k += 4) {
            emit("lw a1, %d(a0)", k);
            emit("sw a1, %d(t1)", k);
        }
        for (; k < t->size; k++) {
            emit("lbu a1, %d(a0)", k);
            emit("sb a1, %d(t1)", k);
        }
        emit("mv a0, t1");
        return;
    }
    if (is8(t)) {
        emit("sw a0, 0(t1)");
        emit("sw a1, 4(t1)");
        return;
    }
    if (t->size == 1) emit("sb a0, 0(t1)");
    else if (t->size == 2) emit("sh a0, 0(t1)");
    else emit("sw a0, 0(t1)");
}

/* Convert the value in a0 from type 'from' to type 'to'. */
/* The libgcc routine that converts between a floating type and another
 * type, the integer side as int, unsigned, long long or unsigned long long. */
static char *conv_name(Type *from, Type *to) {
    static char buf[32];
    Type *f = is_flonum(from) ? from : to;      /* the floating side */
    Type *i = is_flonum(from) ? to : from;      /* the other */
    char *fs = f->size == 4 ? "sf" : "df";
    char *is_ = is64(i) ? (i->is_unsigned ? "undi" : "di") : (i->is_unsigned ? "unsi" : "si");
    if (is_flonum(from)) snprintf(buf, sizeof buf, "__fix%s%s", i->is_unsigned ? "uns" : "", fs);
    else snprintf(buf, sizeof buf, "__float%s%s", is_, fs);
    if (is_flonum(from)) {
        /* __fixsfsi, __fixunsdfdi, ...: the integer kind last */
        snprintf(buf, sizeof buf, "__fix%s%s%s", i->is_unsigned ? "uns" : "", fs, is64(i) ? "di" : "si");
    }
    return buf;
}

static void cast(Type *from, Type *to) {
    if (to->kind == TY_VOID) return;
    if (is_flonum(from) || is_flonum(to)) {
        if (is_flonum(from) && is_flonum(to)) {
            if (from->size == to->size) return;
            libcall(from->size == 4 ? "__extendsfdf2" : "__truncdfsf2");
            return;
        }
        if (is_flonum(from)) {
            if (to->kind == TY_BOOL) {
                /* not equal to zero (a NaN is) */
                if (from->size == 4) { emit("li a1, 0"); libcall("__nesf2"); }
                else { emit("li a2, 0"); emit("li a3, 0"); libcall("__nedf2"); }
                emit("snez a0, a0");
                return;
            }
            Type *mid = is64(to) ? to : (to->is_unsigned ? ty_uint : ty_int);
            libcall(conv_name(from, mid));
            cast(mid, to);                       /* to a narrower integer */
            return;
        }
        /* an integer (or pointer) to floating: through int, unsigned or 64 bits */
        Type *mid = is64(from) ? from : (from->is_unsigned || from->kind == TY_PTR ? ty_uint : ty_int);
        if (!is64(from)) cast(from, mid);
        libcall(conv_name(mid, to));
        return;
    }
    if (is64(from) && !is64(to)) {
        if (to->kind == TY_BOOL) {
            emit("or a0, a0, a1");
            emit("snez a0, a0");
            return;
        }
        from = ty_uint;                      /* the low word, then as below */
    }
    if (is64(to)) {
        if (is64(from)) return;
        if (from->is_unsigned) emit("li a1, 0");
        else emit("srai a1, a0, 31");
        return;
    }
    if (to->kind == TY_BOOL) {
        if (from->kind != TY_BOOL) emit("snez a0, a0");
        return;
    }
    if (is_aggregate(from)) return;          /* an address becomes a pointer */
    if (to->size == 1) {
        if (from->size == 1 && from->is_unsigned == to->is_unsigned) return;
        if (to->is_unsigned) {
            emit("andi a0, a0, 255");
        } else {
            emit("slli a0, a0, 24");
            emit("srai a0, a0, 24");
        }
    } else if (to->size == 2) {
        if (from->size == 1 && (from->is_unsigned || !to->is_unsigned)) return;
        if (from->size == 2 && from->is_unsigned == to->is_unsigned) return;
        emit("slli a0, a0, 16");
        emit(to->is_unsigned ? "srli a0, a0, 16" : "srai a0, a0, 16");
    }
}

static void gen(Node *n);
static void gen_stmt(Node *n);

static void gen_addr(Node *n) {
    switch (n->kind) {
    case ND_VAR:
        if (n->var->is_local) fp_addr("a0", n->var->offset);
        else emit("la a0, %s", sym(n->var));
        return;
    case ND_DEREF:
        gen(n->lhs);
        return;
    case ND_MEMBER:
        gen_addr(n->lhs);
        if (n->member->offset) emit("addi a0, a0, %d", n->member->offset);
        return;
    case ND_STMTEXPR:
        for (Node *s = n->body; s; s = s->next) gen_stmt(s);
        if (n->lhs) gen_addr(n->lhs);
        return;
    case ND_COMMA:
        gen(n->lhs);
        gen_addr(n->rhs);
        return;
    case ND_FUNCREF:
        emit("la a0, %s", n->name);
        return;
    default:
        /* struct-valued expressions (assignment, ?:) have their address as value */
        if (n->ty->kind == TY_STRUCT || n->ty->kind == TY_UNION) {
            gen(n);
            return;
        }
    }
    error_tok(n->tok, "not an lvalue");
}

static void binop(int kind, Type *t) {
    /* a0 = a0 op a1 in type t */
    switch (kind) {
    case ND_ADD: emit("add a0, a0, a1"); break;
    case ND_SUB: emit("sub a0, a0, a1"); break;
    case ND_MUL: emit("mul a0, a0, a1"); break;
    case ND_DIV: emit(t->is_unsigned ? "divu a0, a0, a1" : "div a0, a0, a1"); break;
    case ND_MOD: emit(t->is_unsigned ? "remu a0, a0, a1" : "rem a0, a0, a1"); break;
    case ND_AND: emit("and a0, a0, a1"); break;
    case ND_OR: emit("or a0, a0, a1"); break;
    case ND_XOR: emit("xor a0, a0, a1"); break;
    case ND_SHL: emit("sll a0, a0, a1"); break;
    case ND_SHR: emit(t->is_unsigned ? "srl a0, a0, a1" : "sra a0, a0, a1"); break;
    default: error("internal: bad binary operator %d", kind);
    }
}

/* a0:a1 = a0:a1 op a2:a3 in a 64-bit type (shifts: the count in a2) */
static void binop64(int kind, Type *t) {
    switch (kind) {
    case ND_ADD:
        emit("add a0, a0, a2");
        emit("sltu t0, a0, a2");
        emit("add a1, a1, a3");
        emit("add a1, a1, t0");
        return;
    case ND_SUB:
        emit("sltu t0, a0, a2");
        emit("sub a0, a0, a2");
        emit("sub a1, a1, a3");
        emit("sub a1, a1, t0");
        return;
    case ND_AND: emit("and a0, a0, a2"); emit("and a1, a1, a3"); return;
    case ND_OR: emit("or a0, a0, a2"); emit("or a1, a1, a3"); return;
    case ND_XOR: emit("xor a0, a0, a2"); emit("xor a1, a1, a3"); return;
    case ND_MUL: libcall("__muldi3"); return;
    case ND_DIV: libcall(t->is_unsigned ? "__udivdi3" : "__divdi3"); return;
    case ND_MOD: libcall(t->is_unsigned ? "__umoddi3" : "__moddi3"); return;
    case ND_SHL: emit("andi a2, a2, 63"); libcall("__ashldi3"); return;
    case ND_SHR: emit("andi a2, a2, 63"); libcall(t->is_unsigned ? "__lshrdi3" : "__ashrdi3"); return;
    default: error("internal: bad 64-bit operator %d", kind);
    }
}

/* Floating arithmetic: a0 op a1 (float) or a0:a1 op a2:a3 (double). */
static void binop_float(int kind, Type *t) {
    char *op = kind == ND_ADD ? "add" : kind == ND_SUB ? "sub" : kind == ND_MUL ? "mul" : kind == ND_DIV ? "div" : 0;
    if (!op) error("internal: bad floating operator %d", kind);
    libcall(format("__%s%s3", op, t->size == 4 ? "sf" : "df"));
}

/* Floating comparison of the same operands; a0 becomes 0 or 1. libgcc's
 * routines return a number whose sign says the answer, and give "false"
 * for every ordered comparison with a NaN. */
static void compare_float(int kind, Type *t) {
    char *fs = t->size == 4 ? "sf" : "df";
    if (kind == ND_EQ) { libcall(format("__eq%s2", fs)); emit("seqz a0, a0"); }
    else if (kind == ND_NE) { libcall(format("__ne%s2", fs)); emit("snez a0, a0"); }
    else if (kind == ND_LT) { libcall(format("__lt%s2", fs)); emit("slti a0, a0, 0"); }
    else { libcall(format("__le%s2", fs)); emit("slti a0, a0, 1"); }
}

/* a0 = a0:a1 < a2:a3 (or <= with le), signed or unsigned */
static void less64(int u, int le) {
    if (le) {
        /* a <= b is !(b < a) */
        emit("mv t0, a0"); emit("mv a0, a2"); emit("mv a2, t0");
        emit("mv t0, a1"); emit("mv a1, a3"); emit("mv a3, t0");
    }
    emit("bne a1, a3, 1f");
    emit("sltu a0, a0, a2");
    emit("j 2f");
    outf("1:\n");
    emit(u ? "sltu a0, a1, a3" : "slt a0, a1, a3");
    outf("2:\n");
    if (le) emit("xori a0, a0, 1");
}

/* A condition: a0 non-zero when the value of n is. */
static void gen_cond(Node *n) {
    gen(n);
    if (is_flonum(n->ty)) cast(n->ty, ty_bool);
    else if (is64(n->ty)) emit("or a0, a0, a1");
}

/* Where each argument goes, by the ilp32 calling convention: integer
 * registers a0..a7 in order, then the stack. A 64-bit value takes two
 * registers; through '...' it starts at an even register; if only a7 is
 * left (not through '...') its low word goes there and its high word on
 * the stack. On the stack a 64-bit value is 8-byte aligned. */
typedef struct {
    int reg;             /* first register, or -1 */
    int stack;           /* offset in the stack area of what is there, or -1 */
} ArgLoc;

static int layout(Type **types, int n, int nfixed, ArgLoc *loc, int *regs_used) {
    int r = 0, so = 0;
    for (int k = 0; k < n; k++) {
        int wide = types[k]->size == 8;
        loc[k].reg = -1;
        loc[k].stack = -1;
        if (!wide) {
            if (r < 8) loc[k].reg = r++;
            else { loc[k].stack = so; so += 4; }
            continue;
        }
        if (k >= nfixed && (r & 1)) r++;          /* through '...': an even register */
        if (r <= 6) {
            loc[k].reg = r;
            r += 2;
        } else if (r == 7) {
            loc[k].reg = 7;                        /* low word in a7, high word on the stack */
            loc[k].stack = so;
            so += 4;
            r = 8;
        } else {
            so = (so + 7) & ~7;
            loc[k].stack = so;
            so += 8;
        }
    }
    if (regs_used) *regs_used = r;
    return so;
}

/* setjmp returns a second time, from longjmp, after code that ran in
 * between may have reused the stack below the frame: the values this stack
 * machine had pushed before the call (pending: from sp up) would be lost.
 * So around a call of setjmp they are copied to a save area in the frame
 * and copied back after the call returns, either time. */
#define SETJMP_SAVE 128

static void setjmp_copy(int to_frame, int sp_off, int bytes) {
    if (bytes > SETJMP_SAVE) error("%s: too much pending around setjmp", fn->name);
    for (int k = 0; k < bytes; k += 4) {
        if (to_frame) {
            emit("lw t0, %d(sp)", sp_off + k);
            fp_addr("t1", fn->setjmp_save + k);
            emit("sw t0, 0(t1)");
        } else {
            fp_addr("t1", fn->setjmp_save + k);
            emit("lw t0, 0(t1)");
            emit("sw t0, %d(sp)", sp_off + k);
        }
    }
}

static void gen_call(Node *n) {
    int nargs = n->nargs;
    int sj = n->lhs->kind == ND_FUNCREF && is_setjmp(n->lhs->name) ? depth : 0;
    if (sj) setjmp_copy(1, 0, sj);
    Node **args = xmalloc(sizeof(Node *) * (nargs + 1));
    Type **types = xmalloc(sizeof(Type *) * (nargs + 1));
    ArgLoc *loc = xmalloc(sizeof(ArgLoc) * (nargs + 1));
    int k = 0;
    for (Node *a = n->args; a; a = a->next) {
        types[k] = a->ty;
        args[k++] = a;
    }
    int nfixed = n->functy->variadic ? n->functy->nparams : nargs;
    int area = (layout(types, nargs, nfixed, loc, 0) + 15) & ~15;
    /* the stack area for arguments, placed so that sp is 16-aligned at the call */
    int pad = (16 - (depth + area) % 16) % 16;
    if (pad + area) {
        emit("addi sp, sp, -%d", pad + area);
        depth += pad + area;
    }
    /* every argument's value, pushed in order */
    int pushed = 0;
    for (k = 0; k < nargs; k++) {
        gen(args[k]);
        push_t(args[k]->ty);
        pushed += types[k]->size == 8 ? 8 : 4;
    }
    int direct = n->lhs->kind == ND_FUNCREF;
    if (!direct) {
        gen(n->lhs);
        emit("mv t3, a0");
    }
    /* then each popped, last first, into its registers or its place in the
     * area, which starts 'pushed' bytes above sp once this one is popped */
    for (k = nargs - 1; k >= 0; k--) {
        int wide = types[k]->size == 8;
        pushed -= wide ? 8 : 4;
        if (wide) pop64("t0", "t1");
        else pop("t0");
        ArgLoc *l = &loc[k];
        if (l->reg >= 0) {
            emit("mv a%d, t0", l->reg);
            if (wide && l->reg < 7) emit("mv a%d, t1", l->reg + 1);
            if (wide && l->reg == 7) emit("sw t1, %d(sp)", l->stack + pushed);
        } else {
            emit("sw t0, %d(sp)", l->stack + pushed);
            if (wide) emit("sw t1, %d(sp)", l->stack + pushed + 4);
        }
    }
    if (direct) emit("call %s", n->lhs->name);
    else emit("jalr t3");
    if (sj) {
        emit("mv t2, a0");
        setjmp_copy(0, pad + area, sj);
        emit("mv a0, t2");
    }
    if (pad + area) emit("addi sp, sp, %d", pad + area);
    depth -= pad + area;
    free(args);
    free(types);
    free(loc);
    /* the callee extends a narrow return value; _Bool too */
}

static void gen(Node *n) {
    char l1[32], l2[32];
    switch (n->kind) {
    case ND_NUM:
        emit("li a0, %d", (int)n->val);
        if (is8(n->ty)) emit("li a1, %d", (int)(n->val >> 32));
        return;
    case ND_VAR:
    case ND_MEMBER:
    case ND_DEREF:
        gen_addr(n);
        load(n->ty);
        return;
    case ND_FUNCREF:
        emit("la a0, %s", n->name);
        return;
    case ND_ADDR:
        gen_addr(n->lhs);
        return;
    case ND_CAST:
        gen(n->lhs);
        cast(n->lhs->ty, n->ty);
        return;
    case ND_NEG:
        gen(n->lhs);
        if (is_flonum(n->ty)) {
            /* flip the sign bit (also of a zero or a NaN, as gcc does) */
            emit("li t0, 0x80000000");
            emit(n->ty->size == 4 ? "xor a0, a0, t0" : "xor a1, a1, t0");
            return;
        }
        if (is64(n->ty)) {
            emit("snez t0, a0");
            emit("neg a1, a1");
            emit("sub a1, a1, t0");
        }
        emit("neg a0, a0");
        return;
    case ND_NOT:
        gen_cond(n->lhs);
        emit("seqz a0, a0");
        return;
    case ND_BITNOT:
        gen(n->lhs);
        emit("not a0, a0");
        if (is64(n->ty)) emit("not a1, a1");
        return;
    case ND_LOGAND:
    case ND_LOGOR: {
        int c = ++count;
        snprintf(l1, sizeof l1, ".L.sc.%d", c);
        gen_cond(n->lhs);
        emit("snez a0, a0");
        if (n->kind == ND_LOGAND) jump_if_zero(l1);
        else jump_if_nonzero(l1);
        gen_cond(n->rhs);
        emit("snez a0, a0");
        outf("%s:\n", l1);
        return;
    }
    case ND_COND: {
        int c = ++count;
        snprintf(l1, sizeof l1, ".L.else.%d", c);
        snprintf(l2, sizeof l2, ".L.end.%d", c);
        gen_cond(n->cond);
        jump_if_zero(l1);
        gen(n->then);
        emit("j %s", l2);
        outf("%s:\n", l1);
        gen(n->els);
        outf("%s:\n", l2);
        return;
    }
    case ND_COMMA:
        gen(n->lhs);
        gen(n->rhs);
        return;
    case ND_ASSIGN:
        gen_addr(n->lhs);
        push();
        gen(n->rhs);
        pop("t1");
        store(n->ty);
        return;
    case ND_OPASSIGN: {
        Type *opt = n->functy;        /* the type the operation is done in */
        Type *lt = n->lhs->ty;
        int wide = is8(opt);
        gen_addr(n->lhs);
        push();
        load(lt);
        cast(lt, opt->kind == TY_PTR ? lt : opt);
        push_t(opt);
        gen(n->rhs);
        if (wide) {
            emit("mv a2, a0");
            emit("mv a3, a1");
            pop64("a0", "a1");
            if (is_flonum(opt)) binop_float(n->val, opt);
            else binop64(n->val, opt);
        } else {
            emit("mv a1, a0");
            pop("a0");
            if (is_flonum(opt)) binop_float(n->val, opt);
            else binop(n->val, opt->kind == TY_PTR ? ty_uint : opt);
        }
        cast(opt->kind == TY_PTR ? lt : opt, lt);
        pop("t1");
        store(lt);
        return;
    }
    case ND_PREINC:
    case ND_POSTINC:
        if (is_flonum(n->ty)) {
            /* the old value is kept on the stack: the call clobbers t* */
            int sz = n->ty->size;
            gen_addr(n->lhs);
            push();
            load(n->ty);
            push_t(n->ty);
            if (sz == 4) emit("li a1, 0x3f800000");                 /* 1.0f */
            else { emit("li a2, 0"); emit("li a3, 0x3ff00000"); }  /* 1.0 */
            binop_float(n->val > 0 ? ND_ADD : ND_SUB, n->ty);
            emit("lw t1, %d(sp)", sz == 8 ? 8 : 4);
            store(n->ty);
            if (n->kind == ND_POSTINC) {
                if (sz == 8) pop64("a0", "a1");
                else pop("a0");
            } else {
                emit("addi sp, sp, %d", sz == 8 ? 8 : 4);
                depth -= sz == 8 ? 8 : 4;
            }
            emit("addi sp, sp, 4");
            depth -= 4;
            return;
        }
        gen_addr(n->lhs);
        push();
        load(n->ty);
        emit("mv t2, a0");
        if (is64(n->ty)) {
            emit("mv t4, a1");
            emit("addi a0, a0, %d", (int)n->val);
            emit("sltu t0, a0, t2");          /* the carry of the low word */
            if (n->val < 0) emit("addi a1, a1, -1");
            emit("add a1, a1, t0");
        } else {
            emit("addi a0, a0, %d", (int)n->val);
        }
        if (n->ty->kind == TY_BOOL) emit(n->val > 0 ? "li a0, 1" : "snez a0, a0");
        else if (!is64(n->ty)) cast(ty_int, n->ty);
        pop("t1");
        store(n->ty);
        if (n->kind == ND_POSTINC) {
            emit("mv a0, t2");
            if (is64(n->ty)) emit("mv a1, t4");
        }
        return;
    case ND_CALL:
        gen_call(n);
        return;
    case ND_STMTEXPR:
        for (Node *s = n->body; s; s = s->next) gen_stmt(s);
        if (n->lhs) gen(n->lhs);
        return;
    case ND_VA_START:
        gen_addr(n->lhs);
        emit("mv t1, a0");
        fp_addr("a0", -32 + fn->va_area);
        emit("sw a0, 0(t1)");
        return;
    case ND_VA_ARG:
        gen_addr(n->lhs);
        emit("mv t1, a0");
        emit("lw a0, 0(t1)");
        if (n->ty->size == 8) {
            /* 8-byte values lie 8-byte aligned (an even register pair) */
            emit("addi a0, a0, 7");
            emit("andi a0, a0, -8");
        }
        emit("addi t2, a0, %d", n->ty->size == 8 ? 8 : 4);
        emit("sw t2, 0(t1)");
        load(n->ty);
        return;
    case ND_EQ:
    case ND_NE:
    case ND_LT:
    case ND_LE:
        if (is_flonum(n->lhs->ty)) {
            gen(n->rhs);
            push_t(n->rhs->ty);
            gen(n->lhs);
            if (n->lhs->ty->size == 8) pop64("a2", "a3");
            else pop("a1");
            compare_float(n->kind, n->lhs->ty);
            return;
        }
        if (is64(n->lhs->ty)) {
            gen(n->rhs);
            push64();
            gen(n->lhs);
            pop64("a2", "a3");
            if (n->kind == ND_EQ || n->kind == ND_NE) {
                emit("xor a0, a0, a2");
                emit("xor a1, a1, a3");
                emit("or a0, a0, a1");
                emit(n->kind == ND_EQ ? "seqz a0, a0" : "snez a0, a0");
            } else {
                less64(n->lhs->ty->is_unsigned, n->kind == ND_LE);
            }
            return;
        }
        gen(n->rhs);
        push();
        gen(n->lhs);
        pop("a1");
        {
            int u = n->lhs->ty->is_unsigned;
            if (n->kind == ND_EQ) {
                emit("sub a0, a0, a1");
                emit("seqz a0, a0");
            } else if (n->kind == ND_NE) {
                emit("sub a0, a0, a1");
                emit("snez a0, a0");
            } else if (n->kind == ND_LT) {
                emit(u ? "sltu a0, a0, a1" : "slt a0, a0, a1");
            } else {
                emit(u ? "sltu a0, a1, a0" : "slt a0, a1, a0");
                emit("xori a0, a0, 1");
            }
        }
        return;
    default:
        break;
    }
    if (n->kind >= ND_ADD && n->kind <= ND_DIV && is_flonum(n->ty)) {
        gen(n->rhs);
        push_t(n->ty);
        gen(n->lhs);
        if (n->ty->size == 8) pop64("a2", "a3");
        else pop("a1");
        binop_float(n->kind, n->ty);
        return;
    }
    if (n->kind >= ND_ADD && n->kind <= ND_SHR && is64(n->ty)) {
        gen(n->rhs);
        if (n->kind == ND_SHL || n->kind == ND_SHR) {
            push();
            gen(n->lhs);
            pop("a2");
        } else {
            push64();
            gen(n->lhs);
            pop64("a2", "a3");
        }
        binop64(n->kind, n->ty);
        return;
    }
    if (n->kind >= ND_ADD && n->kind <= ND_SHR) {
        gen(n->rhs);
        push();
        gen(n->lhs);
        pop("a1");
        binop(n->kind, n->ty->kind == TY_PTR ? ty_uint : n->ty);
        return;
    }
    error_tok(n->tok, "internal: cannot generate this expression (%d)", n->kind);
}

static void gen_stmt(Node *n) {
    char l1[48], l2[48];
    int c;
    switch (n->kind) {
    case ND_NOP:
        return;
    case ND_EXPR_STMT:
        gen(n->lhs);
        return;
    case ND_BLOCK:
        for (Node *s = n->body; s; s = s->next) gen_stmt(s);
        return;
    case ND_RETURN:
        if (n->lhs) {
            if (n->lhs->ty->kind == TY_STRUCT || n->lhs->ty->kind == TY_UNION)
                error_tok(n->tok, "returning a struct is not supported");
            gen(n->lhs);
        }
        emit("j .L.return.%s", fn->name);
        return;
    case ND_IF:
        c = ++count;
        snprintf(l1, sizeof l1, ".L.else.%d", c);
        snprintf(l2, sizeof l2, ".L.end.%d", c);
        gen_cond(n->cond);
        jump_if_zero(l1);
        gen_stmt(n->then);
        emit("j %s", l2);
        outf("%s:\n", l1);
        if (n->els) gen_stmt(n->els);
        outf("%s:\n", l2);
        return;
    case ND_WHILE:
        snprintf(l1, sizeof l1, ".L.%d", n->cont);
        snprintf(l2, sizeof l2, ".L.%d", n->brk);
        outf("%s:\n", l1);
        gen_cond(n->cond);
        jump_if_zero(l2);
        gen_stmt(n->then);
        emit("j %s", l1);
        outf("%s:\n", l2);
        return;
    case ND_DO:
        c = ++count;
        snprintf(l1, sizeof l1, ".L.do.%d", c);
        outf("%s:\n", l1);
        gen_stmt(n->then);
        outf(".L.%d:\n", n->cont);
        gen_cond(n->cond);
        jump_if_nonzero(l1);
        outf(".L.%d:\n", n->brk);
        return;
    case ND_FOR:
        c = ++count;
        snprintf(l1, sizeof l1, ".L.for.%d", c);
        snprintf(l2, sizeof l2, ".L.%d", n->brk);
        for (Node *s = n->init; s; s = s->next) gen_stmt(s);
        outf("%s:\n", l1);
        if (n->cond) {
            gen_cond(n->cond);
            jump_if_zero(l2);
        }
        gen_stmt(n->then);
        outf(".L.%d:\n", n->cont);
        if (n->inc) gen(n->inc);
        emit("j %s", l1);
        outf("%s:\n", l2);
        return;
    case ND_SWITCH:
        gen(n->cond);
        for (Node *cs = n->cases; cs; cs = cs->next_case) {
            if (is64(n->cond->ty)) {
                emit("li a2, %d", (int)(cs->val >> 32));
                emit("bne a1, a2, 1f");
            }
            emit("li a1, %d", (int)cs->val);
            emit("bne a0, a1, 1f");
            emit("j .L.case.%d", cs->label);
            outf("1:\n");
        }
        if (n->has_default) emit("j .L.case.%d", n->default_label);
        emit("j .L.%d", n->brk);
        gen_stmt(n->then);
        outf(".L.%d:\n", n->brk);
        return;
    case ND_CASE:
        outf(".L.case.%d:\n", n->label);
        gen_stmt(n->lhs);
        return;
    case ND_BREAK:
        emit("j .L.%d", n->brk);
        return;
    case ND_CONTINUE:
        emit("j .L.%d", n->cont);
        return;
    case ND_GOTO:
        emit("j .L.label.%s.%s", fn->name, n->name);
        return;
    case ND_LABEL:
        outf(".L.label.%s.%s:\n", fn->name, n->name);
        gen_stmt(n->lhs);
        return;
    case ND_ZERO: {
        int size = n->var->ty->size;
        fp_addr("t1", n->var->offset);
        if (size > 64) {
            c = ++count;
            emit("li a1, %d", size / 4);
            outf(".L.zero.%d:\n", c);
            emit("sw zero, 0(t1)");
            emit("addi t1, t1, 4");
            emit("addi a1, a1, -1");
            emit("bnez a1, .L.zero.%d", c);
            for (int k = 0; k < size % 4; k++) emit("sb zero, %d(t1)", k);
        } else {
            int k = 0;
            for (; k + 4 <= size; k += 4) emit("sw zero, %d(t1)", k);
            for (; k < size; k++) emit("sb zero, %d(t1)", k);
        }
        return;
    }
    default:
        gen(n);
        return;
    }
}

static int align_to(int n, int a) { return (n + a - 1) / a * a; }

static void gen_function(Obj *f) {
    fn = f;
    va = f->ty->variadic ? 32 : 0;
    /* lay out the locals below the saved registers */
    int off = 8 + va;
    int k = 0, np = 0;
    for (Obj *p = f->params; p; p = p->next_param) np++;
    Type **types = xmalloc(sizeof(Type *) * (np + 1));
    ArgLoc *loc = xmalloc(sizeof(ArgLoc) * (np + 1));
    for (Obj *p = f->params; p; p = p->next_param) types[k++] = p->ty;
    int stack_used = layout(types, np, np, loc, &f->va_area);
    if (f->va_area >= 8) f->va_area = 32 + stack_used;   /* va_start: fp - 32 + this */
    else f->va_area *= 4;
    k = 0;
    for (Obj *p = f->params; p; p = p->next_param, k++) {
        if (loc[k].reg < 0) {
            p->offset = loc[k].stack;      /* where the caller put it */
            p->stack_param = 1;
        }
    }
    if (f->calls_setjmp) {
        off = align_to(off + SETJMP_SAVE, 4);
        f->setjmp_save = -off;
    }
    /* the optimiser may keep locals in s1..s11, saved here (opt.c) */
    int promote = opt_level > 0 && !f->calls_setjmp;
    if (promote) off = align_to(off + 44, 4);
    opt_begin(promote ? -off : 0, f->ty->ret->kind == TY_VOID ? 0 : is8(f->ty->ret) ? 2 : 1);
    for (Obj *v = f->locals; v; v = v->next) {
        if (v->stack_param) continue;
        int al = v->ty->align < 4 ? 4 : v->ty->align;
        off = align_to(off + v->ty->size, al);
        v->offset = -off;
        if (promote && (v->ty->size == 4 || v->ty->size == 2 || v->ty->size == 1) && !is_aggregate(v->ty))
            opt_local(v->offset, v->ty->size, v->ty->is_unsigned || v->ty->kind == TY_BOOL);
    }
    int frame = align_to(off - 8 - va, 16);
    if (!f->is_static) outf("\t.globl %s\n", f->name);
    outf("\t.text\n\t.balign 4\n\t.type %s, @function\n%s:\n", f->name, f->name);
    emit("addi sp, sp, -%d", 16 + va);
    emit("sw ra, 12(sp)");
    emit("sw fp, 8(sp)");
    emit("addi fp, sp, %d", 16 + va);
    if (frame) {
        if (frame < 2048) {
            emit("addi sp, sp, -%d", frame);
        } else {
            emit("li t5, %d", frame);
            emit("sub sp, sp, t5");
        }
    }
    if (promote) outf("#rcc-save\n");
    if (va)
        for (k = 0; k < 8; k++) emit("sw a%d, %d(fp)", k, -32 + 4 * k);
    k = 0;
    for (Obj *p = f->params; p; p = p->next_param, k++) {
        int r = loc[k].reg;
        if (r < 0) continue;
        fp_addr("t1", p->offset);
        int sz = p->ty->size;
        if (sz == 8) {
            emit("sw a%d, 0(t1)", r);
            if (r < 7) {
                emit("sw a%d, 4(t1)", r + 1);
            } else {
                emit("lw t0, %d(fp)", loc[k].stack);
                emit("sw t0, 4(t1)");
            }
            continue;
        }
        emit("%s a%d, 0(t1)", sz == 1 ? "sb" : sz == 2 ? "sh" : "sw", r);
    }
    free(types);
    free(loc);
    depth = 0;
    gen_stmt(f->body);
    if (depth != 0) error("internal: stack depth %d at the end of %s", depth, f->name);
    /* main without return returns 0 */
    if (!strcmp(f->name, "main")) emit("li a0, 0");
    outf(".L.return.%s:\n", f->name);
    if (promote) outf("#rcc-restore\n");
    emit("lw ra, %d(fp)", -va - 4);
    emit("mv t0, fp");
    emit("lw fp, %d(fp)", -va - 8);
    emit("mv sp, t0");
    emit("ret");
    outf("\t.size %s, .-%s\n", f->name, f->name);
    opt_flush(out, 1);
}

static void gen_data(Obj *v) {
    char *name = sym(v);
    int size = v->ty->size;
    int al = v->ty->align > v->align ? v->ty->align : v->align;
    if (!v->is_static) outf("\t.globl %s\n", name);
    if (v->init) {
        outf("\t.section %s\n", !strncmp(name, ".L.anon.", 8) ? ".rodata" : ".data");
        outf("\t.balign %d\n\t.type %s, @object\n\t.size %s, %d\n%s:\n", al, name, name, size, name);
        for (int k = 0; k < size;) {
            Reloc *r = 0;
            for (Reloc *x = v->relocs; x; x = x->next)
                if (x->offset == k) r = x;
            if (r) {
                outf("\t.word %s%+d\n", r->label, (int)r->addend);
                k += 4;
                continue;
            }
            outf("\t.byte %d\n", v->init[k]);
            k++;
        }
        opt_flush(out, 0);
        return;
    }
    outf("\t.bss\n\t.balign %d\n\t.type %s, @object\n\t.size %s, %d\n%s:\n\t.zero %d\n", al, name, name,
            size, name, size ? size : 1);
    opt_flush(out, 0);
}

void codegen(Obj *prog, FILE *o) {
    out = o;
    /* the list is newest first: emit in source order */
    int n = 0;
    for (Obj *v = prog; v; v = v->next) n++;
    Obj **all = xmalloc(sizeof(Obj *) * (n + 1));
    int k = n;
    for (Obj *v = prog; v; v = v->next) all[--k] = v;
    outf("\t.option nopic\n");
    opt_flush(out, 0);
    for (k = 0; k < n; k++) {
        Obj *v = all[k];
        if (v->is_func) {
            if (v->is_def) gen_function(v);
        } else if (v->is_def && !v->is_extern) {
            gen_data(v);
        }
    }
    free(all);
}
