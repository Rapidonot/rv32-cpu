/* sh.c - the shell.
 *
 *   sh                 commands from the console, with a prompt and jobs
 *   sh FILE [ARG...]   a script; $1 ... are the arguments
 *   sh -c 'COMMANDS'
 *
 * The language is the familiar one, cut down (docs/OS.md, "The shell"):
 *   pipelines a | b, lists with ; && || and &, redirections < > >> 2> 2>&1,
 *   quoting with ' " and \, variables NAME=value $NAME ${NAME} $? $$ $! $#
 *   $0-$9 $* $@, command substitution $(...), arithmetic $((...)), patterns
 *   * ? [...] for file names, comments, and
 *   if LIST; then LIST; [elif LIST; then LIST;] [else LIST;] fi
 *   while LIST; do LIST; done        for NAME in WORDS; do LIST; done
 *
 * A line is read, and more lines while the parser says the command is not
 * complete; the tree is run and thrown away. Words are kept as typed and
 * expanded when the command runs, so that a loop sees its variable change.
 *
 * Jobs: every pipeline started from the console is a process group of its
 * own, and the console is told which group is in front, so that control-C
 * ends that one and not the shell. `&` leaves a job behind; jobs, fg, wait
 * and kill %N deal with those. There is no stopping a job (no control-Z).
 */
#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* ---- memory: everything a command needs is freed in one go ---------------- */
struct chunk { struct chunk *next; };
static struct chunk *arena;

static void *alloc(size_t n) {
    struct chunk *c = malloc(sizeof *c + n);
    if (!c) { fprintf(stderr, "sh: out of memory\n"); exit(2); }
    c->next = arena;
    arena = c;
    return c + 1;
}

static void release(struct chunk *mark) {
    while (arena != mark) {
        struct chunk *c = arena;
        arena = c->next;
        free(c);
    }
}

static char *save(const char *s, size_t n) {
    char *p = alloc(n + 1);
    memcpy(p, s, n);
    p[n] = 0;
    return p;
}

/* ---- state -------------------------------------------------------------------- */
static int   interactive;       /* reading the console: prompt, jobs, control-C */
static int   subshell;          /* a child that runs part of a command: no job control in it */
static int   last_status;
static int   last_bg;
static int   shell_pgid;
static int   loop_break, loop_continue, loop_depth;
static int   stopped;           /* control-C was typed while the shell itself was busy */
static char **params;           /* $0 $1 ... */
static int   nparams;

struct var { struct var *next; char *name, *value; int exported; };
static struct var *vars;

static const char *getvar(const char *name) {
    for (struct var *v = vars; v; v = v->next)
        if (strcmp(v->name, name) == 0) return v->value;
    return 0;
}

static void setvar(const char *name, const char *value) {
    struct var *v;
    for (v = vars; v; v = v->next)
        if (strcmp(v->name, name) == 0) break;
    if (!v) {
        v = malloc(sizeof *v);
        v->name = strdup(name);
        v->value = 0;
        v->exported = 0;
        v->next = vars;
        vars = v;
    }
    char *old = v->value;
    v->value = strdup(value);                   /* before the free: value may be the old one */
    free(old);
    if (v->exported) setenv(name, v->value, 1);
}

/* An exported variable is in the environment of every program started
 * from now on, and follows the variable's changes. */
static void exportvar(const char *name) {
    if (!getvar(name)) setvar(name, "");
    for (struct var *v = vars; v; v = v->next)
        if (strcmp(v->name, name) == 0) { v->exported = 1; setenv(name, v->value, 1); }
}

static void unsetvar(const char *name) {
    for (struct var **p = &vars; *p; p = &(*p)->next)
        if (strcmp((*p)->name, name) == 0) {
            struct var *v = *p;
            if (v->exported) unsetenv(name);
            *p = v->next;
            free(v->name); free(v->value); free(v);
            return;
        }
}

/* ---- tokens ------------------------------------------------------------------- */
enum { T_EOF, T_WORD, T_NL, T_SEMI, T_AMP, T_AND, T_OR, T_PIPE, T_REDIR };

struct token {
    int   type;
    char *text;                 /* T_WORD: as typed, quotes and all */
    int   fd, append, dup;      /* T_REDIR: which descriptor; >>; N>&M with dup = M, else -1 */
    int   in;                   /* T_REDIR: 1 for < */
    const char *at;             /* where it starts in the input */
};

static const char *src;         /* the input not yet turned into tokens */
static struct token tok;        /* the token the parser is looking at */
static int incomplete;          /* the input ended inside a quote or a construct */
static int syntax_error;

/* The end of the word that starts at s: up to an unquoted blank or operator. */
static const char *word_end(const char *s) {
    while (*s) {
        if (*s == '\\') {
            if (!s[1]) { incomplete = 1; return s + 1; }
            s += 2;
        } else if (*s == '\'') {
            const char *e = strchr(s + 1, '\'');
            if (!e) { incomplete = 1; return s + strlen(s); }
            s = e + 1;
        } else if (*s == '"') {
            for (s++; *s && *s != '"'; s++)
                if (*s == '\\' && s[1]) s++;
            if (!*s) { incomplete = 1; return s; }
            s++;
        } else if (s[0] == '$' && s[1] == '(') {
            int depth = 0;
            for (s++; *s; s++) {
                if (*s == '(') depth++;
                else if (*s == ')' && --depth == 0) break;
            }
            if (!*s) { incomplete = 1; return s; }
            s++;
        } else if (strchr(" \t\n;&|<>", *s)) {
            break;
        } else {
            s++;
        }
    }
    return s;
}

static void next_token(void) {
    while (*src == ' ' || *src == '\t' || (src[0] == '\\' && src[1] == '\n')) src += *src == '\\' ? 2 : 1;
    if (*src == '#') while (*src && *src != '\n') src++;
    memset(&tok, 0, sizeof tok);
    tok.at = src;
    tok.dup = -1;
    switch (*src) {
    case 0:    tok.type = T_EOF; return;
    case '\n': tok.type = T_NL; src++; return;
    case ';':  tok.type = T_SEMI; src++; return;
    case '&':
        if (src[1] == '&') { tok.type = T_AND; src += 2; } else { tok.type = T_AMP; src++; }
        return;
    case '|':
        if (src[1] == '|') { tok.type = T_OR; src += 2; } else { tok.type = T_PIPE; src++; }
        return;
    }
    /* A redirection, with a descriptor's digit in front or without. */
    const char *s = src;
    int fd = -1;
    if (isdigit((unsigned char)s[0]) && (s[1] == '>' || s[1] == '<')) fd = *s++ - '0';
    if (*s == '<' || *s == '>') {
        tok.type = T_REDIR;
        tok.in = *s == '<';
        tok.fd = fd >= 0 ? fd : tok.in ? 0 : 1;
        s++;
        if (!tok.in && *s == '>') { tok.append = 1; s++; }
        if (!tok.in && *s == '&' && isdigit((unsigned char)s[1])) { tok.dup = s[1] - '0'; s += 2; }
        src = s;
        return;
    }
    const char *e = word_end(src);
    tok.type = T_WORD;
    tok.text = save(src, (size_t)(e - src));
    src = e;
}

/* ---- the tree ----------------------------------------------------------------- */
enum { N_CMD, N_PIPE, N_SEQ, N_AND, N_OR, N_BG, N_IF, N_WHILE, N_FOR };

struct redir { struct redir *next; int fd, in, append, dup; char *target; };
struct node {
    int           type;
    char        **words;        /* N_CMD, and the list of N_FOR */
    int           nwords;
    struct redir *redirs;
    struct node  *a, *b, *c;    /* N_IF: condition, then, else; N_WHILE, N_FOR: a is the body's condition or 0, b the body */
    struct node **cmds;         /* N_PIPE */
    int           ncmds;
    char         *var;          /* N_FOR */
    char         *text;         /* N_BG: the command as typed, for jobs */
};

static struct node *new_node(int type) {
    struct node *n = alloc(sizeof *n);
    memset(n, 0, sizeof *n);
    n->type = type;
    return n;
}

static int is_word(const char *w) { return tok.type == T_WORD && strcmp(tok.text, w) == 0; }
static int at_terminator(void) {
    return tok.type == T_EOF || is_word("then") || is_word("else") || is_word("elif") || is_word("fi") ||
           is_word("do") || is_word("done");
}

static struct node *parse_list(void);

static struct node *fail(const char *what) {
    if (tok.type == T_EOF) incomplete = 1;
    else if (!syntax_error) {
        fprintf(stderr, "sh: syntax error: %s\n", what);
        syntax_error = 1;
    }
    return 0;
}

static int expect(const char *w) {
    if (!is_word(w)) { fail(w[0] == 'd' && w[1] == 'o' && !w[2] ? "expected do" : "unexpected word"); return 0; }
    next_token();
    return 1;
}

static void add_word(struct node *n, char *w) {
    if (n->nwords % 8 == 0) {
        char **nw = alloc(sizeof(char *) * (size_t)(n->nwords + 9));
        if (n->nwords) memcpy(nw, n->words, sizeof(char *) * (size_t)n->nwords);
        n->words = nw;
    }
    n->words[n->nwords++] = w;
    n->words[n->nwords] = 0;
}

static struct node *parse_if(void) {
    struct node *n = new_node(N_IF);
    next_token();                               /* if or elif */
    if (!(n->a = parse_list()) || !expect("then") || !(n->b = parse_list())) return fail("in if");
    if (is_word("elif")) {
        if (!(n->c = parse_if())) return 0;
        return n;                               /* the inner one has eaten fi */
    }
    if (is_word("else")) {
        next_token();
        if (!(n->c = parse_list())) return fail("in else");
    }
    if (!expect("fi")) return 0;
    return n;
}

static struct node *parse_command(void) {
    if (is_word("if")) return parse_if();
    if (is_word("while")) {
        struct node *n = new_node(N_WHILE);
        next_token();
        if (!(n->a = parse_list()) || !expect("do") || !(n->b = parse_list()) || !expect("done"))
            return fail("in while");
        return n;
    }
    if (is_word("for")) {
        struct node *n = new_node(N_FOR);
        next_token();
        if (tok.type != T_WORD) return fail("for needs a name");
        n->var = tok.text;
        next_token();
        if (!expect("in")) return 0;
        for (; tok.type == T_WORD; next_token()) add_word(n, tok.text);
        if (tok.type != T_SEMI && tok.type != T_NL) return fail("in for");
        while (tok.type == T_SEMI || tok.type == T_NL) next_token();
        if (!expect("do") || !(n->b = parse_list()) || !expect("done")) return fail("in for");
        return n;
    }
    struct node *n = new_node(N_CMD);
    struct redir **tail = &n->redirs;
    for (;;) {
        if (tok.type == T_WORD) {
            add_word(n, tok.text);
            next_token();
        } else if (tok.type == T_REDIR) {
            struct redir *r = alloc(sizeof *r);
            r->next = 0;
            r->fd = tok.fd; r->in = tok.in; r->append = tok.append; r->dup = tok.dup;
            r->target = 0;
            next_token();
            if (r->dup < 0) {
                if (tok.type != T_WORD) return fail("a redirection needs a file name");
                r->target = tok.text;
                next_token();
            }
            *tail = r;
            tail = &r->next;
        } else {
            break;
        }
    }
    if (!n->nwords && !n->redirs) return fail("a command is missing");
    return n;
}

static void skip_newlines(void) {
    while (tok.type == T_NL) next_token();
}

static struct node *parse_pipeline(void) {
    struct node *first = parse_command();
    if (!first || tok.type != T_PIPE) return first;
    struct node *n = new_node(N_PIPE);
    n->cmds = alloc(sizeof(struct node *) * 16);
    n->cmds[n->ncmds++] = first;
    while (tok.type == T_PIPE) {
        next_token();
        skip_newlines();
        if (n->ncmds == 16) return fail("too many commands in a pipeline");
        if (!(n->cmds[n->ncmds++] = parse_command())) return 0;
    }
    return n;
}

static struct node *parse_and_or(void) {
    struct node *n = parse_pipeline();
    while (n && (tok.type == T_AND || tok.type == T_OR)) {
        struct node *m = new_node(tok.type == T_AND ? N_AND : N_OR);
        next_token();
        skip_newlines();
        m->a = n;
        if (!(m->b = parse_pipeline())) return 0;
        n = m;
    }
    return n;
}

/* Commands up to a word that ends the list (then, fi, done, ...) or the
 * end of the input. */
static struct node *parse_list(void) {
    struct node *list = 0;
    for (;;) {
        while (tok.type == T_NL || tok.type == T_SEMI) next_token();
        if (at_terminator()) break;
        const char *start = tok.at;
        struct node *n = parse_and_or();
        if (!n) return 0;
        if (tok.type == T_AMP) {
            struct node *bg = new_node(N_BG);
            const char *end = tok.at;
            while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
            bg->a = n;
            bg->text = save(start, (size_t)(end - start));
            n = bg;
            next_token();
        } else if (tok.type != T_SEMI && tok.type != T_NL && !at_terminator()) {
            return fail("unexpected token");
        }
        if (list) {
            struct node *seq = new_node(N_SEQ);
            seq->a = list;
            seq->b = n;
            list = seq;
        } else {
            list = n;
        }
    }
    if (!list) return fail("a command is missing");
    return list;
}

/* ---- expansion ---------------------------------------------------------------- */
/* A word becomes fields. While it is being built, every character has a
 * flag: quoted or not. Only unquoted blanks split and only unquoted * ? [
 * are patterns. */
struct field { char *s, *q; int n, cap, started; };
struct fields { char **v; int n, cap; };

static void field_put(struct field *f, char c, int quoted) {
    if (f->n + 1 >= f->cap) {
        int cap = f->cap ? f->cap * 2 : 32;
        char *s = alloc((size_t)cap), *q = alloc((size_t)cap);
        if (f->n) { memcpy(s, f->s, (size_t)f->n); memcpy(q, f->q, (size_t)f->n); }
        f->s = s; f->q = q; f->cap = cap;
    }
    f->s[f->n] = c;
    f->q[f->n++] = (char)quoted;
    f->started = 1;
}

static void fields_add(struct fields *fs, char *s) {
    if (fs->n + 1 >= fs->cap) {
        int cap = fs->cap ? fs->cap * 2 : 16;
        char **v = alloc(sizeof(char *) * (size_t)cap);
        if (fs->n) memcpy(v, fs->v, sizeof(char *) * (size_t)fs->n);
        fs->v = v; fs->cap = cap;
    }
    fs->v[fs->n++] = s;
    fs->v[fs->n] = 0;
}

/* Does name match the pattern p[0..n)? q marks the quoted characters. */
static int match(const char *p, const char *q, int n, const char *name) {
    if (n == 0) return *name == 0;
    if (!q[0] && p[0] == '*') {
        for (;; name++) {
            if (match(p + 1, q + 1, n - 1, name)) return 1;
            if (!*name) return 0;
        }
    }
    if (!*name) return 0;
    if (!q[0] && p[0] == '?') return match(p + 1, q + 1, n - 1, name + 1);
    if (!q[0] && p[0] == '[') {
        int i = 1, neg = 0, hit = 0;
        if (i < n && (p[i] == '!' || p[i] == '^')) { neg = 1; i++; }
        int first = i;
        for (; i < n && (p[i] != ']' || i == first); i++) {
            if (i + 2 < n && p[i + 1] == '-' && p[i + 2] != ']') {
                if (*name >= p[i] && *name <= p[i + 2]) hit = 1;
                i += 2;
            } else if (*name == p[i]) {
                hit = 1;
            }
        }
        if (i < n) return hit != neg && match(p + i + 1, q + i + 1, n - i - 1, name + 1);
        /* no closing bracket: an ordinary character */
    }
    return p[0] == *name && match(p + 1, q + 1, n - 1, name + 1);
}

static int by_name(const void *a, const void *b) {
    return strcmp(*(char *const *)a, *(char *const *)b);
}

/* The names that match a pattern, one part of the path at a time: so far
 * holds the parts already settled, p[0..n) is the rest of the pattern. */
static void glob(const char *sofar, const char *p, const char *q, int n, struct fields *out) {
    int len = 0, wild = 0;
    while (len < n && p[len] != '/') {
        if (!q[len] && (p[len] == '*' || p[len] == '?' || p[len] == '[')) wild = 1;
        len++;
    }
    int last = len == n;
    size_t slen = strlen(sofar);
    if (!wild) {
        char *next = alloc(slen + (size_t)len + 2);
        memcpy(next, sofar, slen);
        memcpy(next + slen, p, (size_t)len);
        next[slen + (size_t)len] = 0;
        if (last) {
            struct stat st;
            if (stat(next, &st) == 0) fields_add(out, next);
            return;
        }
        strcat(next, "/");
        glob(next, p + len + 1, q + len + 1, n - len - 1, out);
        return;
    }
    DIR *d = opendir(slen ? sofar : ".");
    struct direntry *e;
    while (d && (e = readdir(d)) != 0) {
        if (e->d_name[0] == '.' && p[0] != '.') continue;
        if (!match(p, q, len, e->d_name)) continue;
        char *next = alloc(slen + strlen(e->d_name) + 2);
        memcpy(next, sofar, slen);
        strcpy(next + slen, e->d_name);
        if (last) { fields_add(out, next); continue; }
        strcat(next, "/");
        glob(next, p + len + 1, q + len + 1, n - len - 1, out);
    }
    if (d) closedir(d);
}

/* The field is finished: add it, or the names it matches as a pattern. */
static void field_done(struct field *f, struct fields *out) {
    if (!f->started) return;
    int pattern = 0;
    for (int i = 0; i < f->n; i++)
        if (!f->q[i] && (f->s[i] == '*' || f->s[i] == '?' || f->s[i] == '[')) pattern = 1;
    /* A field can be there and empty ("" or "$EMPTY"): then nothing was
     * ever put into it and it has no buffer yet. */
    if (!f->s) { fields_add(out, save("", 0)); memset(f, 0, sizeof *f); return; }
    f->s[f->n] = 0;
    int before = out->n;
    if (pattern) {
        glob("", f->s, f->q, f->n, out);
        qsort(out->v + before, (size_t)(out->n - before), sizeof(char *), by_name);
    }
    if (out->n == before) fields_add(out, save(f->s, (size_t)f->n));
    memset(f, 0, sizeof *f);
}

static int run_string(const char *text);

/* What a command prints, without the newlines at its end. */
static char *substitute(const char *cmd) {
    int fds[2], n = 0, cap = 256, k;
    char *buf = alloc((size_t)cap);
    if (pipe(fds) < 0) return "";
    fflush(0);
    int pid = fork();
    if (pid == 0) {
        subshell = 1;
        interactive = 0;
        dup2(fds[1], 1);
        close(fds[0]); close(fds[1]);
        exit(run_string(cmd));
    }
    close(fds[1]);
    while (pid > 0 && (k = read(fds[0], buf + n, (size_t)(cap - n - 1))) > 0) {
        n += k;
        if (n + 1 >= cap) {
            char *nb = alloc((size_t)cap * 2);
            memcpy(nb, buf, (size_t)n);
            buf = nb;
            cap *= 2;
        }
    }
    close(fds[0]);
    if (pid > 0) {
        int st;
        wait(pid, &st, 0);
        last_status = WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st);
    }
    while (n && buf[n - 1] == '\n') n--;
    buf[n] = 0;
    return buf;
}

/* The text of an expansion goes into the field: as it is when quoted,
 * split at blanks when not. */
static void put_value(struct field *f, struct fields *out, const char *v, int quoted) {
    for (; *v; v++) {
        if (!quoted && (*v == ' ' || *v == '\t' || *v == '\n')) field_done(f, out);
        else field_put(f, *v, quoted);
    }
}

/* $((...)): whole numbers, + - * / %, comparisons, parentheses, variables
 * by name with or without the $. */
static const char *ap;          /* where the evaluator is */
static int arith_error;
static long arith_expr(int level);

static long arith_atom(void) {
    while (*ap == ' ') ap++;
    if (*ap == '(') {
        ap++;
        long v = arith_expr(0);
        while (*ap == ' ') ap++;
        if (*ap == ')') ap++; else arith_error = 1;
        return v;
    }
    if (*ap == '-') { ap++; return -arith_atom(); }
    if (*ap == '!') { ap++; return !arith_atom(); }
    if (isdigit((unsigned char)*ap)) return strtol(ap, (char **)&ap, 0);
    if (*ap == '$') ap++;
    char name[64];
    int n = 0;
    while ((isalnum((unsigned char)*ap) || *ap == '_') && n < (int)sizeof name - 1) name[n++] = *ap++;
    name[n] = 0;
    if (!n) { arith_error = 1; return 0; }
    const char *v = isdigit((unsigned char)name[0]) ? (atoi(name) < nparams ? params[atoi(name)] : "") : getvar(name);
    return v ? strtol(v, 0, 0) : 0;
}

/* level 0: comparisons; 1: + -; 2: * / % */
static long arith_expr(int level) {
    long v = level == 2 ? arith_atom() : arith_expr(level + 1);
    for (;;) {
        while (*ap == ' ') ap++;
        char op = *ap, op2 = op ? ap[1] : 0;
        if (level == 2 && (op == '*' || op == '/' || op == '%')) {
            ap++;
            long r = arith_atom();
            if (op != '*' && r == 0) { arith_error = 2; r = 1; }
            v = op == '*' ? v * r : op == '/' ? v / r : v % r;
        } else if (level == 1 && (op == '+' || op == '-')) {
            ap++;
            long r = arith_expr(2);
            v = op == '+' ? v + r : v - r;
        } else if (level == 0 && (op == '<' || op == '>' || ((op == '=' || op == '!') && op2 == '='))) {
            ap += op2 == '=' ? 2 : 1;
            long r = arith_expr(1);
            v = op == '<' ? (op2 == '=' ? v <= r : v < r) : op == '>' ? (op2 == '=' ? v >= r : v > r)
                                                          : op == '=' ? v == r : v != r;
        } else {
            return v;
        }
    }
}

static long arith(const char *text) {
    ap = text;
    arith_error = 0;
    long v = arith_expr(0);
    while (*ap == ' ') ap++;
    if (*ap) arith_error = 1;
    if (arith_error) fprintf(stderr, "sh: $((%s)): %s\n", text, arith_error == 2 ? "division by zero" : "cannot work that out");
    return arith_error ? 0 : v;
}

/* s points after a '$'. Returns the first character after the expansion. */
static const char *dollar(const char *s, struct field *f, struct fields *out, int quoted) {
    char num[16], name[64];
    const char *v = 0;
    if (*s == '(') {
        int depth = 0;
        const char *e = s;
        for (; *e; e++) {
            if (*e == '(') depth++;
            else if (*e == ')' && --depth == 0) break;
        }
        if (s[1] == '(' && e > s + 2 && e[-1] == ')') {
            snprintf(num, sizeof num, "%ld", arith(save(s + 2, (size_t)(e - s - 3))));
            put_value(f, out, num, 1);
        } else {
            put_value(f, out, substitute(save(s + 1, (size_t)(e - s - 1))), quoted);
            if (quoted) f->started = 1;
        }
        return *e ? e + 1 : e;
    }
    if (*s == '?' || *s == '$' || *s == '!' || *s == '#') {
        snprintf(num, sizeof num, "%d", *s == '?' ? last_status : *s == '$' ? getpid() : *s == '!' ? last_bg
                                                                                         : nparams - 1);
        put_value(f, out, num, 1);
        return s + 1;
    }
    if (*s == '*' || *s == '@') {
        for (int i = 1; i < nparams; i++) {
            if (i > 1) { if (quoted && *s == '*') field_put(f, ' ', 1); else field_done(f, out); }
            put_value(f, out, params[i], quoted);
            if (quoted && *s == '@') f->started = 1;
        }
        return s + 1;
    }
    if (isdigit((unsigned char)*s)) {
        int i = *s - '0';
        put_value(f, out, i < nparams ? params[i] : "", quoted);
        if (quoted) f->started = 1;
        return s + 1;
    }
    int braces = *s == '{', n = 0;
    if (braces) s++;
    while ((isalnum((unsigned char)*s) || *s == '_') && n < (int)sizeof name - 1) name[n++] = *s++;
    name[n] = 0;
    if (braces && *s == '}') s++;
    if (!n) { field_put(f, '$', 1); return s; }
    v = getvar(name);
    put_value(f, out, v ? v : "", quoted);
    if (quoted) f->started = 1;
    return s;
}

static void expand(const char *w, struct fields *out) {
    struct field f;
    memset(&f, 0, sizeof f);
    while (*w) {
        if (*w == '\\') {
            if (w[1]) field_put(&f, w[1], 1);
            w += w[1] ? 2 : 1;
        } else if (*w == '\'') {
            f.started = 1;
            for (w++; *w && *w != '\''; w++) field_put(&f, *w, 1);
            if (*w) w++;
        } else if (*w == '"') {
            f.started = 1;
            for (w++; *w && *w != '"'; ) {
                if (*w == '\\' && (w[1] == '"' || w[1] == '\\' || w[1] == '$')) { field_put(&f, w[1], 1); w += 2; }
                else if (*w == '$') w = dollar(w + 1, &f, out, 1);
                else field_put(&f, *w++, 1);
            }
            if (*w) w++;
        } else if (*w == '$') {
            w = dollar(w + 1, &f, out, 0);
        } else {
            field_put(&f, *w++, 0);
        }
    }
    field_done(&f, out);
}

/* A word that must stay one word: a redirection's file, a for's name. */
static char *expand_one(const char *w) {
    struct fields fs = { 0, 0, 0 };
    expand(w, &fs);
    return fs.n == 1 ? fs.v[0] : 0;
}

/* ---- jobs --------------------------------------------------------------------- */
#define NJOBS 16
static struct job { int pid; char *text; } jobs[NJOBS];

static const char *signal_name(int sig) {
    switch (sig) {
    case SIGINT:  return "Interrupt";
    case SIGILL:  return "Illegal instruction";
    case SIGTRAP: return "Trap";
    case SIGBUS:  return "Bus error";
    case SIGKILL: return "Killed";
    case SIGSEGV: return "Segmentation fault";
    case SIGPIPE: return "Broken pipe";
    case SIGTERM: return "Terminated";
    default:      return "Signal";
    }
}

static int status_of(int st) {
    return WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st);
}

/* A background job has ended: say so, forget it. */
static void job_ended(int j, int st) {
    if (interactive) {
        if (WIFSIGNALED(st)) fprintf(stderr, "[%d] %s  %s\n", j + 1, signal_name(WTERMSIG(st)), jobs[j].text);
        else if (WEXITSTATUS(st)) fprintf(stderr, "[%d] Exit %d  %s\n", j + 1, WEXITSTATUS(st), jobs[j].text);
        else fprintf(stderr, "[%d] Done  %s\n", j + 1, jobs[j].text);
    }
    free(jobs[j].text);
    jobs[j].pid = 0;
}

static void reap_jobs(void) {
    int st, pid;
    while ((pid = wait(-1, &st, WNOHANG)) > 0)
        for (int j = 0; j < NJOBS; j++)
            if (jobs[j].pid == pid) job_ended(j, st);
}

/* Wait for a process in the foreground group pgid. */
static int wait_fg(int pid, int pgid, int report) {
    int st = 0;
    if (interactive && !subshell) consctl(CONS_SETFG, pgid);
    if (wait(pid, &st, 0) < 0) st = 127 << 8;
    if (interactive && !subshell) {
        consctl(CONS_SETFG, shell_pgid);
        if (WIFSIGNALED(st)) {
            /* It may have left the console in raw mode, and what was
             * typed at it is not for us. */
            consctl(CONS_SETMODE, 0);
        }
    }
    if (report && WIFSIGNALED(st) && WTERMSIG(st) != SIGINT && WTERMSIG(st) != SIGPIPE)
        fprintf(stderr, "%s\n", signal_name(WTERMSIG(st)));
    return status_of(st);
}

static int job_arg(const char *arg) {
    int j = -1;
    if (!arg) {
        for (int i = 0; i < NJOBS; i++)
            if (jobs[i].pid) j = i;
    } else if (arg[0] == '%' && atoi(arg + 1) >= 1 && atoi(arg + 1) <= NJOBS && jobs[atoi(arg + 1) - 1].pid) {
        j = atoi(arg + 1) - 1;
    }
    return j;
}

/* ---- running ------------------------------------------------------------------ */
static int run(struct node *n);

/* Control-C ends the programs in front, but a loop of the shell's own
 * (while true; do :; done) has no program in it: so the shell asks the
 * console, on its way round, whether the key was pressed. */
static int interrupted(void) {
    if (!stopped && interactive && !subshell && consctl(CONS_INTR, 0) == 1) stopped = 1;
    return stopped;
}

static int redirect(struct redir *r) {
    for (; r; r = r->next) {
        int fd;
        if (r->dup >= 0) {
            fd = r->dup;
        } else {
            char *path = expand_one(r->target);
            if (!path) { fprintf(stderr, "sh: %s: not one file name\n", r->target); return -1; }
            fd = open(path, r->in ? O_RDONLY : O_WRONLY | O_CREAT | (r->append ? O_APPEND : O_TRUNC));
            if (fd < 0) { fprintf(stderr, "sh: cannot open %s\n", path); return -1; }
        }
        fflush(0);
        if (fd != r->fd && dup2(fd, r->fd) < 0) { fprintf(stderr, "sh: cannot redirect\n"); return -1; }
        if (r->dup < 0 && fd != r->fd) close(fd);
    }
    return 0;
}

static int run_file(const char *path, char **argv, int argc);

static int number(const char *s, int *v) {
    char *end;
    *v = (int)strtol(s, &end, 10);
    return *s && !*end;
}

/* test and [: files (-e -f -d -s), strings (-z -n = !=), numbers (-eq -ne
 * -lt -le -gt -ge), ! in front. */
static int builtin_test(char **argv, int argc) {
    int neg = 0, r = 2, a, b;
    struct stat st;
    if (strcmp(argv[0], "[") == 0) {
        if (strcmp(argv[argc - 1], "]") != 0) { fprintf(stderr, "sh: [: missing ]\n"); return 2; }
        argc--;
    }
    argv++; argc--;
    while (argc && strcmp(argv[0], "!") == 0) { neg = !neg; argv++; argc--; }
    if (argc == 0) r = 1;
    else if (argc == 1) r = argv[0][0] == 0;
    else if (argc == 2) {
        const char *op = argv[0], *x = argv[1];
        if (!strcmp(op, "-z")) r = x[0] != 0;
        else if (!strcmp(op, "-n")) r = x[0] == 0;
        else if (!strcmp(op, "-e")) r = stat(x, &st) < 0;
        else if (!strcmp(op, "-f")) r = stat(x, &st) < 0 || st.type != T_FILE;
        else if (!strcmp(op, "-d")) r = stat(x, &st) < 0 || st.type != T_DIR;
        else if (!strcmp(op, "-s")) r = stat(x, &st) < 0 || st.size == 0;
    } else if (argc == 3) {
        const char *x = argv[0], *op = argv[1], *y = argv[2];
        if (!strcmp(op, "=")) r = strcmp(x, y) != 0;
        else if (!strcmp(op, "!=")) r = strcmp(x, y) == 0;
        else if (number(x, &a) && number(y, &b)) {
            if (!strcmp(op, "-eq")) r = !(a == b);
            else if (!strcmp(op, "-ne")) r = !(a != b);
            else if (!strcmp(op, "-lt")) r = !(a < b);
            else if (!strcmp(op, "-le")) r = !(a <= b);
            else if (!strcmp(op, "-gt")) r = !(a > b);
            else if (!strcmp(op, "-ge")) r = !(a >= b);
        }
    }
    if (r == 2) { fprintf(stderr, "sh: test: cannot make sense of that\n"); return 2; }
    return neg ? !r : r;
}

static const char *builtins[] = { ":", "true", "false", "cd", "exit", "pwd", "echo", "test", "[", "read", "shift",
                                  "unset", "export", "jobs", "fg", "wait", "kill", ".", "break", "continue",
                                  "help", 0 };

static int is_builtin(const char *name) {
    for (int i = 0; builtins[i]; i++)
        if (strcmp(builtins[i], name) == 0) return 1;
    return 0;
}

static int builtin(char **argv, int argc) {
    const char *c = argv[0];
    int st, j;
    if (!strcmp(c, ":") || !strcmp(c, "true")) return 0;
    if (!strcmp(c, "export")) {
        /* export NAME or NAME=value; alone, the environment as it stands. */
        for (int i = 1; i < argc; i++) {
            char *eq = strchr(argv[i], '=');
            if (eq == argv[i]) { fprintf(stderr, "export: %s: not a name\n", argv[i]); return 1; }
            if (eq) { *eq = 0; setvar(argv[i], eq + 1); }
            exportvar(argv[i]);
            if (eq) *eq = '=';
        }
        if (argc == 1)
            for (char **e = environ; e && *e; e++) printf("export %s\n", *e);
        return 0;
    }
    if (!strcmp(c, "false")) return 1;
    if (!strcmp(c, "test") || !strcmp(c, "[")) return builtin_test(argv, argc);
    if (!strcmp(c, "cd")) {
        const char *dir = argc > 1 ? argv[1] : "/";
        if (chdir(dir) < 0) { fprintf(stderr, "cd: %s: no such directory\n", dir); return 1; }
        return 0;
    }
    if (!strcmp(c, "exit")) {
        fflush(0);
        exit(argc > 1 ? atoi(argv[1]) : last_status);
    }
    if (!strcmp(c, "pwd")) {
        char buf[128];
        if (!getcwd(buf, sizeof buf)) { fprintf(stderr, "pwd: cannot tell\n"); return 1; }
        printf("%s\n", buf);
        return 0;
    }
    if (!strcmp(c, "echo")) {
        int i = 1, nl = 1;
        if (argc > 1 && !strcmp(argv[1], "-n")) { nl = 0; i = 2; }
        for (; i < argc; i++) printf("%s%s", argv[i], i + 1 < argc ? " " : "");
        if (nl) putchar('\n');
        fflush(stdout);
        return 0;
    }
    if (!strcmp(c, "read")) {
        /* One line, a character at a time: what follows it in a pipe or a
         * file belongs to whoever reads next. */
        char line[256];
        int n = 0, got = 0;
        char ch;
        fflush(stdout);
        while (read(0, &ch, 1) == 1) {
            got = 1;
            if (ch == '\n') break;
            if (n < (int)sizeof line - 1) line[n++] = ch;
        }
        line[n] = 0;
        char *p = line;
        for (int i = 1; i < argc; i++) {
            while (*p == ' ' || *p == '\t') p++;
            char *e = i + 1 < argc ? p + strcspn(p, " \t") : p + strlen(p);
            char keep = *e;
            *e = 0;
            setvar(argv[i], p);
            *e = keep;
            p = e;
        }
        return got ? 0 : 1;
    }
    if (!strcmp(c, "shift")) {
        if (nparams > 1) {
            for (int i = 1; i + 1 < nparams; i++) params[i] = params[i + 1];
            nparams--;
        }
        return 0;
    }
    if (!strcmp(c, "unset")) {
        for (int i = 1; i < argc; i++) unsetvar(argv[i]);
        return 0;
    }
    if (!strcmp(c, "break") || !strcmp(c, "continue")) {
        if (!loop_depth) { fprintf(stderr, "sh: %s: not in a loop\n", c); return 1; }
        if (c[0] == 'b') loop_break = 1; else loop_continue = 1;
        return 0;
    }
    if (!strcmp(c, "jobs")) {
        reap_jobs();
        for (j = 0; j < NJOBS; j++)
            if (jobs[j].pid) printf("[%d] Running  %s\n", j + 1, jobs[j].text);
        return 0;
    }
    if (!strcmp(c, "fg")) {
        if ((j = job_arg(argv[1])) < 0) { fprintf(stderr, "fg: no such job\n"); return 1; }
        printf("%s\n", jobs[j].text);
        fflush(stdout);
        int pid = jobs[j].pid;
        free(jobs[j].text);
        jobs[j].pid = 0;
        return wait_fg(pid, pid, 1);
    }
    if (!strcmp(c, "wait")) {
        if (argc > 1) {
            if ((j = job_arg(argv[1])) < 0) return 127;
            if (wait(jobs[j].pid, &st, 0) < 0) return 127;
            job_ended(j, st);
            return status_of(st);
        }
        for (j = 0; j < NJOBS; j++)
            if (jobs[j].pid && wait(jobs[j].pid, &st, 0) > 0) job_ended(j, st);
        return 0;
    }
    if (!strcmp(c, "kill")) {
        int sig = SIGTERM, i = 1, r = 0;
        if (argc > 1 && argv[1][0] == '-') { sig = atoi(argv[1] + 1); i = 2; }
        if (i >= argc) { fprintf(stderr, "usage: kill [-SIGNAL] PID|%%JOB ...\n"); return 2; }
        for (; i < argc; i++) {
            int ok;
            if (argv[i][0] == '%') {
                ok = (j = job_arg(argv[i])) >= 0 && killpg(jobs[j].pid, sig) == 0;
                /* A process that is signalled dies when it next runs.
                 * Let the job run now and take it in, so that whether
                 * its end is reported before the next prompt does not
                 * depend on the moment (it did: on the reference model
                 * the report came one command later than on the RTL).
                 * Not for ever: it may have refused the signal. */
                for (int tries = 0; ok && sig && tries < 5 && jobs[j].pid; tries++) {
                    int pid = jobs[j].pid;
                    if (wait(pid, &st, WNOHANG) == pid) job_ended(j, st);
                    else sleep(1);
                }
            } else ok = kill(atoi(argv[i]), sig) == 0;
            if (!ok) { fprintf(stderr, "kill: %s: no such process\n", argv[i]); r = 1; }
        }
        return r;
    }
    if (!strcmp(c, ".")) {
        if (argc < 2) return 2;
        char **old = params;
        int oldn = nparams, r;
        r = run_file(argv[1], argv + 1, argc - 1);
        params = old;
        nparams = oldn;
        return r;
    }
    if (!strcmp(c, "help")) {
        printf("Built into the shell:");
        for (int i = 0; builtins[i]; i++) printf(" %s", builtins[i]);
        printf("\nPrograms are in /bin (try: ls /bin). A command line can use\n"
               "  a | b    a ; b    a && b    a || b    a &    < file  > file  >> file  2> file\n"
               "  NAME=value  $NAME  $(command)  'as it is'  \"with $NAME\"  *.txt\n"
               "  if ...; then ...; else ...; fi    while ...; do ...; done    for x in ...; do ...; done\n"
               "Control-C ends the command in front, control-D at the prompt leaves the shell.\n");
        return 0;
    }
    return 127;
}

/* In a child: become the program, or the script if the file is one. */
static void exec_program(char **argv, int argc) {
    char path[128];
    const char *dirs = getvar("PATH");
    fflush(0);
    if (strchr(argv[0], '/')) {
        snprintf(path, sizeof path, "%s", argv[0]);
        exec(path, argv);
    } else {
        if (!dirs) dirs = "/bin";
        while (*dirs) {
            size_t n = strcspn(dirs, ":");
            struct stat st;
            snprintf(path, sizeof path, "%.*s/%s", (int)n, dirs, argv[0]);
            if (stat(path, &st) == 0 && st.type == T_FILE) { exec(path, argv); break; }
            dirs += n + (dirs[n] == ':');
            path[0] = 0;
        }
        if (!path[0]) {
            /* Not on the disk; the kernel may have it built in. */
            exec(argv[0], argv);
            fprintf(stderr, "sh: %s: not found\n", argv[0]);
            _exit(127);
        }
    }
    /* Not a program the kernel can load. A text file is a script. */
    int fd = open(path, O_RDONLY);
    char magic[4] = "";
    if (fd < 0) { fprintf(stderr, "sh: %s: not found\n", argv[0]); _exit(127); }
    int n = read(fd, magic, 4);
    close(fd);
    if (n == 4 && memcmp(magic, "\177ELF", 4) == 0) { fprintf(stderr, "sh: %s: cannot run it\n", argv[0]); _exit(126); }
    interactive = 0;
    subshell = 1;
    exit(run_file(path, argv, argc));
}

static int is_assignment(const char *w) {
    const char *eq = strchr(w, '=');
    if (!eq || eq == w || isdigit((unsigned char)w[0])) return 0;
    for (const char *s = w; s < eq; s++)
        if (!isalnum((unsigned char)*s) && *s != '_') return 0;
    return 1;
}

/* A simple command. in_child: this process exists only to run it. */
static int run_command(struct node *n, int in_child) {
    struct fields fs = { 0, 0, 0 };
    int first = 0;
    /* NAME=value words in front set variables. */
    for (; first < n->nwords && is_assignment(n->words[first]); first++) {
        char *eq = strchr(n->words[first], '=');
        char *name = save(n->words[first], (size_t)(eq - n->words[first]));
        struct fields v = { 0, 0, 0 };
        expand(eq + 1, &v);
        /* The value is not split: join what expansion made of it. */
        size_t len = 1;
        for (int i = 0; i < v.n; i++) len += strlen(v.v[i]) + 1;
        char *val = alloc(len);
        val[0] = 0;
        for (int i = 0; i < v.n; i++) { if (i) strcat(val, " "); strcat(val, v.v[i]); }
        setvar(name, val);
    }
    for (int i = first; i < n->nwords; i++) expand(n->words[i], &fs);
    if (fs.n == 0) {
        if (!n->redirs) return 0;
        /* Only redirections: "> file" makes or empties the file. */
        int pid = in_child ? 0 : fork();
        if (pid == 0) _exit(redirect(n->redirs) < 0 ? 1 : 0);
        return pid < 0 ? 1 : wait_fg(pid, shell_pgid, 0);
    }
    if (is_builtin(fs.v[0])) {
        if (in_child) {
            if (redirect(n->redirs) < 0) return 1;
            return builtin(fs.v, fs.n);
        }
        /* In the shell itself, so that cd and the like have their effect;
         * the files it redirects are put back afterwards. */
        int saved[3] = { -1, -1, -1 }, r;
        fflush(0);
        for (struct redir *rd = n->redirs; rd; rd = rd->next)
            if (rd->fd < 3 && saved[rd->fd] < 0) saved[rd->fd] = dup(rd->fd);
        r = redirect(n->redirs) < 0 ? 1 : builtin(fs.v, fs.n);
        fflush(0);
        for (int fd = 0; fd < 3; fd++)
            if (saved[fd] >= 0) { dup2(saved[fd], fd); close(saved[fd]); }
        return r;
    }
    if (in_child) {
        if (redirect(n->redirs) < 0) _exit(1);
        exec_program(fs.v, fs.n);
    }
    fflush(0);
    int pid = fork();
    if (pid < 0) { fprintf(stderr, "sh: cannot fork\n"); return 1; }
    if (pid == 0) {
        if (interactive && !subshell) { setpgid(0, 0); sigign(0); }
        if (redirect(n->redirs) < 0) _exit(1);
        exec_program(fs.v, fs.n);
    }
    if (interactive && !subshell) setpgid(pid, pid);
    return wait_fg(pid, pid, 1);
}

/* In a child that exists for this node only. */
static void run_in_child(struct node *n) {
    int r = n->type == N_CMD ? run_command(n, 1) : run(n);
    exit(r);
}

static int run_pipeline(struct node *n) {
    int pids[16], in = -1, pgid = 0, r = 0;
    fflush(0);
    for (int i = 0; i < n->ncmds; i++) {
        int fds[2] = { -1, -1 };
        if (i + 1 < n->ncmds && pipe(fds) < 0) { fprintf(stderr, "sh: cannot make a pipe\n"); fds[1] = -1; }
        pids[i] = fork();
        if (pids[i] == 0) {
            if (interactive && !subshell) { setpgid(0, pgid); sigign(0); }
            subshell = 1;
            if (in >= 0) { dup2(in, 0); close(in); }
            if (fds[1] >= 0) { dup2(fds[1], 1); close(fds[1]); close(fds[0]); }
            run_in_child(n->cmds[i]);
        }
        if (pids[i] > 0 && interactive && !subshell) {
            /* The group is in front from its first process on: control-C
             * must not find the shell there while the rest is started. */
            if (!pgid) { pgid = pids[i]; consctl(CONS_SETFG, pgid); }
            setpgid(pids[i], pgid);
        }
        if (in >= 0) close(in);
        if (fds[1] >= 0) close(fds[1]);
        in = fds[0];
    }
    if (in >= 0) close(in);
    for (int i = 0; i < n->ncmds; i++)
        if (pids[i] > 0) r = wait_fg(pids[i], pgid ? pgid : shell_pgid, i == n->ncmds - 1);
    return r;
}

static int run(struct node *n) {
    int r = 0;
    switch (n->type) {
    case N_CMD:  r = run_command(n, 0); break;
    case N_PIPE: r = run_pipeline(n); break;
    case N_SEQ:
        r = run(n->a);
        if (!loop_break && !loop_continue && !stopped) r = run(n->b);
        break;
    case N_AND:
        r = run(n->a);
        if (r == 0 && !loop_break && !loop_continue) r = run(n->b);
        break;
    case N_OR:
        r = run(n->a);
        if (r != 0 && !loop_break && !loop_continue) r = run(n->b);
        break;
    case N_BG: {
        int j = 0;
        while (j < NJOBS && jobs[j].pid) j++;
        if (j == NJOBS) { fprintf(stderr, "sh: too many jobs\n"); return 1; }
        fflush(0);
        int pid = fork();
        if (pid < 0) { fprintf(stderr, "sh: cannot fork\n"); return 1; }
        if (pid == 0) {
            if (interactive && !subshell) { setpgid(0, 0); sigign(0); }
            subshell = 1;
            exit(run(n->a));
        }
        if (interactive && !subshell) setpgid(pid, pid);
        jobs[j].pid = pid;
        jobs[j].text = strdup(n->text);
        last_bg = pid;
        if (interactive) fprintf(stderr, "[%d] %d\n", j + 1, pid);
        r = 0;
        break;
    }
    case N_IF:
        last_status = run(n->a);
        if (last_status == 0) r = run(n->b);
        else if (n->c) r = run(n->c);
        break;
    case N_WHILE:
        loop_depth++;
        while (!loop_break && !interrupted()) {
            struct chunk *mark = arena;
            int c = run(n->a);
            if (c == 0 && !loop_break) r = run(n->b);
            loop_continue = 0;
            release(mark);
            if (c != 0) break;
        }
        loop_break = 0;
        loop_depth--;
        break;
    case N_FOR: {
        struct fields fs = { 0, 0, 0 };
        for (int i = 0; i < n->nwords; i++) expand(n->words[i], &fs);
        loop_depth++;
        for (int i = 0; i < fs.n && !loop_break && !interrupted(); i++) {
            struct chunk *mark = arena;
            setvar(n->var, fs.v[i]);
            r = run(n->b);
            loop_continue = 0;
            release(mark);
        }
        loop_break = 0;
        loop_depth--;
        break;
    }
    }
    if (stopped) r = 130;
    last_status = r;
    return r;
}

/* Parse text and run it. Returns -1 if it is not a complete command yet. */
static int run_text(const char *text) {
    struct chunk *mark = arena;
    const char *old_src = src;
    struct token old_tok = tok;
    src = text;
    incomplete = syntax_error = 0;
    next_token();
    while (tok.type == T_NL || tok.type == T_SEMI) next_token();
    int r = last_status;
    if (tok.type != T_EOF || incomplete) {
        struct node *n = parse_list();
        if (n && tok.type != T_EOF && !incomplete) fail("unexpected word");
        if (incomplete) r = -1;
        else if (!n || syntax_error) r = last_status = 2;
        else {
            if (interactive && !subshell) consctl(CONS_INTR, 0);    /* an old control-C is not for this command */
            r = run(n);
            if (stopped) consctl(CONS_SETMODE, 0);      /* the empty line the console made of the key */
            stopped = 0;
        }
    }
    release(mark);
    src = old_src;
    tok = old_tok;
    return r;
}

static int run_string(const char *text) {
    int r = run_text(text);
    if (r < 0) { fprintf(stderr, "sh: syntax error: the command is not complete\n"); r = 2; }
    return r;
}

/* Commands from a file, a complete one at a time. */
static int run_stream(FILE *f) {
    char line[512], *text = 0;
    size_t len = 0;
    for (;;) {
        if (interactive) {
            reap_jobs();
            const char *ps = len ? "> " : getvar("PS1");
            fputs(ps ? ps : "$ ", stderr);
        }
        if (!fgets(line, sizeof line, f)) break;
        size_t n = strlen(line);
        text = realloc(text, len + n + 1);
        memcpy(text + len, line, n + 1);
        len += n;
        /* A line longer than the buffer (or than the console lets through
         * at once) comes in pieces: nothing is run before its end. */
        if (text[len - 1] != '\n' && !feof(f)) continue;
        if (run_text(text) < 0) continue;       /* not complete: read on */
        len = 0;
    }
    if (len) fprintf(stderr, "sh: syntax error: the input ends in the middle of a command\n");
    free(text);
    return last_status;
}

static int run_file(const char *path, char **argv, int argc) {
    FILE *f = fopen(path, "r");
    if (!f) { fprintf(stderr, "sh: cannot open %s\n", path); return 127; }
    params = argv;
    nparams = argc;
    int was = interactive;
    interactive = 0;
    int r = run_stream(f);
    interactive = was;
    fclose(f);
    return r;
}

int main(int argc, char **argv) {
    params = argv;
    nparams = 1;
    shell_pgid = getpid();
    /* What we were given is ours to pass on. init gives nothing: then
     * this is the first shell, and it says where programs are. */
    for (char **e = environ; e && *e; e++) {
        char *eq = strchr(*e, '=');
        if (!eq || eq == *e) continue;
        char *name = strdup(*e);
        name[eq - *e] = 0;
        setvar(name, eq + 1);
        exportvar(name);
        free(name);
    }
    if (!getvar("PATH")) { setvar("PATH", "/bin"); exportvar("PATH"); }
    if (argc >= 3 && strcmp(argv[1], "-c") == 0) {
        if (argc > 3) { params = argv + 3; nparams = argc - 3; }    /* sh -c COMMANDS $0 $1 ... */
        return run_string(argv[2]);
    }
    if (argc >= 2) return run_file(argv[1], argv + 1, argc - 1);
    /* Commands from the standard input. With a console behind it, this is
     * a session: a group of our own, and control-C is not for us. */
    interactive = isatty(0);
    if (interactive) {
        setpgid(0, 0);
        sigign(SIG_IGNORABLE);
        consctl(CONS_SETFG, shell_pgid);
    }
    run_stream(stdin);
    if (interactive) fputs("\n", stderr);
    return last_status;
}
