/* lex.c - rcc's tokenizer and preprocessor.
 *
 * A file is read whole, cut into tokens, and the tokens are run through the
 * preprocessor: directives (#include, #define with and without parameters,
 * # and ##, #undef, #if/#ifdef/#ifndef/#elif/#else/#endif, #error, and
 * #pragma and #line, which are ignored) and macro expansion. A macro is not
 * expanded again inside its own expansion: each token carries the set of
 * macros it came out of (its hideset). The result is the array toks[].
 */
#include "rcc.h"
#include <stdarg.h>

Token *toks;
int ntoks;

static char *inc_dirs[32];
static int ninc;

void add_include_dir(char *dir) {
    if (ninc < 32) inc_dirs[ninc++] = dir;
}

static void *checked(void *p) {
    if (!p) {
        fprintf(stderr, "rcc: out of memory\n");
        exit(1);
    }
    return p;
}
void *xmalloc(size_t n) { return checked(malloc(n)); }
void *xcalloc(size_t n, size_t size) { return checked(calloc(n, size)); }
void *xrealloc(void *p, size_t n) { return checked(realloc(p, n)); }

char *strndup_(char *s, int n) {
    char *p = xmalloc(n + 1);
    memcpy(p, s, n);
    p[n] = 0;
    return p;
}

char *format(char *fmt, ...) {
    char buf[4096];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return strndup_(buf, strlen(buf));
}

void error(char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "rcc: error: ");
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    va_end(ap);
    exit(1);
}

void error_tok(Token *tok, char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    if (tok)
        fprintf(stderr, "%s:%d: error: ", tok->file, tok->line);
    else
        fprintf(stderr, "rcc: error: ");
    vfprintf(stderr, fmt, ap);
    if (tok && tok->kind != TK_EOF)
        fprintf(stderr, " (at '%.*s')", tok->len, tok->text);
    fprintf(stderr, "\n");
    va_end(ap);
    exit(1);
}

/* ---------------------------------------------------------------- lexing */

static char *keywords[] = {
    "void", "char", "short", "int", "long", "signed", "unsigned", "_Bool",
    "struct", "union", "enum", "typedef", "static", "extern", "const",
    "volatile", "register", "auto", "inline", "restrict", "if", "else",
    "while", "do", "for", "switch", "case", "default", "break", "continue",
    "return", "goto", "sizeof", "float", "double", "__restrict",
    "__inline", "__inline__", "__volatile__", "__asm__", "asm", 0
};

static char *puncts[] = {
    "<<=", ">>=", "...", "==", "!=", "<=", ">=", "->", "++", "--", "<<", ">>",
    "&&", "||", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "##", 0
};

static Token *new_token(int kind, char *start, int len, char *file, int line) {
    Token *t = xcalloc(1, sizeof(Token));
    t->kind = kind;
    t->text = start;
    t->len = len;
    t->file = file;
    t->line = line;
    t->hideset = "";
    return t;
}

static int is_ident1(int c) { return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
static int is_ident2(int c) { return is_ident1(c) || (c >= '0' && c <= '9'); }

static int hexval(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return c - 'A' + 10;
}

/* One character of a character or string literal, escapes resolved. */
static int read_char(char **pp, Token *at) {
    char *p = *pp;
    int c;
    if (*p != '\\') {
        c = (unsigned char)*p;
        *pp = p + 1;
        return c;
    }
    p++;
    if (*p >= '0' && *p <= '7') {
        c = 0;
        for (int i = 0; i < 3 && *p >= '0' && *p <= '7'; i++) c = c * 8 + (*p++ - '0');
        *pp = p;
        return c & 0xff;
    }
    if (*p == 'x') {
        p++;
        c = 0;
        if (!strchr("0123456789abcdefABCDEF", *p) || !*p) error_tok(at, "bad \\x escape");
        while (*p && strchr("0123456789abcdefABCDEF", *p)) c = c * 16 + hexval(*p++);
        *pp = p;
        return c & 0xff;
    }
    *pp = p + 1;
    switch (*p) {
    case 'n': return '\n';
    case 't': return '\t';
    case 'r': return '\r';
    case 'a': return 7;
    case 'b': return 8;
    case 'f': return 12;
    case 'v': return 11;
    case 'e': return 27;
    default: return (unsigned char)*p;
    }
}

static char *read_file(char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    int cap = 4096, n = 0;
    char *buf = xmalloc(cap);
    for (;;) {
        if (n + 4096 + 2 > cap) {
            cap *= 2;
            buf = xrealloc(buf, cap);
        }
        int r = fread(buf + n, 1, 4096, f);
        if (r <= 0) break;
        n += r;
    }
    fclose(f);
    if (n == 0 || buf[n - 1] != '\n') buf[n++] = '\n';
    buf[n] = 0;
    /* Splice lines ending in a backslash, keeping the line count by
     * moving the newlines to the end of the joined line. */
    char *out = xmalloc(n + 1);
    int j = 0, pending = 0;
    for (int i = 0; i < n; i++) {
        if (buf[i] == '\\' && buf[i + 1] == '\n') { i++; pending++; continue; }
        if (buf[i] == '\\' && buf[i + 1] == '\r' && buf[i + 2] == '\n') { i += 2; pending++; continue; }
        out[j++] = buf[i];
        if (buf[i] == '\n')
            while (pending) { out[j++] = '\n'; pending--; }
    }
    out[j] = 0;
    free(buf);
    return out;
}

static Token *tokenize(char *file, char *p) {
    Token head = {0}, *cur = &head;
    int line = 1, bol = 1, space = 0;
    while (*p) {
        if (*p == '\n') { line++; p++; bol = 1; space = 0; continue; }
        if (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\f' || *p == '\v') { p++; space = 1; continue; }
        if (p[0] == '/' && p[1] == '/') {
            while (*p && *p != '\n') p++;
            space = 1;
            continue;
        }
        if (p[0] == '/' && p[1] == '*') {
            char *q = strstr(p + 2, "*/");
            if (!q) error("%s:%d: unterminated comment", file, line);
            for (; p < q + 2; p++)
                if (*p == '\n') line++;
            space = 1;
            continue;
        }
        Token *t;
        char *start = p;
        if ((*p >= '0' && *p <= '9') || (*p == '.' && p[1] >= '0' && p[1] <= '9')) {
            int hex = start[0] == '0' && (start[1] == 'x' || start[1] == 'X');
            while (is_ident2(*p) || *p == '.' ||
                   ((*p == '+' || *p == '-') &&
                    (hex ? (p[-1] == 'p' || p[-1] == 'P') : (p[-1] == 'e' || p[-1] == 'E'))))
                p++;
            t = new_token(TK_NUM, start, p - start, file, line);
        } else if (*p == '"' || (*p == 'L' && p[1] == '"')) {
            if (*p == 'L') error("%s:%d: wide strings are not supported", file, line);
            p++;
            char *buf = xmalloc(strlen(p) + 1);
            int n = 0;
            while (*p != '"') {
                if (*p == '\n' || !*p) error("%s:%d: unterminated string", file, line);
                buf[n++] = (char)read_char(&p, 0);
            }
            p++;
            t = new_token(TK_STR, start, p - start, file, line);
            buf[n] = 0;
            t->str = buf;
            t->str_len = n;
        } else if (*p == '\'') {
            p++;
            if (*p == '\'') error("%s:%d: empty character constant", file, line);
            int c = read_char(&p, 0);
            if (*p != '\'') error("%s:%d: unterminated character constant", file, line);
            p++;
            t = new_token(TK_CHAR, start, p - start, file, line);
            t->val = c;
        } else if (is_ident1(*p)) {
            while (is_ident2(*p)) p++;
            t = new_token(TK_IDENT, start, p - start, file, line);
        } else {
            int len = 1;
            for (int i = 0; puncts[i]; i++) {
                int l = strlen(puncts[i]);
                if (strncmp(p, puncts[i], l) == 0) { len = l; break; }
            }
            if (!strchr("+-*/%&|^~!=<>?:;,.()[]{}#", *p))
                error("%s:%d: stray character '%c'", file, line, *p);
            p += len;
            t = new_token(TK_PUNCT, start, len, file, line);
        }
        t->bol = bol;
        t->space = space;
        bol = 0;
        space = 0;
        cur = cur->next = t;
    }
    Token *eof = new_token(TK_EOF, p, 0, file, line);
    eof->bol = 1;
    cur->next = eof;
    return head.next;
}

/* --------------------------------------------------------- preprocessing */

static int is(Token *t, char *s) {
    return t->kind != TK_STR && t->kind != TK_CHAR && (int)strlen(s) == t->len && !strncmp(t->text, s, t->len);
}

typedef struct Macro Macro;
struct Macro {
    Macro *next;
    char *name;
    int funclike;
    char **params;
    int nparams;
    int variadic;
    Token *body;         /* list ending with an EOF token */
    int deleted;
    int builtin;         /* 1: __FILE__, 2: __LINE__ */
};

static Macro *macros;

static Macro *find_macro(Token *t) {
    if (t->kind != TK_IDENT) return 0;
    for (Macro *m = macros; m; m = m->next)
        if ((int)strlen(m->name) == t->len && !strncmp(m->name, t->text, t->len))
            return m->deleted ? 0 : m;
    return 0;
}

static Token *copy_token(Token *t) {
    Token *c = xmalloc(sizeof(Token));
    *c = *t;
    c->next = 0;
    return c;
}

static int in_hideset(char *hs, char *name) {
    int n = strlen(name);
    for (char *p = hs; (p = strstr(p, name)); p++)
        if ((p == hs || p[-1] == ' ') && (p[n] == ' ' || p[n] == 0)) return 1;
    return 0;
}

/* Adds every name of the set 'names' (separated by spaces) to hs. */
static char *hideset_add(char *hs, char *names) {
    char *p = names;
    while (*p) {
        while (*p == ' ') p++;
        if (!*p) break;
        char *q = p;
        while (*q && *q != ' ') q++;
        char *name = strndup_(p, q - p);
        if (!in_hideset(hs, name)) hs = format("%s %s", hs, name);
        p = q;
    }
    return hs;
}

/* The rest of the line after a directive, as a list ending with EOF;
 * *rest is the first token of the next line. */
static Token *read_line(Token *t, Token **rest) {
    Token head = {0}, *cur = &head;
    for (; !t->bol; t = t->next) cur = cur->next = copy_token(t);
    Token *eof = new_token(TK_EOF, t->text, 0, t->file, t->line);
    cur->next = eof;
    *rest = t;
    return head.next;
}

static Token *skip_line(Token *t) {
    while (!t->bol) t = t->next;
    return t;
}

static void push_macro(Macro *m) {
    m->next = macros;
    macros = m;
}

void define_macro(char *name, char *body) {
    Macro *m = xcalloc(1, sizeof(Macro));
    m->name = name;
    m->body = tokenize("<command line>", body);
    push_macro(m);
}

static void read_define(Token *t, Token **rest) {
    if (t->kind != TK_IDENT) error_tok(t, "macro name must be an identifier");
    Macro *m = xcalloc(1, sizeof(Macro));
    m->name = strndup_(t->text, t->len);
    t = t->next;
    if (!t->bol && is(t, "(") && !t->space) {
        m->funclike = 1;
        m->params = xmalloc(sizeof(char *) * 64);
        t = t->next;
        while (!is(t, ")")) {
            if (m->nparams) {
                if (!is(t, ",")) error_tok(t, "expected ',' in macro parameters");
                t = t->next;
            }
            if (is(t, "...")) {
                m->variadic = 1;
                t = t->next;
                if (!is(t, ")")) error_tok(t, "expected ')'");
                break;
            }
            if (t->kind != TK_IDENT) error_tok(t, "expected a parameter name");
            m->params[m->nparams++] = strndup_(t->text, t->len);
            t = t->next;
        }
        t = t->next;
    }
    m->body = read_line(t, rest);
    push_macro(m);
}

/* Arguments of a function-like macro call; t is at '('. */
static Token **read_args(Macro *m, Token *t, Token **rest, Token **rparen) {
    int want = m->nparams + m->variadic;
    Token **args = xcalloc(want + 1, sizeof(Token *));
    int n = 0;
    t = t->next;
    for (;;) {
        Token head = {0}, *cur = &head;
        int depth = 0;
        for (;;) {
            if (t->kind == TK_EOF) error_tok(t, "unterminated macro call of %s", m->name);
            if (depth == 0 && is(t, ")")) break;
            if (depth == 0 && is(t, ",") && !(m->variadic && n == m->nparams)) break;
            if (is(t, "(")) depth++;
            if (is(t, ")")) depth--;
            cur = cur->next = copy_token(t);
            t = t->next;
        }
        cur->next = new_token(TK_EOF, t->text, 0, t->file, t->line);
        if (n < want) args[n] = head.next;
        n++;
        if (is(t, ")")) break;
        t = t->next;
    }
    /* m() for a macro of one parameter is one empty argument. */
    if (n == 1 && want == 0 && args[0] && args[0]->kind == TK_EOF) n = 0;
    if (m->variadic && n == m->nparams) {
        args[n] = new_token(TK_EOF, t->text, 0, t->file, t->line);
        n++;
    }
    if (n != want) error_tok(t, "macro %s takes %d arguments, %d given", m->name, want, n);
    *rparen = t;
    *rest = t->next;
    return args;
}

static Token *preprocess_list(Token *t);

static Token *stringize(Token *arg, Token *at) {
    char buf[8192];
    int n = 0;
    buf[n++] = '"';
    for (Token *t = arg; t->kind != TK_EOF; t = t->next) {
        if (t != arg && t->space) buf[n++] = ' ';
        for (int i = 0; i < t->len; i++) {
            char c = t->text[i];
            if ((t->kind == TK_STR || t->kind == TK_CHAR) && (c == '"' || c == '\\')) buf[n++] = '\\';
            buf[n++] = c;
            if (n > 8000) error_tok(at, "argument too long to stringize");
        }
    }
    buf[n++] = '"';
    buf[n] = 0;
    Token *s = tokenize(at->file, strndup_(buf, n));
    s->line = at->line;
    s->next = 0;
    return s;
}

static int param_index(Macro *m, Token *t) {
    if (t->kind != TK_IDENT) return -1;
    for (int i = 0; i < m->nparams; i++)
        if ((int)strlen(m->params[i]) == t->len && !strncmp(m->params[i], t->text, t->len)) return i;
    if (m->variadic && is(t, "__VA_ARGS__")) return m->nparams;
    return -1;
}

static Token *copy_list(Token *t, Token **tail) {
    Token head = {0}, *cur = &head;
    for (; t && t->kind != TK_EOF; t = t->next) cur = cur->next = copy_token(t);
    *tail = cur == &head ? 0 : cur;
    return head.next;
}

static Token *paste(Token *a, Token *b) {
    char *buf = format("%.*s%.*s", a->len, a->text, b->len, b->text);
    Token *t = tokenize(a->file, buf);
    if (t->next->kind != TK_EOF) error_tok(a, "## makes '%s', not one token", buf);
    t->line = a->line;
    t->next = 0;
    t->hideset = a->hideset;
    return t;
}

/* Substitute the arguments into the body of a function-like macro. */
static Token *subst(Macro *m, Token **args) {
    Token head = {0}, *cur = &head;
    for (Token *t = m->body; t->kind != TK_EOF; t = t->next) {
        if (is(t, "#")) {
            int i = param_index(m, t->next);
            if (i < 0) error_tok(t->next, "'#' must be followed by a parameter");
            cur = cur->next = stringize(args[i], t);
            t = t->next;
            continue;
        }
        if (is(t, "##")) {
            if (cur == &head) error_tok(t, "'##' cannot start a macro");
            Token *rhs = t->next;
            int i = param_index(m, rhs);
            t = rhs;
            if (i >= 0) {
                Token *tail;
                Token *a = copy_list(args[i], &tail);
                if (!a) continue;          /* x ## <empty> is x */
                Token *p = paste(cur, a);
                /* replace cur by p: find cur's predecessor */
                Token *pr = &head;
                while (pr->next != cur) pr = pr->next;
                pr->next = p;
                p->next = a->next;
                cur = a->next ? tail : p;
                continue;
            }
            Token *p = paste(cur, rhs);
            Token *pr = &head;
            while (pr->next != cur) pr = pr->next;
            pr->next = p;
            cur = p;
            continue;
        }
        int i = param_index(m, t);
        if (i >= 0) {
            if (is(t->next, "##")) {
                Token *tail;
                Token *a = copy_list(args[i], &tail);
                if (a) { cur->next = a; cur = tail; }
                continue;
            }
            /* An argument is fully expanded before it is substituted. */
            Token *tl;
            Token *a = copy_list(args[i], &tl);
            Token *eof = new_token(TK_EOF, t->text, 0, t->file, t->line);
            if (a) tl->next = eof; else a = eof;
            for (Token *x = a; x; x = x->next) x->bol = 0;
            Token *e = preprocess_list(a);
            for (; e->kind != TK_EOF; e = e->next) cur = cur->next = copy_token(e);
            continue;
        }
        cur = cur->next = copy_token(t);
    }
    cur->next = 0;
    return head.next;
}

/* --- #if expressions --- */
static Token *ce_tok;
static long ce_cond(void);

static long ce_primary(void) {
    Token *t = ce_tok;
    if (is(t, "(")) {
        ce_tok = t->next;
        long v = ce_cond();
        if (!is(ce_tok, ")")) error_tok(ce_tok, "expected ')' in #if");
        ce_tok = ce_tok->next;
        return v;
    }
    if (t->kind == TK_NUM || t->kind == TK_CHAR) {
        ce_tok = t->next;
        if (t->kind == TK_CHAR) return t->val;
        return (long)strtoul(t->text, 0, 0);
    }
    if (t->kind == TK_IDENT) { ce_tok = t->next; return 0; }
    error_tok(t, "bad #if expression");
    return 0;
}

static long ce_unary(void) {
    if (is(ce_tok, "!")) { ce_tok = ce_tok->next; return !ce_unary(); }
    if (is(ce_tok, "-")) { ce_tok = ce_tok->next; return -ce_unary(); }
    if (is(ce_tok, "+")) { ce_tok = ce_tok->next; return ce_unary(); }
    if (is(ce_tok, "~")) { ce_tok = ce_tok->next; return ~ce_unary(); }
    return ce_primary();
}

static int ce_prec(Token *t) {
    static char *ops[] = {"*", "/", "%", "+", "-", "<<", ">>", "<", "<=", ">", ">=", "==", "!=",
                          "&", "^", "|", "&&", "||", 0};
    static int prec[] = {10, 10, 10, 9, 9, 8, 8, 7, 7, 7, 7, 6, 6, 5, 4, 3, 2, 1};
    if (t->kind != TK_PUNCT) return -1;
    for (int i = 0; ops[i]; i++)
        if (is(t, ops[i])) return prec[i];
    return -1;
}

static long ce_binary(int minp) {
    long l = ce_unary();
    for (;;) {
        Token *op = ce_tok;
        int p = ce_prec(op);
        if (p < minp || p < 0) return l;
        ce_tok = op->next;
        long r = ce_binary(p + 1);
        if (is(op, "*")) l = l * r;
        else if (is(op, "/")) { if (!r) error_tok(op, "division by zero in #if"); l = l / r; }
        else if (is(op, "%")) { if (!r) error_tok(op, "division by zero in #if"); l = l % r; }
        else if (is(op, "+")) l = l + r;
        else if (is(op, "-")) l = l - r;
        else if (is(op, "<<")) l = l << r;
        else if (is(op, ">>")) l = l >> r;
        else if (is(op, "<")) l = l < r;
        else if (is(op, "<=")) l = l <= r;
        else if (is(op, ">")) l = l > r;
        else if (is(op, ">=")) l = l >= r;
        else if (is(op, "==")) l = l == r;
        else if (is(op, "!=")) l = l != r;
        else if (is(op, "&")) l = l & r;
        else if (is(op, "^")) l = l ^ r;
        else if (is(op, "|")) l = l | r;
        else if (is(op, "&&")) l = l && r;
        else l = l || r;
    }
}

static long ce_cond(void) {
    long c = ce_binary(1);
    if (!is(ce_tok, "?")) return c;
    ce_tok = ce_tok->next;
    long a = ce_cond();
    if (!is(ce_tok, ":")) error_tok(ce_tok, "expected ':' in #if");
    ce_tok = ce_tok->next;
    long b = ce_cond();
    return c ? a : b;
}

static long eval_if(Token *line) {
    /* defined X / defined(X) first, then macro expansion. */
    Token head = {0}, *cur = &head;
    for (Token *t = line; t->kind != TK_EOF; t = t->next) {
        if (is(t, "defined")) {
            Token *s = t->next;
            int paren = is(s, "(");
            if (paren) s = s->next;
            if (s->kind != TK_IDENT) error_tok(s, "expected a name after defined");
            Token *n = copy_token(s);
            n->kind = TK_NUM;
            n->text = find_macro(s) ? "1" : "0";
            n->len = 1;
            cur = cur->next = n;
            t = s;
            if (paren) {
                if (!is(t->next, ")")) error_tok(t->next, "expected ')'");
                t = t->next;
            }
            continue;
        }
        cur = cur->next = copy_token(t);
    }
    Token *last = line;
    while (last->kind != TK_EOF) last = last->next;
    cur->next = copy_token(last);
    Token *e = preprocess_list(head.next);
    ce_tok = e;
    long v = ce_cond();
    if (ce_tok->kind != TK_EOF) error_tok(ce_tok, "extra tokens in #if");
    return v;
}

/* Skip lines until the #elif/#else/#endif that matches; returns that '#'. */
static Token *skip_cond(Token *t) {
    int depth = 0;
    while (t->kind != TK_EOF) {
        if (t->bol && is(t, "#") && !t->next->bol) {
            Token *d = t->next;
            if (is(d, "if") || is(d, "ifdef") || is(d, "ifndef")) { depth++; t = skip_line(d->next); continue; }
            if (depth == 0 && (is(d, "elif") || is(d, "else") || is(d, "endif"))) return t;
            if (is(d, "endif")) depth--;
        }
        t = skip_line(t->next);
    }
    return t;
}

typedef struct Cond Cond;
struct Cond { Cond *next; int taken; Token *tok; };
static Cond *conds;

static char *find_include(char *name, int quoted, char *from) {
    if (name[0] == '/') return name;
    if (quoted) {
        char *slash = strrchr(from, '/');
        char *p = slash ? format("%.*s/%s", (int)(slash - from), from, name) : name;
        FILE *f = fopen(p, "r");
        if (f) { fclose(f); return p; }
    }
    for (int i = 0; i < ninc; i++) {
        char *p = format("%s/%s", inc_dirs[i], name);
        FILE *f = fopen(p, "r");
        if (f) { fclose(f); return p; }
    }
    return 0;
}

static int include_depth;

/* Run the preprocessor over a list of tokens (ending with EOF). */
static Token *preprocess_list(Token *t) {
    Token head = {0}, *cur = &head;
    while (t->kind != TK_EOF) {
        if (t->bol && is(t, "#") && t->kind == TK_PUNCT) {
            Token *d = t->next;
            if (d->bol) { t = d; continue; }      /* the null directive */
            if (is(d, "include")) {
                Token *rest;
                Token *line = read_line(d->next, &rest);
                char *name;
                int quoted;
                if (line->kind == TK_STR) {
                    name = line->str;
                    quoted = 1;
                } else if (is(line, "<")) {
                    char buf[512];
                    int n = 0;
                    Token *x = line->next;
                    for (; !is(x, ">"); x = x->next) {
                        if (x->kind == TK_EOF) error_tok(d, "expected '>'");
                        n += snprintf(buf + n, sizeof buf - n, "%.*s", x->len, x->text);
                    }
                    name = strndup_(buf, n);
                    quoted = 0;
                } else {
                    error_tok(line, "#include of a macro is not supported");
                    name = 0;
                    quoted = 0;
                }
                char *path = find_include(name, quoted, d->file);
                if (!path) error_tok(d, "cannot find include file %s", name);
                char *src = read_file(path);
                if (!src) error_tok(d, "cannot read %s", path);
                if (++include_depth > 64) error_tok(d, "#include nested too deeply");
                Token *inc = tokenize(path, src);
                /* splice the file's tokens in front of the rest */
                Token *e = inc;
                if (e->kind == TK_EOF) { t = rest; include_depth--; continue; }
                while (e->next->kind != TK_EOF) e = e->next;
                e->next = rest;
                t = inc;
                include_depth--;
                continue;
            }
            if (is(d, "define")) { read_define(d->next, &t); continue; }
            if (is(d, "undef")) {
                Macro *m = find_macro(d->next);
                if (m) m->deleted = 1;
                t = skip_line(d->next);
                continue;
            }
            if (is(d, "if") || is(d, "ifdef") || is(d, "ifndef")) {
                Token *rest;
                int v;
                if (is(d, "if")) {
                    v = eval_if(read_line(d->next, &rest)) != 0;
                } else {
                    v = (find_macro(d->next) != 0) == is(d, "ifdef");
                    rest = skip_line(d->next);
                }
                Cond *c = xcalloc(1, sizeof(Cond));
                c->next = conds;
                c->taken = v;
                c->tok = d;
                conds = c;
                t = v ? rest : skip_cond(rest);
                continue;
            }
            if (is(d, "elif")) {
                if (!conds) error_tok(d, "#elif without #if");
                Token *rest;
                if (conds->taken) {
                    t = skip_cond(skip_line(d->next));
                    continue;
                }
                int v = eval_if(read_line(d->next, &rest)) != 0;
                conds->taken = v;
                t = v ? rest : skip_cond(rest);
                continue;
            }
            if (is(d, "else")) {
                if (!conds) error_tok(d, "#else without #if");
                Token *rest = skip_line(d->next);
                if (conds->taken) { t = skip_cond(rest); continue; }
                conds->taken = 1;
                t = rest;
                continue;
            }
            if (is(d, "endif")) {
                if (!conds) error_tok(d, "#endif without #if");
                conds = conds->next;
                t = skip_line(d->next);
                continue;
            }
            if (is(d, "error")) error_tok(d, "#error");
            if (is(d, "pragma") || is(d, "line") || is(d, "warning") || is(d, "ident")) {
                t = skip_line(d->next);
                continue;
            }
            error_tok(d, "unknown directive");
        }
        Macro *m = find_macro(t);
        if (m && !in_hideset(t->hideset, m->name)) {
            if (m->builtin) {
                Token *n = copy_token(t);
                if (m->builtin == 1) {
                    n->kind = TK_STR;
                    n->str = t->file;
                    n->str_len = strlen(t->file);
                } else {
                    n->kind = TK_NUM;
                    n->text = format("%d", t->line);
                    n->len = strlen(n->text);
                }
                cur = cur->next = n;
                t = t->next;
                continue;
            }
            if (!m->funclike) {
                Token *tail;
                Token *body = copy_list(m->body, &tail);
                char *hs = hideset_add(t->hideset, m->name);
                for (Token *b = body; b; b = b->next) {
                    b->hideset = hideset_add(b->hideset, hs);
                    b->line = t->line;
                    b->file = t->file;
                    b->bol = 0;
                }
                if (body) {
                    body->space = t->space;
                    tail->next = t->next;
                    t = body;
                } else {
                    t = t->next;
                }
                continue;
            }
            if (is(t->next, "(")) {
                Token *rest, *rparen;
                Token **args = read_args(m, t->next, &rest, &rparen);
                Token *body = subst(m, args);
                char *hs = hideset_add(t->hideset, m->name);
                Token *tail = 0;
                for (Token *b = body; b; b = b->next) {
                    b->hideset = hideset_add(b->hideset, hs);
                    b->line = t->line;
                    b->file = t->file;
                    b->bol = 0;
                    tail = b;
                }
                if (body) {
                    body->space = t->space;
                    tail->next = rest;
                    t = body;
                } else {
                    t = rest;
                }
                continue;
            }
        }
        cur = cur->next = t;
        t = t->next;
    }
    cur->next = t;
    return head.next ? head.next : t;
}

/* A floating constant: a '.', or an exponent (e, or p in hex). */
static int is_float_literal(Token *t) {
    int hex = t->len > 1 && t->text[0] == '0' && (t->text[1] == 'x' || t->text[1] == 'X');
    for (int i = 0; i < t->len; i++) {
        char c = t->text[i];
        if (c == '.') return 1;
        if (!hex && (c == 'e' || c == 'E')) return 1;
        if (hex && (c == 'p' || c == 'P')) return 1;
    }
    return 0;
}

/* Its value by the C library's strtod (correctly rounded on the host and
 * in the OS's library), kept as the bits of a double, or of a float with
 * an f suffix. */
static void float_literal(Token *t) {
    char *text = strndup_(t->text, t->len);
    char *end;
    double d = strtod(text, &end);
    int is_f = 0;
    if (*end == 'f' || *end == 'F') { is_f = 1; end++; }
    else if (*end == 'l' || *end == 'L') error_tok(t, "long double is not supported");
    if (*end) error_tok(t, "bad floating constant");
    if (is_f) {
        float f = (float)d;
        unsigned bits;
        memcpy(&bits, &f, 4);
        t->val = bits;
        t->is_unsigned = 4;
    } else {
        unsigned long long bits;
        memcpy(&bits, &d, 8);
        t->val = (long long)bits;
        t->is_unsigned = 8;
    }
}

static void convert_tokens(Token *t) {
    int cap = 1024;
    toks = xmalloc(sizeof(Token) * cap);
    ntoks = 0;
    for (; t; t = t->next) {
        if (ntoks + 2 > cap) {
            cap *= 2;
            toks = xrealloc(toks, sizeof(Token) * cap);
        }
        if (t->kind == TK_IDENT) {
            for (int i = 0; keywords[i]; i++)
                if (is(t, keywords[i])) t->kind = TK_KEYWORD;
        }
        if (t->kind == TK_NUM && is_float_literal(t)) {
            float_literal(t);
        } else if (t->kind == TK_NUM) {
            /* Read by hand rather than with strtoull, so that rcc needs
             * no more of a C library than the OS's has. */
            char *p = t->text, *end = t->text + t->len;
            unsigned long long v = 0;
            int base = 10, digits = 0, over = 0;
            if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) { base = 16; p += 2; }
            else if (p[0] == '0' && (p[1] == 'b' || p[1] == 'B')) { base = 2; p += 2; }
            else if (p[0] == '0') base = 8;
            for (; p < end; p++) {
                int d;
                if (*p >= '0' && *p <= '9') d = *p - '0';
                else if (base == 16 && *p >= 'a' && *p <= 'f') d = *p - 'a' + 10;
                else if (base == 16 && *p >= 'A' && *p <= 'F') d = *p - 'A' + 10;
                else break;
                if (d >= base) error_tok(t, "bad digit in a number");
                if (v > (0xffffffffffffffffULL - d) / base) over = 1;
                v = v * base + d;
                digits++;
            }
            if (!digits && base != 8) error_tok(t, "bad number");
            if (over) error_tok(t, "number too large for 64 bits");
            int is_u = 0, nl = 0;
            for (; p < end; p++) {
                if (*p == 'u' || *p == 'U') is_u = 1;
                else if (*p == 'l' || *p == 'L') nl++;
                else error_tok(t, "bad number (floating point is not supported)");
            }
            if (nl > 2) error_tok(t, "bad number");
            /* the type: int, unsigned, long long or unsigned long long
             * (long is int here), the first that holds the value; a
             * decimal number without u is never unsigned */
            int is_ll = nl == 2;
            if (!is_ll) {
                if (v > 0xffffffffULL) is_ll = 1;
                else if (v > 0x7fffffffULL) {
                    if (base == 10 && !is_u) is_ll = 1;
                    else is_u = 1;
                }
            }
            if (is_ll && !is_u && v > 0x7fffffffffffffffULL) {
                if (base == 10) error_tok(t, "number too large for long long");
                is_u = 1;
            }
            t->val = (long long)v;
            t->is_unsigned = is_u | (is_ll << 1);
        }
        toks[ntoks++] = *t;
        if (t->kind == TK_EOF) break;
    }
    /* adjacent string literals are one */
    int j = 0;
    for (int i = 0; i < ntoks; i++) {
        if (j > 0 && toks[i].kind == TK_STR && toks[j - 1].kind == TK_STR) {
            Token *a = &toks[j - 1], *b = &toks[i];
            char *s = xmalloc(a->str_len + b->str_len + 1);
            memcpy(s, a->str, a->str_len);
            memcpy(s + a->str_len, b->str, b->str_len + 1);
            a->str = s;
            a->str_len += b->str_len;
            continue;
        }
        toks[j++] = toks[i];
    }
    ntoks = j;
}

void tokenize_file(char *path) {
    char *src = read_file(path);
    if (!src) error("cannot open %s", path);
    Macro *f = xcalloc(1, sizeof(Macro));
    f->name = "__FILE__";
    f->builtin = 1;
    push_macro(f);
    Macro *l = xcalloc(1, sizeof(Macro));
    l->name = "__LINE__";
    l->builtin = 2;
    push_macro(l);
    define_macro("__rcc__", "1");
    define_macro("__STDC__", "1");
    define_macro("__STDC_VERSION__", "199901L");
    define_macro("__riscv", "1");
    define_macro("__riscv_xlen", "32");
    define_macro("__ILP32__", "1");
    define_macro("__CHAR_UNSIGNED__", "1");
    Token *t = preprocess_list(tokenize(path, src));
    if (conds) error_tok(conds->tok, "unterminated conditional");
    convert_tokens(t);
}
