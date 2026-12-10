/* parse.c - rcc's parser: tokens to a typed syntax tree.
 *
 * Recursive descent over the C grammar. Every expression node gets its
 * type as it is built, and the implicit conversions of C (integer
 * promotion, the usual arithmetic conversions, conversion on assignment
 * and on passing an argument) are made explicit as ND_CAST nodes, so the
 * code generator never has to work out a conversion for itself. Pointer
 * arithmetic is scaled here as well.
 */
#include "rcc.h"

static int pos;
#define TOK (&toks[pos])

Obj *globals;
static Obj *cur_fn;
static Obj *locals;
static int label_count;
static int brk_label, cont_label;
static Node *cur_switch;

/* ------------------------------------------------------------- types */

static Type *new_type(int kind, int size, int align) {
    Type *t = xcalloc(1, sizeof(Type));
    t->kind = kind;
    t->size = size;
    t->align = align;
    t->complete = 1;
    return t;
}

Type *ty_void, *ty_bool, *ty_char, *ty_schar, *ty_uchar, *ty_short, *ty_ushort, *ty_int, *ty_uint, *ty_llong,
    *ty_ullong, *ty_float, *ty_double;

static Type *basic(int kind, int size, int is_unsigned) {
    Type *t = new_type(kind, size, size);
    t->is_unsigned = is_unsigned;
    return t;
}

static void init_types(void) {
    ty_void = basic(TY_VOID, 1, 0);
    ty_void->complete = 0;
    ty_bool = basic(TY_BOOL, 1, 1);
    ty_char = basic(TY_CHAR, 1, 1);      /* plain char is unsigned on RISC-V */
    ty_schar = basic(TY_CHAR, 1, 0);
    ty_uchar = basic(TY_CHAR, 1, 1);
    ty_short = basic(TY_SHORT, 2, 0);
    ty_ushort = basic(TY_SHORT, 2, 1);
    ty_int = basic(TY_INT, 4, 0);
    ty_uint = basic(TY_INT, 4, 1);
    ty_llong = basic(TY_LLONG, 8, 0);
    ty_ullong = basic(TY_LLONG, 8, 1);
    ty_float = basic(TY_FLOAT, 4, 0);
    ty_double = basic(TY_FLOAT, 8, 0);
}

Type *pointer_to(Type *base) {
    Type *t = new_type(TY_PTR, 4, 4);
    t->base = base;
    t->is_unsigned = 1;
    return t;
}

Type *array_of(Type *base, int len) {
    Type *t = new_type(TY_ARRAY, base->size * (len < 0 ? 0 : len), base->align);
    t->base = base;
    t->len = len;
    return t;
}

int is_integer(Type *t) {
    int k = t->kind;
    return k == TY_BOOL || k == TY_CHAR || k == TY_SHORT || k == TY_INT || k == TY_ENUM || k == TY_LLONG;
}
int is64(Type *t) { return t->kind == TY_LLONG; }
int is_pointerish(Type *t) { return t->kind == TY_PTR || t->kind == TY_ARRAY; }
int is_flonum(Type *t) { return t->kind == TY_FLOAT; }
int is_scalar(Type *t) { return is_integer(t) || is_flonum(t) || t->kind == TY_PTR; }
int is8(Type *t) { return (is_integer(t) || is_flonum(t)) && t->size == 8; }
static int is_arith(Type *t) { return is_integer(t) || is_flonum(t); }

/* ------------------------------------------------------------ helpers */

static int equal(Token *t, char *s) {
    return (t->kind == TK_PUNCT || t->kind == TK_KEYWORD || t->kind == TK_IDENT) &&
           (int)strlen(s) == t->len && !strncmp(t->text, s, t->len);
}
static int peek(char *s) { return equal(TOK, s); }
static int consume(char *s) {
    if (peek(s)) { pos++; return 1; }
    return 0;
}
static void expect(char *s) {
    if (!consume(s)) error_tok(TOK, "expected '%s'", s);
}
static char *ident_name(Token *t) {
    if (t->kind != TK_IDENT) error_tok(t, "expected an identifier");
    return strndup_(t->text, t->len);
}

static Node *new_node(int kind, Token *tok) {
    Node *n = xcalloc(1, sizeof(Node));
    n->kind = kind;
    n->tok = tok;
    return n;
}

static Node *new_num(long long v, Token *tok) {
    Node *n = new_node(ND_NUM, tok);
    n->val = v;
    n->ty = ty_int;
    return n;
}

static Node *new_unum(long long v, Token *tok) {
    Node *n = new_num(v, tok);
    n->ty = ty_uint;
    return n;
}

/* --------------------------------------------------------------- scopes */

typedef struct VarScope VarScope;
struct VarScope {
    VarScope *next;
    char *name;
    int depth;
    Obj *var;
    Type *type_def;
    Type *enum_ty;
    int enum_val;
};

typedef struct TagScope TagScope;
struct TagScope {
    TagScope *next;
    char *name;
    int depth;
    Type *ty;
};

static VarScope *vscope;
static TagScope *tscope;
static int depth;

static void enter_scope(void) { depth++; }
static void leave_scope(void) {
    depth--;
    while (vscope && vscope->depth > depth) vscope = vscope->next;
    while (tscope && tscope->depth > depth) tscope = tscope->next;
}

static VarScope *push_scope(char *name) {
    VarScope *s = xcalloc(1, sizeof(VarScope));
    s->name = name;
    s->depth = depth;
    s->next = vscope;
    vscope = s;
    return s;
}

static VarScope *find_var(Token *t) {
    for (VarScope *s = vscope; s; s = s->next)
        if ((int)strlen(s->name) == t->len && !strncmp(s->name, t->text, t->len)) return s;
    return 0;
}

static TagScope *find_tag(Token *t) {
    for (TagScope *s = tscope; s; s = s->next)
        if ((int)strlen(s->name) == t->len && !strncmp(s->name, t->text, t->len)) return s;
    return 0;
}

static Type *find_typedef(Token *t) {
    if (t->kind != TK_IDENT) return 0;
    VarScope *s = find_var(t);
    return s ? s->type_def : 0;
}

static Obj *new_var(char *name, Type *ty) {
    Obj *v = xcalloc(1, sizeof(Obj));
    v->name = name;
    v->ty = ty;
    push_scope(name)->var = v;
    return v;
}

static Obj *new_lvar(char *name, Type *ty) {
    Obj *v = new_var(name, ty);
    v->is_local = 1;
    v->next = locals;
    locals = v;
    return v;
}

static Obj *new_gvar(char *name, Type *ty) {
    Obj *v = new_var(name, ty);
    v->next = globals;
    globals = v;
    return v;
}

static Obj *new_anon_gvar(Type *ty) {
    Obj *v = xcalloc(1, sizeof(Obj));
    v->name = format(".L.anon.%d", label_count++);
    v->ty = ty;
    v->is_static = 1;
    v->is_def = 1;
    v->next = globals;
    globals = v;
    return v;
}

/* ------------------------------------------------------- declarations */

typedef struct {
    int is_typedef, is_static, is_extern;
} VarAttr;

static Type *declspec(VarAttr *attr);
static Type *declarator(Type *ty, Token **name);
static Type *abstract_declarator(Type *ty);
static Type *typename_(void);
static Node *assign(void);
static Node *expr(void);
static Node *conditional(void);
static Node *cast(void);
static long long const_expr(void);
static long long eval(Node *n, char **label);
static long long eval_addr(Node *n, char **label);
static Node *compound_stmt(void);
static Node *new_cast(Node *e, Type *ty);

static int is_typename(Token *t) {
    static char *kw[] = {"void", "char", "short", "int", "long", "signed", "unsigned", "_Bool",
                         "struct", "union", "enum", "typedef", "static", "extern", "const",
                         "volatile", "register", "auto", "inline", "restrict", "__restrict",
                         "__inline", "__inline__", "float", "double", 0};
    if (equal(t, "__attribute__")) return 1;
    if (equal(t, "typeof") || equal(t, "__typeof__") || equal(t, "__typeof")) return 1;
    if (t->kind == TK_KEYWORD) {
        for (int i = 0; kw[i]; i++)
            if (equal(t, kw[i])) return 1;
        return 0;
    }
    return find_typedef(t) != 0;
}

static int align_to(int n, int a) { return (n + a - 1) / a * a; }

/* GNU attributes: __attribute__((a, b(args), ...)). All are ignored except
 * aligned(n), whose largest n is left in pending_align for the declaration
 * that reads it, and packed, which is refused (it would change layouts). */
static int pending_align;

static void attributes(void) {
    while (peek("__attribute__")) {
        pos++;
        expect("(");
        expect("(");
        while (!consume(")")) {
            if (consume(",")) continue;
            Token *name = TOK;
            if (name->kind != TK_IDENT && name->kind != TK_KEYWORD) error_tok(name, "expected an attribute");
            pos++;
            if (equal(name, "packed") || equal(name, "__packed__")) error_tok(name, "packed is not supported");
            if ((equal(name, "aligned") || equal(name, "__aligned__")) && peek("(")) {
                pos++;
                int a = (int)const_expr();
                expect(")");
                if (a <= 0 || (a & (a - 1))) error_tok(name, "alignment must be a power of 2");
                if (a > pending_align) pending_align = a;
                continue;
            }
            if (consume("(")) {
                int d = 1;
                while (d) {
                    if (TOK->kind == TK_EOF) error_tok(name, "unbalanced attribute");
                    if (peek("(")) d++;
                    if (peek(")")) d--;
                    pos++;
                }
            }
        }
        expect(")");
    }
}

static Type *struct_decl(int is_union) {
    Token *tag = 0;
    attributes();
    if (TOK->kind == TK_IDENT) tag = &toks[pos++];
    if (tag && !peek("{")) {
        TagScope *s = find_tag(tag);
        if (s) return s->ty;
        Type *t = new_type(is_union ? TY_UNION : TY_STRUCT, 0, 1);
        t->complete = 0;
        TagScope *ts2 = xcalloc(1, sizeof(TagScope));
        ts2->name = ident_name(tag);
        ts2->depth = depth;
        ts2->ty = t;
        ts2->next = tscope;
        tscope = ts2;
        return t;
    }
    expect("{");
    Type *t = 0;
    if (tag) {
        /* complete a forward declaration made in this scope */
        TagScope *s = find_tag(tag);
        if (s && s->depth == depth && !s->ty->complete) t = s->ty;
    }
    if (!t) {
        t = new_type(is_union ? TY_UNION : TY_STRUCT, 0, 1);
        if (tag) {
            TagScope *ts2 = xcalloc(1, sizeof(TagScope));
            ts2->name = ident_name(tag);
            ts2->depth = depth;
            ts2->ty = t;
            ts2->next = tscope;
            tscope = ts2;
        }
    }
    Member head = {0}, *cur = &head;
    int offset = 0, align = 1, size = 0;
    while (!consume("}")) {
        VarAttr attr = {0};
        Type *base = declspec(&attr);
        int first = 1;
        if (consume(";")) {
            /* an anonymous struct or union member */
            if (base->kind != TY_STRUCT && base->kind != TY_UNION) error_tok(TOK, "declaration declares nothing");
            Member *m = xcalloc(1, sizeof(Member));
            m->name = 0;
            m->ty = base;
            int o = is_union ? 0 : align_to(offset, base->align);
            m->offset = o;
            if (!is_union) offset = o + base->size;
            if (base->size > size) size = base->size;
            if (base->align > align) align = base->align;
            cur = cur->next = m;
            continue;
        }
        while (!consume(";")) {
            if (!first && !consume(",")) error_tok(TOK, "expected ',' or ';'");
            first = 0;
            Token *name = 0;
            Type *mt = declarator(base, &name);
            if (peek(":")) error_tok(TOK, "bit-fields are not supported");
            if (mt->kind == TY_ARRAY && mt->len < 0) {
                mt = array_of(mt->base, 0);       /* flexible array member */
            }
            if (!mt->complete) error_tok(name, "member of incomplete type");
            Member *m = xcalloc(1, sizeof(Member));
            m->name = name ? ident_name(name) : 0;
            m->ty = mt;
            if (is_union) {
                m->offset = 0;
                if (mt->size > size) size = mt->size;
            } else {
                offset = align_to(offset, mt->align);
                m->offset = offset;
                offset += mt->size;
            }
            if (mt->align > align) align = mt->align;
            cur = cur->next = m;
        }
    }
    t->members = head.next;
    t->align = align;
    t->size = align_to(is_union ? size : offset, align);
    t->complete = 1;
    return t;
}

static Type *enum_decl(void) {
    Type *t = new_type(TY_ENUM, 4, 4);
    Token *tag = 0;
    if (TOK->kind == TK_IDENT) tag = &toks[pos++];
    if (tag && !peek("{")) {
        TagScope *s = find_tag(tag);
        if (!s) error_tok(tag, "unknown enum");
        return s->ty;
    }
    expect("{");
    int val = 0;
    while (!consume("}")) {
        Token *name = &toks[pos++];
        if (consume("=")) val = (int)const_expr();
        VarScope *s = push_scope(ident_name(name));
        s->enum_ty = t;
        s->enum_val = val++;
        if (!consume(",")) {
            expect("}");
            break;
        }
    }
    if (tag) {
        TagScope *ts2 = xcalloc(1, sizeof(TagScope));
        ts2->name = ident_name(tag);
        ts2->depth = depth;
        ts2->ty = t;
        ts2->next = tscope;
        tscope = ts2;
    }
    return t;
}

static Type *declspec(VarAttr *attr) {
    enum { VOID = 1 << 0, BOOL = 1 << 2, CHAR = 1 << 4, SHORT = 1 << 6, INT = 1 << 8,
           LONG = 1 << 10, OTHER = 1 << 12, SIGNED = 1 << 13, UNSIGNED = 1 << 14 };
    Type *ty = ty_int;
    int counter = 0;
    while (is_typename(TOK)) {
        Token *t = TOK;
        if (equal(t, "__attribute__")) {
            attributes();
            continue;
        }
        if (equal(t, "typedef") || equal(t, "static") || equal(t, "extern")) {
            if (!attr) error_tok(t, "storage class not allowed here");
            if (equal(t, "typedef")) attr->is_typedef = 1;
            else if (equal(t, "static")) attr->is_static = 1;
            else attr->is_extern = 1;
            pos++;
            continue;
        }
        if (equal(t, "const") || equal(t, "volatile") || equal(t, "register") || equal(t, "auto") ||
            equal(t, "inline") || equal(t, "restrict") || equal(t, "__restrict") ||
            equal(t, "__inline") || equal(t, "__inline__")) {
            pos++;
            continue;
        }
        if (equal(t, "float") || equal(t, "double")) {
            if (counter == LONG) error_tok(t, "long double is not supported");
            if (counter) error_tok(t, "invalid type");
            pos++;
            counter = OTHER;
            ty = equal(t, "float") ? ty_float : ty_double;
            continue;
        }
        if (equal(t, "typeof") || equal(t, "__typeof__") || equal(t, "__typeof")) {
            /* GNU C (and C23): the type of an expression, which is not
             * evaluated (its tree is dropped), or of a type name. */
            if (counter) break;
            pos++;
            expect("(");
            ty = is_typename(TOK) ? typename_() : expr()->ty;
            expect(")");
            counter += OTHER;
            continue;
        }
        Type *td = find_typedef(t);
        if (equal(t, "struct") || equal(t, "union") || equal(t, "enum") || td) {
            if (counter) break;
            pos++;
            if (equal(t, "struct")) ty = struct_decl(0);
            else if (equal(t, "union")) ty = struct_decl(1);
            else if (equal(t, "enum")) ty = enum_decl();
            else ty = td;
            counter += OTHER;
            continue;
        }
        if (equal(t, "void")) counter += VOID;
        else if (equal(t, "_Bool")) counter += BOOL;
        else if (equal(t, "char")) counter += CHAR;
        else if (equal(t, "short")) counter += SHORT;
        else if (equal(t, "int")) counter += INT;
        else if (equal(t, "long")) counter += LONG;
        else if (equal(t, "signed")) counter |= SIGNED;
        else if (equal(t, "unsigned")) counter |= UNSIGNED;
        pos++;
        switch (counter) {
        case VOID: ty = ty_void; break;
        case BOOL: ty = ty_bool; break;
        case CHAR: case UNSIGNED + CHAR: ty = ty_char; break;
        case SIGNED + CHAR: ty = ty_schar; break;
        case SHORT: case SHORT + INT: case SIGNED + SHORT: case SIGNED + SHORT + INT: ty = ty_short; break;
        case UNSIGNED + SHORT: case UNSIGNED + SHORT + INT: ty = ty_ushort; break;
        case INT: case SIGNED: case SIGNED + INT: case LONG: case LONG + INT: case SIGNED + LONG:
        case SIGNED + LONG + INT: ty = ty_int; break;
        case UNSIGNED: case UNSIGNED + INT: case UNSIGNED + LONG: case UNSIGNED + LONG + INT: ty = ty_uint; break;
        case LONG + LONG: case LONG + LONG + INT: case SIGNED + LONG + LONG: case SIGNED + LONG + LONG + INT:
            ty = ty_llong;
            break;
        case UNSIGNED + LONG + LONG: case UNSIGNED + LONG + LONG + INT: ty = ty_ullong; break;
        default: error_tok(t, "invalid type");
        }
    }
    if (counter == 0 && !(attr && (attr->is_typedef || attr->is_static || attr->is_extern)))
        error_tok(TOK, "expected a type");
    return ty;
}

static Type *func_params(Type *ret) {
    Type *f = new_type(TY_FUNC, 1, 1);
    f->ret = ret;
    f->params = xmalloc(sizeof(Type *) * 128);
    if (peek("void") && equal(&toks[pos + 1], ")")) {
        pos += 2;
        return f;
    }
    if (consume(")")) {
        f->old_style = 1;
        return f;
    }
    /* parameter names are remembered for a definition */
    for (;;) {
        if (consume("...")) {
            f->variadic = 1;
            expect(")");
            break;
        }
        VarAttr attr = {0};
        Type *t = declspec(&attr);
        Token *name = 0;
        t = declarator(t, &name);
        if (t->kind == TY_ARRAY) t = pointer_to(t->base);
        else if (t->kind == TY_FUNC) t = pointer_to(t);
        if (f->nparams >= 127) error_tok(TOK, "too many parameters");
        f->params[f->nparams] = t;
        /* stash the name in a parallel array kept on the type */
        f->params[64 + f->nparams] = (Type *)name;
        f->nparams++;
        if (f->nparams > 63) error_tok(TOK, "too many parameters");
        if (consume(")")) break;
        expect(",");
    }
    return f;
}

static Type *type_suffix(Type *ty) {
    if (consume("(")) return func_params(ty);
    if (consume("[")) {
        while (consume("static") || consume("const") || consume("restrict")) {}
        int len = -1;
        if (!peek("]")) len = (int)const_expr();
        expect("]");
        ty = type_suffix(ty);
        if (ty->kind == TY_FUNC) error_tok(TOK, "array of functions");
        return array_of(ty, len);
    }
    return ty;
}

static Type *declarator(Type *ty, Token **name) {
    while (consume("*")) {
        ty = pointer_to(ty);
        for (;;) {
            if (consume("const") || consume("volatile") || consume("restrict") || consume("__restrict")) continue;
            break;
        }
    }
    if (peek("(") && !is_typename(&toks[pos + 1]) && !equal(&toks[pos + 1], ")")) {
        /* a nested declarator: parse what follows it first */
        int start = pos + 1;
        int d = 0;
        Type dummy;
        (void)dummy;
        pos++;
        for (;; pos++) {
            if (peek("(")) d++;
            if (peek(")")) {
                if (d == 0) break;
                d--;
            }
            if (TOK->kind == TK_EOF) error_tok(TOK, "unbalanced parentheses");
        }
        pos++;
        ty = type_suffix(ty);
        int end = pos;
        pos = start;
        ty = declarator(ty, name);
        expect(")");
        pos = end;
        return ty;
    }
    *name = 0;
    attributes();
    if (TOK->kind == TK_IDENT && !peek("__attribute__")) *name = &toks[pos++];
    ty = type_suffix(ty);
    attributes();
    return ty;
}

static Type *abstract_declarator(Type *ty) {
    Token *name = 0;
    Type *t = declarator(ty, &name);
    if (name) error_tok(name, "a type name cannot have a name");
    return t;
}

static Type *typename_(void) {
    Type *ty = declspec(0);
    return abstract_declarator(ty);
}

/* --------------------------------------------------------- conversions */

static Type *promote(Type *t) {
    if (t->kind == TY_ENUM) return ty_int;
    if (is_integer(t) && t->size < 4) return ty_int;
    return t;
}

static Type *common_type(Type *a, Type *b) {
    if (is_flonum(a) || is_flonum(b)) {
        if ((is_flonum(a) && a->size == 8) || (is_flonum(b) && b->size == 8)) return ty_double;
        return ty_float;
    }
    a = promote(a);
    b = promote(b);
    if (is64(a) || is64(b)) {
        /* long long holds every unsigned int: unsigned only if a 64-bit one is */
        if ((is64(a) && a->is_unsigned) || (is64(b) && b->is_unsigned)) return ty_ullong;
        return ty_llong;
    }
    if (a->is_unsigned || b->is_unsigned) return ty_uint;
    return ty_int;
}

static Node *new_cast(Node *e, Type *ty) {
    if (e->ty == ty) return e;
    Node *n = new_node(ND_CAST, e->tok);
    n->lhs = e;
    n->ty = ty;
    return n;
}

static Type *decay(Type *t) {
    if (t->kind == TY_ARRAY) return pointer_to(t->base);
    if (t->kind == TY_FUNC) return pointer_to(t);
    return t;
}

static Node *new_binary(int kind, Node *l, Node *r, Token *tok) {
    Node *n = new_node(kind, tok);
    n->lhs = l;
    n->rhs = r;
    return n;
}

/* Arithmetic on two integers in their common type. */
static Node *arith(int kind, Node *l, Node *r, Token *tok) {
    int fl_ok = kind == ND_ADD || kind == ND_SUB || kind == ND_MUL || kind == ND_DIV;
    if (fl_ok ? !is_arith(l->ty) || !is_arith(r->ty) : !is_integer(l->ty) || !is_integer(r->ty))
        error_tok(tok, "invalid operands");
    Type *t = common_type(l->ty, r->ty);
    Node *n = new_binary(kind, new_cast(l, t), new_cast(r, t), tok);
    n->ty = t;
    return n;
}

static Node *new_add(Node *l, Node *r, Token *tok) {
    if (is_arith(l->ty) && is_arith(r->ty)) return arith(ND_ADD, l, r, tok);
    if (is_pointerish(r->ty) && is_integer(l->ty)) {
        Node *t = l;
        l = r;
        r = t;
    }
    if (!is_pointerish(l->ty) || !is_integer(r->ty)) error_tok(tok, "invalid operands to +");
    Type *pt = decay(l->ty);
    int sz = pt->base->kind == TY_VOID ? 1 : pt->base->size;
    Node *scaled = sz == 1 ? new_cast(r, promote(r->ty)) : arith(ND_MUL, r, new_num(sz, tok), tok);
    Node *n = new_binary(ND_ADD, l, scaled, tok);
    n->ty = pt;
    return n;
}

static Node *new_sub(Node *l, Node *r, Token *tok) {
    if (is_arith(l->ty) && is_arith(r->ty)) return arith(ND_SUB, l, r, tok);
    if (is_pointerish(l->ty) && is_integer(r->ty)) {
        Type *pt = decay(l->ty);
        int sz = pt->base->kind == TY_VOID ? 1 : pt->base->size;
        Node *scaled = sz == 1 ? new_cast(r, promote(r->ty)) : arith(ND_MUL, r, new_num(sz, tok), tok);
        Node *n = new_binary(ND_SUB, l, scaled, tok);
        n->ty = pt;
        return n;
    }
    if (is_pointerish(l->ty) && is_pointerish(r->ty)) {
        int sz = l->ty->base->kind == TY_VOID ? 1 : l->ty->base->size;
        Node *n = new_binary(ND_SUB, l, r, tok);
        n->ty = ty_int;
        if (sz == 1) return n;
        Node *d = new_binary(ND_DIV, n, new_num(sz, tok), tok);
        d->ty = ty_int;
        return d;
    }
    error_tok(tok, "invalid operands to -");
    return 0;
}

static Node *compare(int kind, Node *l, Node *r, Token *tok) {
    Node *n;
    if (is_arith(l->ty) && is_arith(r->ty)) {
        Type *t = common_type(l->ty, r->ty);
        n = new_binary(kind, new_cast(l, t), new_cast(r, t), tok);
    } else {
        if (!is_scalar(decay(l->ty)) || !is_scalar(decay(r->ty))) error_tok(tok, "invalid comparison");
        /* pointers compare as unsigned numbers */
        n = new_binary(kind, new_cast(l, ty_uint), new_cast(r, ty_uint), tok);
    }
    n->ty = ty_int;
    return n;
}

static Node *to_bool(Node *e) {
    if (!is_scalar(decay(e->ty))) error_tok(e->tok, "a scalar is required here");
    return e;
}

static void check_lvalue(Node *n) {
    if (n->kind == ND_VAR || n->kind == ND_DEREF || n->kind == ND_MEMBER) {
        if (n->ty->kind == TY_ARRAY) error_tok(n->tok, "cannot assign to an array");
        return;
    }
    error_tok(n->tok, "not an lvalue");
}

static Node *assign_conv(Node *rhs, Type *ty, Token *tok) {
    if (ty->kind == TY_STRUCT || ty->kind == TY_UNION) {
        if (rhs->ty != ty) error_tok(tok, "incompatible struct types");
        return rhs;
    }
    if (ty->kind == TY_VOID) error_tok(tok, "void value");
    if (!is_scalar(decay(rhs->ty))) error_tok(tok, "incompatible types in assignment");
    return new_cast(rhs, ty);
}

static Node *new_assign(Node *l, Node *r, Token *tok) {
    check_lvalue(l);
    Node *n = new_binary(ND_ASSIGN, l, assign_conv(r, l->ty, tok), tok);
    n->ty = l->ty;
    return n;
}

/* ---------------------------------------------------------- initializers */

typedef struct Init Init;
struct Init {
    Type *ty;
    Node *expr;
    Init **child;
    int nchild;
    int is_flex;         /* array of unknown length: grows */
};

static Init *new_init(Type *ty, int flex) {
    Init *i = xcalloc(1, sizeof(Init));
    i->ty = ty;
    if (ty->kind == TY_ARRAY) {
        if (flex && ty->len < 0) {
            i->is_flex = 1;
            i->nchild = 0;
            i->child = xcalloc(16, sizeof(Init *));
        } else {
            i->nchild = ty->len < 0 ? 0 : ty->len;
            i->child = xcalloc(i->nchild + 1, sizeof(Init *));
            for (int k = 0; k < i->nchild; k++) i->child[k] = new_init(ty->base, 0);
        }
    } else if (ty->kind == TY_STRUCT || ty->kind == TY_UNION) {
        int n = 0;
        for (Member *m = ty->members; m; m = m->next) n++;
        i->nchild = n;
        i->child = xcalloc(n + 1, sizeof(Init *));
        int k = 0;
        for (Member *m = ty->members; m; m = m->next) i->child[k++] = new_init(m->ty, 0);
    }
    return i;
}

static void grow(Init *in, int n) {
    /* make room for element n of an array of unknown length */
    if (n < in->nchild) return;
    int cap = 16;
    while (cap <= n) cap *= 2;
    Init **c = xcalloc(cap, sizeof(Init *));
    memcpy(c, in->child, sizeof(Init *) * in->nchild);
    for (int k = in->nchild; k <= n; k++) c[k] = new_init(in->ty->base, 0);
    in->child = c;
    in->nchild = n + 1;
}

static void initializer2(Init *in);

static int is_string_init(Init *in) {
    return in->ty->kind == TY_ARRAY && in->ty->base->kind == TY_CHAR && TOK->kind == TK_STR;
}

static void string_init(Init *in) {
    Token *t = &toks[pos++];
    int n = t->str_len + 1;
    if (in->is_flex) grow(in, n - 1);
    for (int k = 0; k < in->nchild && k < n; k++)
        in->child[k]->expr = new_num((unsigned char)t->str[k], t);
}

static int member_index(Type *ty, Token *name) {
    int k = 0;
    for (Member *m = ty->members; m; m = m->next, k++)
        if (m->name && (int)strlen(m->name) == name->len && !strncmp(m->name, name->text, name->len)) return k;
    error_tok(name, "no such member");
    return 0;
}

/* Elements of an array or members of a struct, with or without braces.
 * Without braces (brace elision) only as many as the object has. */
static void aggregate_init(Init *in, int braced) {
    int is_array = in->ty->kind == TY_ARRAY;
    int k = 0;
    for (;;) {
        if (braced && consume("}")) return;
        if (!braced && (peek("}") || (!in->is_flex && k >= in->nchild))) return;
        if (k > 0 || (braced && 0)) {
        }
        if (braced && (peek("[") || peek("."))) {
            if (consume("[")) {
                if (!is_array) error_tok(TOK, "array designator for a struct");
                k = (int)const_expr();
                expect("]");
            } else {
                pos++;
                if (is_array) error_tok(TOK, "member designator for an array");
                k = member_index(in->ty, TOK);
                pos++;
            }
            consume("=");
        }
        if (in->is_flex) grow(in, k);
        if (k < in->nchild) {
            initializer2(in->child[k]);
        } else {
            /* excess: parse and drop */
            Init *junk = new_init(is_array ? in->ty->base : ty_int, 0);
            initializer2(junk);
        }
        k++;
        if (in->ty->kind == TY_UNION && !braced) return;
        if (braced) {
            if (consume("}")) return;
            expect(",");
        } else {
            if (peek("}")) return;
            if (!in->is_flex && k >= in->nchild) return;
            if (!consume(",")) return;
            if (peek("}")) { return; }
        }
    }
}

static void initializer2(Init *in) {
    Type *ty = in->ty;
    if (ty->kind == TY_ARRAY) {
        if (is_string_init(in)) { string_init(in); return; }
        if (peek("{") && equal(&toks[pos + 1], "") ) {}
        if (consume("{")) {
            if (ty->base->kind == TY_CHAR && TOK->kind == TK_STR && equal(&toks[pos + 1], "}")) {
                string_init(in);
                expect("}");
                return;
            }
            aggregate_init(in, 1);
            return;
        }
        aggregate_init(in, 0);
        return;
    }
    if (ty->kind == TY_STRUCT || ty->kind == TY_UNION) {
        if (consume("{")) {
            aggregate_init(in, 1);
            return;
        }
        /* a struct may be initialized from an expression of its type */
        int save = pos;
        Node *e = assign();
        if (e->ty == ty) {
            in->expr = e;
            return;
        }
        pos = save;
        aggregate_init(in, 0);
        return;
    }
    if (consume("{")) {
        in->expr = assign_conv(assign(), ty, TOK);
        consume(",");
        expect("}");
        return;
    }
    in->expr = assign_conv(assign(), ty, TOK);
}

static Init *initializer(Type **ty) {
    Init *in = new_init(*ty, 1);
    initializer2(in);
    if (in->is_flex) {
        *ty = array_of((*ty)->base, in->nchild);
        in->ty = *ty;
    }
    return in;
}

/* Lower a local initializer to assignments. */
static Node *init_lvalue_node(Node *base, Type *ty, int offset, Token *tok) {
    /* *(ty *)((char *)&base + offset) */
    Node *addr = new_node(ND_ADDR, tok);
    addr->lhs = base;
    addr->ty = pointer_to(base->ty);
    Node *p = new_cast(addr, pointer_to(ty_char));
    Node *q = new_binary(ND_ADD, p, new_num(offset, tok), tok);
    q->ty = pointer_to(ty_char);
    Node *d = new_node(ND_DEREF, tok);
    d->lhs = new_cast(q, pointer_to(ty));
    d->ty = ty;
    return d;
}

static Node *lower_local(Init *in, Node *var, int offset, Node *list, Token *tok) {
    if (in->ty->kind == TY_ARRAY) {
        for (int k = 0; k < in->nchild; k++)
            list = lower_local(in->child[k], var, offset + k * in->ty->base->size, list, tok);
        return list;
    }
    if ((in->ty->kind == TY_STRUCT || in->ty->kind == TY_UNION) && !in->expr) {
        int k = 0;
        for (Member *m = in->ty->members; m; m = m->next, k++) {
            list = lower_local(in->child[k], var, offset + m->offset, list, tok);
            if (in->ty->kind == TY_UNION) break;
        }
        return list;
    }
    if (!in->expr) return list;
    Node *lv = init_lvalue_node(var, in->ty, offset, tok);
    Node *a = new_binary(ND_ASSIGN, lv, in->expr, tok);
    a->ty = in->ty;
    Node *s = new_node(ND_EXPR_STMT, tok);
    s->lhs = a;
    list->next = s;
    return s;
}

/* Write a global initializer into bytes and relocations. */
static void write_val(unsigned char *buf, int off, int size, long long v) {
    for (int k = 0; k < size; k++) buf[off + k] = (unsigned char)(v >> (8 * k));
}

static void lower_global(Init *in, Obj *var, int offset) {
    Type *ty = in->ty;
    if (ty->kind == TY_ARRAY) {
        for (int k = 0; k < in->nchild; k++) lower_global(in->child[k], var, offset + k * ty->base->size);
        return;
    }
    if (ty->kind == TY_STRUCT || ty->kind == TY_UNION) {
        if (in->expr) error_tok(in->expr->tok, "a global struct needs a constant initializer");
        int k = 0;
        for (Member *m = ty->members; m; m = m->next, k++) {
            lower_global(in->child[k], var, offset + m->offset);
            if (ty->kind == TY_UNION) break;
        }
        return;
    }
    if (!in->expr) return;
    char *label = 0;
    long long v = eval(in->expr, &label);
    if (label) {
        if (ty->size != 4) error_tok(in->expr->tok, "an address does not fit");
        Reloc *r = xcalloc(1, sizeof(Reloc));
        r->offset = offset;
        r->label = label;
        r->addend = v;
        r->next = var->relocs;
        var->relocs = r;
        return;
    }
    write_val(var->init, offset, ty->size, v);
}

/* ------------------------------------------------------------ statements */

static Node *declaration(Type *base, VarAttr *attr);
static Node *stmt(void);

/* asm("" : outputs : inputs : clobbers): GNU C's compiler barrier, with
 * an empty template. A compiler that does not optimise has nothing to
 * keep apart, so it emits nothing; the operands' expressions are
 * evaluated for their side effects, and a "+r" or "=r" operand keeps the
 * value it has (the empty template writes nothing into it). Assembly
 * that is not empty is refused: rcc has no inline assembler. */
static Node *asm_stmt(void) {
    Token *tok = TOK;
    pos++;
    while (consume("volatile") || consume("__volatile__") || consume("__volatile")) {}
    expect("(");
    if (TOK->kind != TK_STR) error_tok(TOK, "expected the assembly template, a string");
    int empty = 1;
    while (TOK->kind == TK_STR) {
        if (TOK->str_len) empty = 0;
        pos++;
    }
    if (!empty) error_tok(tok, "inline assembly is not supported (only an empty asm, a compiler barrier)");
    Node *blk = new_node(ND_BLOCK, tok);
    Node head = {0}, *cur = &head;
    for (int part = 0; part < 3 && consume(":"); part++) {
        if (peek(":") || peek(")")) continue;
        for (;;) {
            if (TOK->kind != TK_STR && !peek("[")) error_tok(TOK, "expected an operand");
            if (part < 2) {
                if (consume("[")) {                 /* [name] */
                    pos++;
                    expect("]");
                }
                if (TOK->kind != TK_STR) error_tok(TOK, "expected a constraint, a string");
                pos++;
                expect("(");
                Node *e = new_node(ND_EXPR_STMT, TOK);
                e->lhs = expr();
                if (part == 0) check_lvalue(e->lhs);
                cur = cur->next = e;
                expect(")");
            } else {
                pos++;                              /* a clobber */
            }
            if (!consume(",")) break;
        }
    }
    expect(")");
    expect(";");
    blk->body = head.next;
    return blk;
}

static Node *stmt(void) {
    Token *tok = TOK;
    if (consume("return")) {
        Node *n = new_node(ND_RETURN, tok);
        if (consume(";")) {
            if (cur_fn->ty->ret->kind != TY_VOID) error_tok(tok, "return without a value");
            return n;
        }
        Node *e = expr();
        expect(";");
        if (cur_fn->ty->ret->kind == TY_VOID) {
            if (e->ty->kind != TY_VOID) error_tok(tok, "return with a value in a void function");
            n->lhs = e;
            n->kind = ND_EXPR_STMT;
            Node *b = new_node(ND_BLOCK, tok);
            b->body = n;
            n->next = new_node(ND_RETURN, tok);
            return b;
        }
        n->lhs = assign_conv(e, cur_fn->ty->ret, tok);
        return n;
    }
    if (consume("if")) {
        Node *n = new_node(ND_IF, tok);
        expect("(");
        n->cond = to_bool(expr());
        expect(")");
        n->then = stmt();
        if (consume("else")) n->els = stmt();
        return n;
    }
    if (consume("switch")) {
        Node *n = new_node(ND_SWITCH, tok);
        expect("(");
        Node *c = expr();
        if (!is_integer(c->ty)) error_tok(tok, "switch on a non-integer");
        n->cond = new_cast(c, promote(c->ty));
        expect(")");
        Node *sw = cur_switch;
        int brk = brk_label;
        cur_switch = n;
        n->brk = brk_label = ++label_count;
        n->then = stmt();
        cur_switch = sw;
        brk_label = brk;
        return n;
    }
    if (consume("case")) {
        if (!cur_switch) error_tok(tok, "case outside a switch");
        Node *n = new_node(ND_CASE, tok);
        long long v = const_expr();
        if (!is64(cur_switch->cond->ty)) v = cur_switch->cond->ty->is_unsigned ? (long long)(unsigned)v : (long long)(int)v;
        for (Node *c = cur_switch->cases; c; c = c->next_case)
            if (c->val == v) error_tok(tok, "duplicate case value");
        expect(":");
        n->val = v;
        n->label = ++label_count;
        n->next_case = cur_switch->cases;
        cur_switch->cases = n;
        n->lhs = stmt();
        return n;
    }
    if (consume("default")) {
        if (!cur_switch) error_tok(tok, "default outside a switch");
        if (cur_switch->has_default) error_tok(tok, "two defaults");
        Node *n = new_node(ND_CASE, tok);
        expect(":");
        n->is_default = 1;
        n->label = ++label_count;
        cur_switch->has_default = 1;
        cur_switch->default_label = n->label;
        n->lhs = stmt();
        return n;
    }
    if (consume("for")) {
        Node *n = new_node(ND_FOR, tok);
        expect("(");
        enter_scope();
        int brk = brk_label, cont = cont_label;
        n->brk = brk_label = ++label_count;
        n->cont = cont_label = ++label_count;
        if (is_typename(TOK)) {
            VarAttr attr = {0};
            Type *base = declspec(&attr);
            n->init = declaration(base, &attr);
        } else if (!consume(";")) {
            Node *e = new_node(ND_EXPR_STMT, tok);
            e->lhs = expr();
            n->init = e;
            expect(";");
        }
        if (!peek(";")) n->cond = to_bool(expr());
        expect(";");
        if (!peek(")")) n->inc = expr();
        expect(")");
        n->then = stmt();
        leave_scope();
        brk_label = brk;
        cont_label = cont;
        return n;
    }
    if (consume("while")) {
        Node *n = new_node(ND_WHILE, tok);
        expect("(");
        n->cond = to_bool(expr());
        expect(")");
        int brk = brk_label, cont = cont_label;
        n->brk = brk_label = ++label_count;
        n->cont = cont_label = ++label_count;
        n->then = stmt();
        brk_label = brk;
        cont_label = cont;
        return n;
    }
    if (consume("do")) {
        Node *n = new_node(ND_DO, tok);
        int brk = brk_label, cont = cont_label;
        n->brk = brk_label = ++label_count;
        n->cont = cont_label = ++label_count;
        n->then = stmt();
        brk_label = brk;
        cont_label = cont;
        expect("while");
        expect("(");
        n->cond = to_bool(expr());
        expect(")");
        expect(";");
        return n;
    }
    if (consume("break")) {
        if (!brk_label) error_tok(tok, "break outside a loop or switch");
        Node *n = new_node(ND_BREAK, tok);
        n->brk = brk_label;
        expect(";");
        return n;
    }
    if (consume("continue")) {
        if (!cont_label) error_tok(tok, "continue outside a loop");
        Node *n = new_node(ND_CONTINUE, tok);
        n->cont = cont_label;
        expect(";");
        return n;
    }
    if (consume("goto")) {
        Node *n = new_node(ND_GOTO, tok);
        n->name = ident_name(TOK);
        pos++;
        expect(";");
        return n;
    }
    if (TOK->kind == TK_IDENT && equal(&toks[pos + 1], ":")) {
        Node *n = new_node(ND_LABEL, tok);
        n->name = ident_name(TOK);
        pos += 2;
        if (peek("}")) n->lhs = new_node(ND_NOP, tok);
        else n->lhs = stmt();
        return n;
    }
    if (peek("asm") || peek("__asm__") || peek("__asm")) return asm_stmt();
    if (peek("{")) return compound_stmt();
    if (consume(";")) return new_node(ND_NOP, tok);
    Node *n = new_node(ND_EXPR_STMT, tok);
    n->lhs = expr();
    expect(";");
    return n;
}

static Node *compound_stmt(void) {
    Token *tok = TOK;
    expect("{");
    Node *blk = new_node(ND_BLOCK, tok);
    Node head = {0}, *cur = &head;
    enter_scope();
    while (!consume("}")) {
        if (is_typename(TOK) && !equal(&toks[pos + 1], ":")) {
            VarAttr attr = {0};
            Type *base = declspec(&attr);
            if (attr.is_typedef) {
                int first = 1;
                while (!consume(";")) {
                    if (!first && !consume(",")) error_tok(TOK, "expected ',' or ';'");
                    first = 0;
                    Token *name = 0;
                    Type *t = declarator(base, &name);
                    if (!name) error_tok(TOK, "typedef needs a name");
                    push_scope(ident_name(name))->type_def = t;
                }
                continue;
            }
            cur->next = declaration(base, &attr);
            while (cur->next) cur = cur->next;
            continue;
        }
        cur->next = stmt();
        while (cur->next) cur = cur->next;
    }
    leave_scope();
    blk->body = head.next;
    return blk;
}

static int static_count;

/* Local declarations; returns a block of the initializations. */
static Node *declaration(Type *base, VarAttr *attr) {
    Node head = {0}, *cur = &head;
    int first = 1;
    while (!consume(";")) {
        if (!first && !consume(",")) error_tok(TOK, "expected ',' or ';'");
        first = 0;
        Token *name = 0;
        Type *ty = declarator(base, &name);
        if (!name) error_tok(TOK, "a variable needs a name");
        if (ty->kind == TY_VOID) error_tok(name, "variable of type void");
        if (ty->kind == TY_FUNC || attr->is_extern) {
            /* a function or extern declared inside a function */
            VarScope *g = 0;
            for (VarScope *s = vscope; s; s = s->next)
                if (s->depth == 0 && (int)strlen(s->name) == name->len && !strncmp(s->name, name->text, name->len))
                    g = s;
            if (g && g->var) {
                push_scope(g->var->name)->var = g->var;
            } else {
                int d = depth;
                Obj *v = xcalloc(1, sizeof(Obj));
                v->name = ident_name(name);
                v->ty = ty;
                v->is_func = ty->kind == TY_FUNC;
                v->is_extern = 1;
                v->next = globals;
                globals = v;
                (void)d;
                push_scope(v->name)->var = v;
            }
            continue;
        }
        if (attr->is_static) {
            Obj *v = xcalloc(1, sizeof(Obj));
            v->name = ident_name(name);
            v->asm_name = format(".L.static.%s.%d", v->name, static_count++);
            v->is_static = 1;
            v->is_def = 1;
            push_scope(v->name)->var = v;
            if (consume("=")) {
                Init *in = initializer(&ty);
                v->ty = ty;
                v->init = xcalloc(1, ty->size + 1);
                lower_global(in, v, 0);
            } else {
                v->ty = ty;
            }
            if (ty->size < 0 || (ty->kind == TY_ARRAY && ty->len < 0)) error_tok(name, "unknown size");
            v->next = globals;
            globals = v;
            continue;
        }
        Obj *v = new_lvar(ident_name(name), ty);
        if (consume("=")) {
            Token *tok = TOK;
            Init *in = initializer(&ty);
            v->ty = ty;
            Node *var = new_node(ND_VAR, tok);
            var->var = v;
            var->ty = ty;
            if (ty->kind == TY_ARRAY || ((ty->kind == TY_STRUCT || ty->kind == TY_UNION) && !in->expr)) {
                Node *z = new_node(ND_ZERO, tok);
                z->var = v;
                cur = cur->next = z;
            }
            Node *last = lower_local(in, var, 0, cur, tok);
            cur = last;
        }
        if (!v->ty->complete || (v->ty->kind == TY_ARRAY && v->ty->len < 0))
            error_tok(name, "variable of incomplete type");
    }
    return head.next;
}

/* ----------------------------------------------------------- expressions */

static Node *expr(void) {
    Node *n = assign();
    Token *tok = TOK;
    if (consume(",")) {
        Node *r = expr();
        Node *c = new_binary(ND_COMMA, n, r, tok);
        c->ty = r->ty;
        return c;
    }
    return n;
}

static int opassign_kind(Token *t) {
    static char *ops[] = {"+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", 0};
    static int kinds[] = {ND_ADD, ND_SUB, ND_MUL, ND_DIV, ND_MOD, ND_AND, ND_OR, ND_XOR, ND_SHL, ND_SHR};
    for (int i = 0; ops[i]; i++)
        if (equal(t, ops[i])) return kinds[i];
    return -1;
}

static Node *assign(void) {
    Node *n = conditional();
    Token *tok = TOK;
    if (consume("=")) return new_assign(n, assign(), tok);
    int k = opassign_kind(tok);
    if (k >= 0) {
        pos++;
        check_lvalue(n);
        Node *r = assign();
        Node *a = new_binary(ND_OPASSIGN, n, r, tok);
        a->val = k;
        a->ty = n->ty;
        if (n->ty->kind == TY_PTR) {
            if (k != ND_ADD && k != ND_SUB) error_tok(tok, "invalid operator on a pointer");
            if (!is_integer(r->ty)) error_tok(tok, "pointer += needs an integer");
            int sz = n->ty->base->kind == TY_VOID ? 1 : n->ty->base->size;
            a->rhs = sz == 1 ? new_cast(r, promote(r->ty)) : arith(ND_MUL, r, new_num(sz, tok), tok);
            a->functy = n->ty;
        } else {
            int fl_ok = k == ND_ADD || k == ND_SUB || k == ND_MUL || k == ND_DIV;
            if (fl_ok ? !is_arith(n->ty) || !is_arith(r->ty) : !is_integer(n->ty) || !is_integer(r->ty))
                error_tok(tok, "invalid operands");
            if (k == ND_SHL || k == ND_SHR) {
                a->functy = promote(n->ty);
                a->rhs = new_cast(r, promote(r->ty));
            } else {
                a->functy = common_type(n->ty, r->ty);
                a->rhs = new_cast(r, a->functy);
            }
        }
        return a;
    }
    return n;
}

static Node *logor(void);

static Node *conditional(void) {
    Node *c = logor();
    Token *tok = TOK;
    if (!consume("?")) return c;
    Node *a = expr();
    expect(":");
    Node *b = conditional();
    Node *n = new_node(ND_COND, tok);
    n->cond = to_bool(c);
    Type *ta = decay(a->ty), *tb2 = decay(b->ty);
    if (is_arith(ta) && is_arith(tb2)) {
        Type *t = common_type(ta, tb2);
        a = new_cast(a, t);
        b = new_cast(b, t);
        n->ty = t;
    } else if (ta->kind == TY_VOID || tb2->kind == TY_VOID) {
        n->ty = ty_void;
    } else if (ta->kind == TY_PTR && tb2->kind == TY_PTR) {
        n->ty = ta->base->kind == TY_VOID ? tb2 : ta;
    } else if (ta->kind == TY_PTR && is_integer(tb2)) {
        n->ty = ta;
        b = new_cast(b, ta);
    } else if (tb2->kind == TY_PTR && is_integer(ta)) {
        n->ty = tb2;
        a = new_cast(a, tb2);
    } else if (ta == tb2) {
        n->ty = ta;
    } else {
        error_tok(tok, "incompatible operands of ?:");
    }
    n->then = a;
    n->els = b;
    return n;
}

static Node *logand(void);
static Node *bitor_(void);
static Node *bitxor(void);
static Node *bitand_(void);
static Node *equality(void);
static Node *relational(void);
static Node *shift(void);
static Node *additive(void);
static Node *multiplicative(void);
static Node *unary(void);
static Node *postfix(void);
static Node *primary(void);

static Node *logor(void) {
    Node *n = logand();
    for (;;) {
        Token *tok = TOK;
        if (!consume("||")) return n;
        n = new_binary(ND_LOGOR, to_bool(n), to_bool(logand()), tok);
        n->ty = ty_int;
    }
}

static Node *logand(void) {
    Node *n = bitor_();
    for (;;) {
        Token *tok = TOK;
        if (!consume("&&")) return n;
        n = new_binary(ND_LOGAND, to_bool(n), to_bool(bitor_()), tok);
        n->ty = ty_int;
    }
}

static Node *bitor_(void) {
    Node *n = bitxor();
    for (;;) {
        Token *tok = TOK;
        if (!consume("|")) return n;
        n = arith(ND_OR, n, bitxor(), tok);
    }
}

static Node *bitxor(void) {
    Node *n = bitand_();
    for (;;) {
        Token *tok = TOK;
        if (!consume("^")) return n;
        n = arith(ND_XOR, n, bitand_(), tok);
    }
}

static Node *bitand_(void) {
    Node *n = equality();
    for (;;) {
        Token *tok = TOK;
        if (!consume("&")) return n;
        n = arith(ND_AND, n, equality(), tok);
    }
}

static Node *equality(void) {
    Node *n = relational();
    for (;;) {
        Token *tok = TOK;
        if (consume("==")) n = compare(ND_EQ, n, relational(), tok);
        else if (consume("!=")) n = compare(ND_NE, n, relational(), tok);
        else return n;
    }
}

static Node *relational(void) {
    Node *n = shift();
    for (;;) {
        Token *tok = TOK;
        if (consume("<")) n = compare(ND_LT, n, shift(), tok);
        else if (consume("<=")) n = compare(ND_LE, n, shift(), tok);
        else if (consume(">")) n = compare(ND_LT, shift(), n, tok);
        else if (consume(">=")) n = compare(ND_LE, shift(), n, tok);
        else return n;
    }
}

static Node *shift_op(int kind, Node *l, Node *r, Token *tok) {
    if (!is_integer(l->ty) || !is_integer(r->ty)) error_tok(tok, "invalid operands to a shift");
    Type *t = promote(l->ty);
    Node *n = new_binary(kind, new_cast(l, t), new_cast(r, promote(r->ty)), tok);
    n->ty = t;
    return n;
}

static Node *shift(void) {
    Node *n = additive();
    for (;;) {
        Token *tok = TOK;
        if (consume("<<")) n = shift_op(ND_SHL, n, additive(), tok);
        else if (consume(">>")) n = shift_op(ND_SHR, n, additive(), tok);
        else return n;
    }
}

static Node *additive(void) {
    Node *n = multiplicative();
    for (;;) {
        Token *tok = TOK;
        if (consume("+")) n = new_add(n, multiplicative(), tok);
        else if (consume("-")) n = new_sub(n, multiplicative(), tok);
        else return n;
    }
}

static Node *multiplicative(void) {
    Node *n = cast();
    for (;;) {
        Token *tok = TOK;
        if (consume("*")) n = arith(ND_MUL, n, cast(), tok);
        else if (consume("/")) n = arith(ND_DIV, n, cast(), tok);
        else if (consume("%")) n = arith(ND_MOD, n, cast(), tok);
        else return n;
    }
}

static Node *cast(void) {
    Token *tok = TOK;
    if (peek("(") && is_typename(&toks[pos + 1])) {
        int save = pos;
        pos++;
        Type *ty = typename_();
        expect(")");
        if (peek("{")) {
            /* a compound literal: an unnamed local */
            pos = save;
            return unary();
        }
        Node *e = cast();
        if (ty->kind == TY_VOID) {
            Node *n = new_node(ND_CAST, tok);
            n->lhs = e;
            n->ty = ty_void;
            return n;
        }
        if (!is_scalar(ty)) error_tok(tok, "cast to a non-scalar type");
        if (!is_scalar(decay(e->ty))) error_tok(tok, "cast of a non-scalar value");
        Node *n = new_node(ND_CAST, tok);
        n->lhs = e;
        n->ty = ty;
        return n;
    }
    return unary();
}

static Node *new_deref(Node *e, Token *tok) {
    Type *t = decay(e->ty);
    if (t->kind != TY_PTR) error_tok(tok, "dereference of a non-pointer");
    if (t->base->kind == TY_FUNC) return e;      /* *f is f */
    if (t->base->kind == TY_VOID) error_tok(tok, "dereference of void *");
    Node *n = new_node(ND_DEREF, tok);
    n->lhs = e;
    n->ty = t->base;
    return n;
}

static Node *incdec(Node *e, int delta, int post, Token *tok) {
    check_lvalue(e);
    if (!is_scalar(e->ty)) error_tok(tok, "++/-- of a non-scalar");
    Node *n = new_node(post ? ND_POSTINC : ND_PREINC, tok);
    n->lhs = e;
    n->ty = e->ty;
    n->val = delta;
    if (e->ty->kind == TY_PTR) n->val = delta * (e->ty->base->kind == TY_VOID ? 1 : e->ty->base->size);
    return n;
}

static Node *unary(void) {
    Token *tok = TOK;
    if (consume("+")) {
        Node *e = cast();
        if (!is_arith(e->ty)) error_tok(tok, "unary + of a non-number");
        return new_cast(e, promote(e->ty));
    }
    if (consume("-")) {
        Node *e = cast();
        if (!is_arith(e->ty)) error_tok(tok, "unary - of a non-number");
        Node *n = new_node(ND_NEG, tok);
        n->ty = promote(e->ty);
        n->lhs = new_cast(e, n->ty);
        return n;
    }
    if (consume("!")) {
        Node *n = new_node(ND_NOT, tok);
        n->lhs = to_bool(cast());
        n->ty = ty_int;
        return n;
    }
    if (consume("~")) {
        Node *e = cast();
        if (!is_integer(e->ty)) error_tok(tok, "~ of a non-integer");
        Node *n = new_node(ND_BITNOT, tok);
        n->ty = promote(e->ty);
        n->lhs = new_cast(e, n->ty);
        return n;
    }
    if (consume("&")) {
        Node *e = cast();
        if (e->kind == ND_FUNCREF) {
            return e;
        }
        if (e->kind != ND_VAR && e->kind != ND_DEREF && e->kind != ND_MEMBER &&
            !(e->kind == ND_STMTEXPR && e->lhs))
            error_tok(tok, "& of a non-lvalue");
        Node *n = new_node(ND_ADDR, tok);
        n->lhs = e;
        n->ty = pointer_to(e->ty);
        return n;
    }
    if (consume("*")) return new_deref(cast(), tok);
    if (consume("++")) return incdec(unary(), 1, 0, tok);
    if (consume("--")) return incdec(unary(), -1, 0, tok);
    if (consume("sizeof")) {
        if (peek("(") && is_typename(&toks[pos + 1])) {
            pos++;
            Type *t = typename_();
            expect(")");
            if (!t->complete || (t->kind == TY_ARRAY && t->len < 0)) error_tok(tok, "sizeof of an incomplete type");
            return new_unum(t->size, tok);
        }
        Node *e = unary();
        if (e->ty->kind == TY_FUNC) error_tok(tok, "sizeof of a function");
        return new_unum(e->ty->size, tok);
    }
    return postfix();
}

static Member *find_member(Type *ty, Token *name, int *offset) {
    for (Member *m = ty->members; m; m = m->next) {
        if (!m->name) {
            int o = 0;
            Member *inner = find_member(m->ty, name, &o);
            if (inner) {
                *offset += m->offset + o;
                return inner;
            }
            continue;
        }
        if ((int)strlen(m->name) == name->len && !strncmp(m->name, name->text, name->len)) {
            *offset += m->offset;
            return m;
        }
    }
    return 0;
}

static Node *member_ref(Node *e, Token *name, Token *tok) {
    if (e->ty->kind != TY_STRUCT && e->ty->kind != TY_UNION) error_tok(tok, "member of a non-struct");
    if (!e->ty->complete) error_tok(tok, "member of an incomplete struct");
    int off = 0;
    Member *m = find_member(e->ty, name, &off);
    if (!m) error_tok(name, "no such member");
    Member *mm = xcalloc(1, sizeof(Member));
    *mm = *m;
    mm->offset = off;
    Node *n = new_node(ND_MEMBER, tok);
    n->lhs = e;
    n->member = mm;
    n->ty = m->ty;
    return n;
}

int is_setjmp(char *name) {
    return !strcmp(name, "setjmp") || !strcmp(name, "_setjmp") || !strcmp(name, "sigsetjmp") ||
           !strcmp(name, "__sigsetjmp");
}

static Node *funcall(Node *fn, Token *tok) {
    Type *ft = fn->ty;
    if (ft->kind == TY_PTR && ft->base->kind == TY_FUNC) ft = ft->base;
    if (ft->kind != TY_FUNC) error_tok(tok, "call of a non-function");
    Node *n = new_node(ND_CALL, tok);
    n->lhs = fn;
    n->functy = ft;
    if (fn->kind == ND_FUNCREF && is_setjmp(fn->name) && cur_fn) cur_fn->calls_setjmp = 1;
    n->ty = ft->ret;
    if (ft->ret->kind == TY_STRUCT || ft->ret->kind == TY_UNION)
        error_tok(tok, "returning a struct by value is not supported");
    Node head = {0}, *cur = &head;
    int k = 0;
    while (!consume(")")) {
        if (k) expect(",");
        Node *a = assign();
        if (a->ty->kind == TY_STRUCT || a->ty->kind == TY_UNION)
            error_tok(a->tok, "passing a struct by value is not supported");
        if (k < ft->nparams) a = assign_conv(a, ft->params[k], a->tok);
        else if (!ft->variadic && !ft->old_style) error_tok(a->tok, "too many arguments");
        else a = new_cast(a, is_flonum(a->ty) ? ty_double : promote(decay(a->ty)));
        cur = cur->next = a;
        k++;
    }
    if (k < ft->nparams) error_tok(tok, "too few arguments");
    n->args = head.next;
    n->nargs = k;
    return n;
}

static Node *postfix(void) {
    Token *tok = TOK;
    if (peek("(") && is_typename(&toks[pos + 1])) {
        /* compound literal */
        pos++;
        Type *ty = typename_();
        expect(")");
        Obj *v = new_lvar(format(".L.lit.%d", label_count++), ty);
        Init *in = initializer(&ty);
        v->ty = ty;
        Node *var = new_node(ND_VAR, tok);
        var->var = v;
        var->ty = ty;
        Node head = {0}, *cur = &head;
        Node *z = new_node(ND_ZERO, tok);
        z->var = v;
        cur = cur->next = z;
        lower_local(in, var, 0, cur, tok);
        /* ({ zero; inits; var }) */
        Node *blk = new_node(ND_STMTEXPR, tok);
        blk->body = head.next;
        blk->lhs = var;
        blk->ty = ty;
        Node *n = blk;
        /* fall into the postfix loop with this as the operand */
        for (;;) {
            Token *t = TOK;
            if (consume(".")) { n = member_ref(n, TOK, t); pos++; continue; }
            if (consume("[")) {
                Node *idx = expr();
                expect("]");
                n = new_deref(new_add(n, idx, t), t);
                continue;
            }
            return n;
        }
    }
    Node *n = primary();
    for (;;) {
        Token *t = TOK;
        if (consume("(")) { n = funcall(n, t); continue; }
        if (consume("[")) {
            Node *idx = expr();
            expect("]");
            n = new_deref(new_add(n, idx, t), t);
            continue;
        }
        if (consume(".")) {
            n = member_ref(n, TOK, t);
            pos++;
            continue;
        }
        if (consume("->")) {
            n = member_ref(new_deref(n, t), TOK, t);
            pos++;
            continue;
        }
        if (consume("++")) { n = incdec(n, 1, 1, t); continue; }
        if (consume("--")) { n = incdec(n, -1, 1, t); continue; }
        return n;
    }
}

static Node *primary(void) {
    Token *tok = TOK;
    if (consume("(")) {
        if (peek("{")) {
            /* GNU statement expression */
            Node *body = compound_stmt();
            expect(")");
            Node *n = new_node(ND_STMTEXPR, tok);
            n->body = body->body;
            /* the value is that of the last expression statement */
            Node *last = n->body;
            while (last && last->next) last = last->next;
            if (!last || last->kind != ND_EXPR_STMT) {
                n->ty = ty_void;
            } else {
                n->ty = last->lhs->ty;
            }
            return n;
        }
        Node *n = expr();
        expect(")");
        return n;
    }
    if (tok->kind == TK_NUM) {
        pos++;
        Node *n = new_num(tok->val, tok);
        if (tok->is_unsigned & 4) n->ty = ty_float;
        else if (tok->is_unsigned & 8) n->ty = ty_double;
        else if (tok->is_unsigned & 2) n->ty = (tok->is_unsigned & 1) ? ty_ullong : ty_llong;
        else if (tok->is_unsigned & 1) n->ty = ty_uint;
        return n;
    }
    if (tok->kind == TK_CHAR) {
        pos++;
        return new_num(tok->val, tok);
    }
    if (tok->kind == TK_STR) {
        pos++;
        Type *ty = array_of(ty_char, tok->str_len + 1);
        Obj *v = new_anon_gvar(ty);
        v->init = xcalloc(1, tok->str_len + 2);
        memcpy(v->init, tok->str, tok->str_len);
        Node *n = new_node(ND_VAR, tok);
        n->var = v;
        n->ty = ty;
        return n;
    }
    if (equal(tok, "__builtin_huge_val") || equal(tok, "__builtin_inff") || equal(tok, "__builtin_nanf") ||
        equal(tok, "__builtin_inf") || equal(tok, "__builtin_nan")) {
        pos++;
        expect("(");
        if (!peek(")")) assign();          /* nan's string: only "" is meant */
        expect(")");
        Node *n = new_num(0, tok);
        if (equal(tok, "__builtin_inff")) { n->ty = ty_float; n->val = 0x7f800000; }
        else if (equal(tok, "__builtin_nanf")) { n->ty = ty_float; n->val = 0x7fc00000; }
        else if (equal(tok, "__builtin_nan")) { n->ty = ty_double; n->val = 0x7ff8000000000000LL; }
        else { n->ty = ty_double; n->val = 0x7ff0000000000000LL; }
        return n;
    }
    if (equal(tok, "__builtin_isnan") || equal(tok, "__builtin_isinf") || equal(tok, "__builtin_isfinite")) {
        /* these evaluate their argument more than once */
        pos++;
        expect("(");
        int save = pos;
        Node *x = assign();
        if (!is_flonum(x->ty)) error_tok(tok, "%.*s of a non-floating value", tok->len, tok->text);
        expect(")");
        int end = pos;
        if (equal(tok, "__builtin_isnan")) {
            pos = save;
            Node *y = assign();
            pos = end;
            return compare(ND_NE, x, y, tok);
        }
        if (equal(tok, "__builtin_isfinite")) {
            /* x - x is 0 for a finite x, NaN otherwise */
            pos = save;
            Node *y = assign();
            pos = end;
            return compare(ND_EQ, new_sub(x, y, tok), new_num(0, tok), tok);
        }
        Node *inf = new_num(0x7ff0000000000000LL, tok);
        inf->ty = ty_double;
        pos = save;
        Node *y = assign();
        pos = end;
        Node *ninf = new_node(ND_NEG, tok);
        ninf->lhs = inf;
        ninf->ty = ty_double;
        Node *n = new_binary(ND_LOGOR, compare(ND_EQ, x, inf, tok), compare(ND_EQ, y, ninf, tok), tok);
        n->ty = ty_int;
        return n;
    }
    if (equal(tok, "__builtin_va_start")) {
        pos++;
        expect("(");
        Node *ap = assign();
        if (consume(",")) assign();      /* gcc's form names the last parameter */
        expect(")");
        if (!cur_fn->ty->variadic) error_tok(tok, "va_start in a function without ...");
        Node *n = new_node(ND_VA_START, tok);
        n->lhs = ap;
        n->ty = ty_void;
        return n;
    }
    if (equal(tok, "__builtin_va_arg")) {
        pos++;
        expect("(");
        Node *ap = assign();
        expect(",");
        Type *t = typename_();
        expect(")");
        if (!is_scalar(t)) error_tok(tok, "va_arg of a non-scalar type is not supported");
        Node *n = new_node(ND_VA_ARG, tok);
        n->lhs = ap;
        n->ty = t;
        return n;
    }
    if (tok->kind == TK_IDENT) {
        pos++;
        VarScope *s = find_var(tok);
        if (!s || (!s->var && !s->enum_ty)) {
            error_tok(tok, "undeclared identifier");
        }
        if (s->enum_ty) return new_num(s->enum_val, tok);
        if (s->var->is_func) {
            Node *n = new_node(ND_FUNCREF, tok);
            n->name = s->var->name;
            n->var = s->var;
            n->ty = s->var->ty;
            return n;
        }
        Node *n = new_node(ND_VAR, tok);
        n->var = s->var;
        n->ty = s->var->ty;
        return n;
    }
    error_tok(tok, "expected an expression");
    return 0;
}

/* --------------------------------------------------- constant expressions */

/* The address of a global object, as label + offset. */
static long long eval_addr(Node *n, char **label) {
    if (n->kind == ND_VAR && !n->var->is_local) {
        if (!label) error_tok(n->tok, "an address is not an integer constant");
        *label = n->var->asm_name ? n->var->asm_name : n->var->name;
        return 0;
    }
    if (n->kind == ND_DEREF) return eval(n->lhs, label);
    if (n->kind == ND_MEMBER) return eval_addr(n->lhs, label) + n->member->offset;
    if (n->kind == ND_FUNCREF) {
        if (!label) error_tok(n->tok, "an address is not an integer constant");
        *label = n->name;
        return 0;
    }
    error_tok(n->tok, "not a constant address");
    return 0;
}

/* Constant expressions. Values are kept as long long and wrapped to the
 * type of every node (normalize), so that the result is the same whether
 * rcc runs on a 64-bit host or on the 32-bit machine. */
static long long normalize(Type *t, long long v) {
    if (!t || t->kind == TY_LLONG || !is_integer(t)) return v;
    if (t->kind == TY_BOOL) return v != 0;
    if (t->size == 1) return t->is_unsigned ? (long long)(unsigned char)v : (long long)(signed char)v;
    if (t->size == 2) return t->is_unsigned ? (long long)(unsigned short)v : (long long)(short)v;
    return t->is_unsigned ? (long long)(unsigned)v : (long long)(int)v;
}

static long long eval2(Node *n, char **label);

/* Floating constants are folded in double, and in float where the type is
 * float (a float operation done in double and then rounded gives the
 * float result exactly: a double has more than twice a float's bits). */
static double bits_to_double(Type *t, long long bits) {
    if (t->size == 4) {
        unsigned b = (unsigned)bits;
        float f;
        memcpy(&f, &b, 4);
        return f;
    }
    unsigned long long b = (unsigned long long)bits;
    double d;
    memcpy(&d, &b, 8);
    return d;
}

static long long double_to_bits(Type *t, double d) {
    if (t->size == 4) {
        float f = (float)d;
        unsigned b;
        memcpy(&b, &f, 4);
        return b;
    }
    unsigned long long b;
    memcpy(&b, &d, 8);
    return (long long)b;
}

static double eval_double(Node *n) {
    double a, b, r;
    switch (n->kind) {
    case ND_NUM: return bits_to_double(n->ty, n->val);
    case ND_CAST:
        if (is_flonum(n->lhs->ty)) {
            r = eval_double(n->lhs);
        } else {
            long long v = eval(n->lhs, 0);
            if (n->lhs->ty->is_unsigned && is64(n->lhs->ty)) r = (double)(unsigned long long)v;
            else r = (double)v;
        }
        return n->ty->size == 4 ? (float)r : r;
    case ND_ADD: case ND_SUB: case ND_MUL: case ND_DIV:
        a = eval_double(n->lhs);
        b = eval_double(n->rhs);
        r = n->kind == ND_ADD ? a + b : n->kind == ND_SUB ? a - b : n->kind == ND_MUL ? a * b : a / b;
        return n->ty->size == 4 ? (float)r : r;
    case ND_NEG: return -eval_double(n->lhs);
    case ND_COND: return eval(n->cond, 0) ? eval_double(n->then) : eval_double(n->els);
    case ND_COMMA: return eval_double(n->rhs);
    }
    error_tok(n->tok, "not a constant expression");
    return 0;
}

static long long eval(Node *n, char **label) {
    if (is_flonum(n->ty)) return double_to_bits(n->ty, eval_double(n));
    char *l = 0;
    long long v = eval2(n, label ? &l : 0);
    if (l) {
        *label = l;
        return v;
    }
    return normalize(n->ty, v);
}

static long long eval2(Node *n, char **label) {
    long long a, b;
    int u64 = is64(n->ty) && n->ty->is_unsigned;
    switch (n->kind) {
    case ND_NUM: return n->val;
    case ND_CAST:
        if (is_flonum(n->lhs->ty)) {
            double d = eval_double(n->lhs);
            if (n->ty->kind == TY_BOOL) return d != 0;
            if (is64(n->ty) && n->ty->is_unsigned) return (long long)(unsigned long long)d;
            if (!is64(n->ty) && n->ty->is_unsigned) return (long long)(unsigned)d;
            return (long long)d;
        }
        a = eval(n->lhs, label);
        if (label && *label) return a;
        if (n->ty->kind == TY_VOID) return 0;
        return a;          /* normalized by eval() to the cast's type */
    case ND_ADD: return eval(n->lhs, label) + eval(n->rhs, 0);
    case ND_SUB: return eval(n->lhs, label) - eval(n->rhs, 0);
    case ND_MUL: return (long long)((unsigned long long)eval(n->lhs, 0) * (unsigned long long)eval(n->rhs, 0));
    case ND_DIV:
    case ND_MOD:
        a = eval(n->lhs, 0);
        b = eval(n->rhs, 0);
        if (b == 0) error_tok(n->tok, "division by zero in a constant");
        if (u64) {
            unsigned long long x = a, y = b;
            return n->kind == ND_DIV ? (long long)(x / y) : (long long)(x % y);
        }
        if (b == -1) return n->kind == ND_DIV ? (long long)(0 - (unsigned long long)a) : 0;
        return n->kind == ND_DIV ? a / b : a % b;
    case ND_AND: return eval(n->lhs, 0) & eval(n->rhs, 0);
    case ND_OR: return eval(n->lhs, 0) | eval(n->rhs, 0);
    case ND_XOR: return eval(n->lhs, 0) ^ eval(n->rhs, 0);
    case ND_SHL: return (long long)((unsigned long long)eval(n->lhs, 0) << (eval(n->rhs, 0) & (is64(n->ty) ? 63 : 31)));
    case ND_SHR:
        a = eval(n->lhs, 0);
        b = eval(n->rhs, 0) & (is64(n->ty) ? 63 : 31);
        if (u64) return (long long)((unsigned long long)a >> b);
        return a >> b;      /* a 32-bit unsigned value is normalized non-negative */
    case ND_EQ:
        if (is_flonum(n->lhs->ty)) return eval_double(n->lhs) == eval_double(n->rhs);
        return eval(n->lhs, 0) == eval(n->rhs, 0);
    case ND_NE:
        if (is_flonum(n->lhs->ty)) return eval_double(n->lhs) != eval_double(n->rhs);
        return eval(n->lhs, 0) != eval(n->rhs, 0);
    case ND_LT:
    case ND_LE:
        if (is_flonum(n->lhs->ty)) {
            double x = eval_double(n->lhs), y = eval_double(n->rhs);
            return n->kind == ND_LT ? x < y : x <= y;
        }
        a = eval(n->lhs, 0);
        b = eval(n->rhs, 0);
        if (is64(n->lhs->ty) && n->lhs->ty->is_unsigned) {
            unsigned long long x = a, y = b;
            return n->kind == ND_LT ? x < y : x <= y;
        }
        return n->kind == ND_LT ? a < b : a <= b;
    case ND_COND: return eval(n->cond, 0) ? eval(n->then, label) : eval(n->els, label);
    case ND_COMMA: eval(n->lhs, 0); return eval(n->rhs, label);
    case ND_NOT:
        if (is_flonum(n->lhs->ty)) return !eval_double(n->lhs);
        return !eval(n->lhs, 0);
    case ND_BITNOT: return ~eval(n->lhs, 0);
    case ND_NEG: return (long long)(0 - (unsigned long long)eval(n->lhs, 0));
    case ND_LOGAND: return eval(n->lhs, 0) && eval(n->rhs, 0);
    case ND_LOGOR: return eval(n->lhs, 0) || eval(n->rhs, 0);
    case ND_ADDR:
        return eval_addr(n->lhs, label);
    case ND_VAR:
    case ND_DEREF:
    case ND_MEMBER:
        /* an array's value is its address */
        if (n->ty->kind != TY_ARRAY) break;
        return eval_addr(n, label);
    case ND_FUNCREF:
        if (!label) error_tok(n->tok, "an address is not an integer constant");
        *label = n->name;
        return 0;
    }
    error_tok(n->tok, "not a constant expression");
    return 0;
}

static long long const_expr(void) {
    Node *n = conditional();
    return eval(n, 0);
}

/* ---------------------------------------------------- top-level things */

static void function_def(Type *ty, Token *name, VarAttr *attr) {
    char *fname = ident_name(name);
    Obj *fn = 0;
    VarScope *s = find_var(name);
    if (s && s->var && s->depth == 0) {
        fn = s->var;
        if (fn->is_def) error_tok(name, "redefinition of %s", fname);
        if (!fn->is_func) error_tok(name, "%s redeclared as a function", fname);
    } else {
        fn = new_gvar(fname, ty);
        fn->is_func = 1;
    }
    fn->ty = ty;
    if (attr->is_static) fn->is_static = 1;
    fn->is_extern = 0;
    if (!peek("{")) {
        /* a declaration only */
        expect(";");
        return;
    }
    if (ty->ret->kind == TY_STRUCT || ty->ret->kind == TY_UNION)
        error_tok(name, "returning a struct by value is not supported");
    fn->is_def = 1;
    cur_fn = fn;
    locals = 0;
    enter_scope();
    Obj **pp = &fn->params;
    fn->params = 0;
    for (int k = 0; k < ty->nparams; k++) {
        Token *pn = (Token *)ty->params[64 + k];
        if (!pn) error_tok(name, "parameter %d has no name", k + 1);
        Type *pt = ty->params[k];
        if (pt->kind == TY_STRUCT || pt->kind == TY_UNION)
            error_tok(pn, "passing a struct by value is not supported");
        Obj *v = new_lvar(ident_name(pn), pt);
        *pp = v;
        pp = &v->next_param;
    }
    Node *body = compound_stmt();
    leave_scope();
    fn->body = body;
    fn->locals = locals;
    cur_fn = 0;
}

static void global_var(Type *base, VarAttr *attr) {
    int first = 1;
    while (!consume(";")) {
        if (!first && !consume(",")) error_tok(TOK, "expected ',' or ';'");
        first = 0;
        Token *name = 0;
        int align0 = pending_align;
        Type *ty = declarator(base, &name);
        int align = pending_align;
        pending_align = align0;
        if (!name) error_tok(TOK, "a variable needs a name");
        if (attr->is_typedef) {
            push_scope(ident_name(name))->type_def = ty;
            continue;
        }
        if (ty->kind == TY_FUNC) {
            VarScope *s = find_var(name);
            if (!(s && s->var && s->depth == 0)) {
                Obj *f = new_gvar(ident_name(name), ty);
                f->is_func = 1;
                f->is_extern = 1;
                if (attr->is_static) f->is_static = 1;
            }
            continue;
        }
        VarScope *s = find_var(name);
        Obj *v;
        if (s && s->var && s->depth == 0) {
            v = s->var;
            if (ty->kind == TY_ARRAY && ty->len >= 0) v->ty = ty;
        } else {
            v = new_gvar(ident_name(name), ty);
        }
        if (attr->is_static) v->is_static = 1;
        if (align > v->align) v->align = align;
        if (attr->is_extern && !peek("=")) {
            if (!v->is_def) v->is_extern = 1;
            continue;
        }
        v->is_extern = 0;
        if (consume("=")) {
            if (v->init) error_tok(name, "%s initialized twice", v->name);
            Init *in = initializer(&ty);
            v->ty = ty;
            v->init = xcalloc(1, ty->size + 1);
            lower_global(in, v, 0);
        }
        v->is_def = 1;
    }
}

Obj *parse(void) {
    pos = 0;
    init_types();
    push_scope("__builtin_va_list")->type_def = pointer_to(ty_char);
    while (TOK->kind != TK_EOF) {
        VarAttr attr = {0};
        pending_align = 0;
        Type *base = declspec(&attr);
        if (consume(";")) continue;
        int save = pos;
        Token *name = 0;
        Type *ty = declarator(base, &name);
        if (ty->kind == TY_FUNC && name && !attr.is_typedef && (peek("{") || peek(";"))) {
            function_def(ty, name, &attr);
            continue;
        }
        pos = save;
        global_var(base, &attr);
    }
    for (Obj *v = globals; v; v = v->next)
        if (!v->is_func && v->is_def && v->ty->kind == TY_ARRAY && v->ty->len < 0) v->ty = array_of(v->ty->base, 1);
    return globals;
}
