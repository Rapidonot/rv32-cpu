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

static void emit(char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(out, "\t");
    vfprintf(out, fmt, ap);
    fprintf(out, "\n");
    va_end(ap);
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
    fprintf(out, "1:\n");
}

static void jump_if_nonzero(char *l) {
    emit("beqz a0, 1f");
    emit("j %s", l);
    fprintf(out, "1:\n");
}

static int is_aggregate(Type *t) {
    return t->kind == TY_ARRAY || t->kind == TY_STRUCT || t->kind == TY_UNION || t->kind == TY_FUNC;
}

/* a0 holds an address: load the value of type t from it. */
static void load(Type *t) {
    if (is_aggregate(t)) return;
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
    if (t->size == 1) emit("sb a0, 0(t1)");
    else if (t->size == 2) emit("sh a0, 0(t1)");
    else emit("sw a0, 0(t1)");
}

/* Convert the value in a0 from type 'from' to type 'to'. */
static void cast(Type *from, Type *to) {
    if (to->kind == TY_VOID) return;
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

static void gen_call(Node *n) {
    int nargs = n->nargs;
    int stack_args = nargs > 8 ? nargs - 8 : 0;
    /* pad so that sp is 16-aligned at the call */
    int pad = (16 - (depth + 4 * stack_args) % 16) % 16;
    if (pad) {
        emit("addi sp, sp, -%d", pad);
        depth += pad;
    }
    Node **args = malloc(sizeof(Node *) * (nargs + 1));
    int k = 0;
    for (Node *a = n->args; a; a = a->next) args[k++] = a;
    for (k = nargs - 1; k >= 0; k--) {
        gen(args[k]);
        push();
    }
    int direct = n->lhs->kind == ND_FUNCREF;
    if (!direct) {
        gen(n->lhs);
        emit("mv t3, a0");
    }
    for (k = 0; k < nargs && k < 8; k++) pop(format("a%d", k));
    if (direct) emit("call %s", n->lhs->name);
    else emit("jalr t3");
    int drop = pad + 4 * stack_args;
    if (drop) emit("addi sp, sp, %d", drop);
    depth -= drop;
    free(args);
    /* the callee extends a narrow return value; _Bool too */
}

static void gen(Node *n) {
    char l1[32], l2[32];
    switch (n->kind) {
    case ND_NUM:
        emit("li a0, %ld", (long)(int)n->val);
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
        emit("neg a0, a0");
        return;
    case ND_NOT:
        gen(n->lhs);
        emit("seqz a0, a0");
        return;
    case ND_BITNOT:
        gen(n->lhs);
        emit("not a0, a0");
        return;
    case ND_LOGAND:
    case ND_LOGOR: {
        int c = ++count;
        snprintf(l1, sizeof l1, ".L.sc.%d", c);
        gen(n->lhs);
        emit("snez a0, a0");
        if (n->kind == ND_LOGAND) jump_if_zero(l1);
        else jump_if_nonzero(l1);
        gen(n->rhs);
        emit("snez a0, a0");
        fprintf(out, "%s:\n", l1);
        return;
    }
    case ND_COND: {
        int c = ++count;
        snprintf(l1, sizeof l1, ".L.else.%d", c);
        snprintf(l2, sizeof l2, ".L.end.%d", c);
        gen(n->cond);
        jump_if_zero(l1);
        gen(n->then);
        emit("j %s", l2);
        fprintf(out, "%s:\n", l1);
        gen(n->els);
        fprintf(out, "%s:\n", l2);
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
        gen_addr(n->lhs);
        push();
        load(n->lhs->ty);
        cast(n->lhs->ty, opt->kind == TY_PTR ? n->lhs->ty : opt);
        push();
        gen(n->rhs);
        emit("mv a1, a0");
        pop("a0");
        binop(n->val, opt->kind == TY_PTR ? ty_uint : opt);
        cast(opt->kind == TY_PTR ? n->lhs->ty : opt, n->lhs->ty);
        pop("t1");
        store(n->lhs->ty);
        return;
    }
    case ND_PREINC:
    case ND_POSTINC:
        gen_addr(n->lhs);
        push();
        load(n->ty);
        emit("mv t2, a0");
        emit("addi a0, a0, %ld", n->val);
        if (n->ty->kind == TY_BOOL) emit(n->val > 0 ? "li a0, 1" : "snez a0, a0");
        else cast(ty_int, n->ty);
        pop("t1");
        store(n->ty);
        if (n->kind == ND_POSTINC) emit("mv a0, t2");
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
        {
            int nparams = 0;
            for (Obj *p = fn->params; p; p = p->next_param) nparams++;
            fp_addr("a0", -32 + 4 * nparams);
        }
        emit("sw a0, 0(t1)");
        return;
    case ND_VA_ARG:
        gen_addr(n->lhs);
        emit("mv t1, a0");
        emit("lw a0, 0(t1)");
        emit("addi t2, a0, 4");
        emit("sw t2, 0(t1)");
        load(n->ty);
        return;
    case ND_EQ:
    case ND_NE:
    case ND_LT:
    case ND_LE:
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
        gen(n->cond);
        jump_if_zero(l1);
        gen_stmt(n->then);
        emit("j %s", l2);
        fprintf(out, "%s:\n", l1);
        if (n->els) gen_stmt(n->els);
        fprintf(out, "%s:\n", l2);
        return;
    case ND_WHILE:
        snprintf(l1, sizeof l1, ".L.%d", n->cont);
        snprintf(l2, sizeof l2, ".L.%d", n->brk);
        fprintf(out, "%s:\n", l1);
        gen(n->cond);
        jump_if_zero(l2);
        gen_stmt(n->then);
        emit("j %s", l1);
        fprintf(out, "%s:\n", l2);
        return;
    case ND_DO:
        c = ++count;
        snprintf(l1, sizeof l1, ".L.do.%d", c);
        fprintf(out, "%s:\n", l1);
        gen_stmt(n->then);
        fprintf(out, ".L.%d:\n", n->cont);
        gen(n->cond);
        jump_if_nonzero(l1);
        fprintf(out, ".L.%d:\n", n->brk);
        return;
    case ND_FOR:
        c = ++count;
        snprintf(l1, sizeof l1, ".L.for.%d", c);
        snprintf(l2, sizeof l2, ".L.%d", n->brk);
        for (Node *s = n->init; s; s = s->next) gen_stmt(s);
        fprintf(out, "%s:\n", l1);
        if (n->cond) {
            gen(n->cond);
            jump_if_zero(l2);
        }
        gen_stmt(n->then);
        fprintf(out, ".L.%d:\n", n->cont);
        if (n->inc) gen(n->inc);
        emit("j %s", l1);
        fprintf(out, "%s:\n", l2);
        return;
    case ND_SWITCH:
        gen(n->cond);
        for (Node *cs = n->cases; cs; cs = cs->next_case) {
            emit("li a1, %ld", (long)(int)cs->val);
            emit("bne a0, a1, 1f");
            emit("j .L.case.%d", cs->label);
            fprintf(out, "1:\n");
        }
        if (n->has_default) emit("j .L.case.%d", n->default_label);
        emit("j .L.%d", n->brk);
        gen_stmt(n->then);
        fprintf(out, ".L.%d:\n", n->brk);
        return;
    case ND_CASE:
        fprintf(out, ".L.case.%d:\n", n->label);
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
        fprintf(out, ".L.label.%s.%s:\n", fn->name, n->name);
        gen_stmt(n->lhs);
        return;
    case ND_ZERO: {
        int size = n->var->ty->size;
        fp_addr("t1", n->var->offset);
        if (size > 64) {
            c = ++count;
            emit("li a1, %d", size / 4);
            fprintf(out, ".L.zero.%d:\n", c);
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
    int k = 0;
    for (Obj *p = f->params; p; p = p->next_param, k++) {
        if (k >= 8) {
            p->offset = 4 * (k - 8);      /* where the caller put it */
            p->stack_param = 1;
        }
    }
    for (Obj *v = f->locals; v; v = v->next) {
        if (v->stack_param) continue;
        int al = v->ty->align < 4 ? 4 : v->ty->align;
        off = align_to(off + v->ty->size, al);
        v->offset = -off;
    }
    int frame = align_to(off - 8 - va, 16);
    if (!f->is_static) fprintf(out, "\t.globl %s\n", f->name);
    fprintf(out, "\t.text\n\t.balign 4\n\t.type %s, @function\n%s:\n", f->name, f->name);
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
    if (va)
        for (k = 0; k < 8; k++) emit("sw a%d, %d(fp)", k, -32 + 4 * k);
    k = 0;
    for (Obj *p = f->params; p && k < 8; p = p->next_param, k++) {
        fp_addr("t1", p->offset);
        int sz = p->ty->size;
        emit("%s a%d, 0(t1)", sz == 1 ? "sb" : sz == 2 ? "sh" : "sw", k);
    }
    depth = 0;
    gen_stmt(f->body);
    if (depth != 0) error("internal: stack depth %d at the end of %s", depth, f->name);
    /* main without return returns 0 */
    if (!strcmp(f->name, "main")) emit("li a0, 0");
    fprintf(out, ".L.return.%s:\n", f->name);
    emit("lw ra, %d(fp)", -va - 4);
    emit("mv t0, fp");
    emit("lw fp, %d(fp)", -va - 8);
    emit("mv sp, t0");
    emit("ret");
    fprintf(out, "\t.size %s, .-%s\n", f->name, f->name);
}

static void gen_data(Obj *v) {
    char *name = sym(v);
    int size = v->ty->size;
    int al = v->ty->align > v->align ? v->ty->align : v->align;
    if (!v->is_static) fprintf(out, "\t.globl %s\n", name);
    if (v->init) {
        fprintf(out, "\t.section %s\n", !strncmp(name, ".L.anon.", 8) ? ".rodata" : ".data");
        fprintf(out, "\t.balign %d\n\t.type %s, @object\n\t.size %s, %d\n%s:\n", al, name, name, size, name);
        for (int k = 0; k < size;) {
            Reloc *r = 0;
            for (Reloc *x = v->relocs; x; x = x->next)
                if (x->offset == k) r = x;
            if (r) {
                fprintf(out, "\t.word %s%+ld\n", r->label, r->addend);
                k += 4;
                continue;
            }
            fprintf(out, "\t.byte %d\n", v->init[k]);
            k++;
        }
        return;
    }
    fprintf(out, "\t.bss\n\t.balign %d\n\t.type %s, @object\n\t.size %s, %d\n%s:\n\t.zero %d\n", al, name, name,
            size, name, size ? size : 1);
}

void codegen(Obj *prog, FILE *o) {
    out = o;
    /* the list is newest first: emit in source order */
    int n = 0;
    for (Obj *v = prog; v; v = v->next) n++;
    Obj **all = malloc(sizeof(Obj *) * (n + 1));
    int k = n;
    for (Obj *v = prog; v; v = v->next) all[--k] = v;
    fprintf(out, "\t.option nopic\n");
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
