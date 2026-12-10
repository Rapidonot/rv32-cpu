/* rcc.h - shared declarations of rcc, this project's C compiler (ROADMAP X2).
 *
 * rcc reads one C file and writes RV32IM assembly for the GNU assembler
 * (ilp32 ABI: int, long and pointers are 32 bits, char is unsigned).
 * Three parts: lex.c turns the source into tokens and does the
 * preprocessing, parse.c builds a typed syntax tree, gen.c walks the tree
 * and writes code for a stack machine whose top is register a0. docs/CC.md
 * says what the compiler accepts and how it is tested.
 */
#ifndef RCC_H
#define RCC_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- tokens ---- */
enum { TK_IDENT, TK_PUNCT, TK_KEYWORD, TK_NUM, TK_STR, TK_CHAR, TK_EOF };

typedef struct Token Token;
struct Token {
    int kind;
    char *text;          /* the spelling (identifiers, punctuators, keywords) */
    int len;
    long long val;       /* TK_NUM, TK_CHAR */
    int is_unsigned;     /* TK_NUM: bit 0 unsigned, bit 1 long long, bit 2 float, bit 3 double
                            (val then holds the bits) */
    char *str;           /* TK_STR: the bytes, escapes resolved */
    int str_len;         /* without the terminating zero */
    char *file;
    int line;
    int bol;             /* first token on its line */
    int space;           /* white space before it (for # in macros) */
    char *hideset;       /* macros that must not expand this token: " name1 name2 " */
    Token *next;         /* preprocessing works on linked lists */
};

extern Token *toks;
extern int ntoks;

void tokenize_file(char *path);
void add_include_dir(char *dir);
void define_macro(char *name, char *body);

/* ---- types ---- */
enum { TY_VOID, TY_BOOL, TY_CHAR, TY_SHORT, TY_INT, TY_LLONG, TY_PTR, TY_ARRAY,
       TY_STRUCT, TY_UNION, TY_FUNC, TY_ENUM,
       TY_FLOAT };          /* float (size 4) and double (size 8), soft-float */

typedef struct Type Type;
typedef struct Member Member;

struct Member {
    Member *next;
    char *name;
    Type *ty;
    int offset;
};

struct Type {
    int kind;
    int size;
    int align;
    int is_unsigned;
    Type *base;          /* pointer, array: the element */
    int len;             /* array length; -1 when not yet known */
    Member *members;     /* struct, union */
    int complete;
    Type *ret;           /* function */
    Type **params;
    int nparams;
    int variadic;
    int old_style;       /* f() : arguments not checked */
};

extern Type *ty_void, *ty_bool, *ty_char, *ty_schar, *ty_uchar, *ty_short,
    *ty_ushort, *ty_int, *ty_uint, *ty_llong, *ty_ullong, *ty_float, *ty_double;

Type *pointer_to(Type *base);
Type *array_of(Type *base, int len);
int is_integer(Type *t);
int is_pointerish(Type *t);   /* pointer or array */
int is_scalar(Type *t);
int is64(Type *t);            /* long long */
int is_flonum(Type *t);       /* float or double */
int is8(Type *t);             /* a scalar of 8 bytes: long long or double (in a0:a1) */

/* ---- syntax tree ---- */
enum {
    ND_NUM, ND_VAR, ND_STR, ND_FUNCREF,
    ND_ADD, ND_SUB, ND_MUL, ND_DIV, ND_MOD, ND_AND, ND_OR, ND_XOR,
    ND_SHL, ND_SHR, ND_EQ, ND_NE, ND_LT, ND_LE,
    ND_LOGAND, ND_LOGOR, ND_NOT, ND_BITNOT, ND_NEG,
    ND_ASSIGN, ND_OPASSIGN, ND_PREINC, ND_POSTINC,
    ND_COND, ND_COMMA, ND_CALL, ND_DEREF, ND_ADDR, ND_MEMBER, ND_CAST,
    ND_STMTEXPR, ND_VA_START, ND_VA_ARG,
    /* statements */
    ND_BLOCK, ND_EXPR_STMT, ND_IF, ND_WHILE, ND_DO, ND_FOR, ND_SWITCH,
    ND_CASE, ND_BREAK, ND_CONTINUE, ND_RETURN, ND_GOTO, ND_LABEL,
    ND_ZERO,             /* fill a local object with zeros (initializers) */
    ND_NOP
};

typedef struct Obj Obj;
typedef struct Node Node;

struct Node {
    int kind;
    Type *ty;
    Token *tok;
    Node *lhs, *rhs, *cond, *then, *els, *init, *inc;
    Node *body;          /* block: first statement; next links them */
    Node *next;
    Node *args;          /* call */
    int nargs;
    long long val;       /* ND_NUM; ND_OPASSIGN: the operator; ND_PREINC: +1/-1 */
    Obj *var;            /* ND_VAR, ND_STR */
    Member *member;      /* ND_MEMBER */
    char *name;          /* ND_FUNCREF, ND_GOTO, ND_LABEL */
    Type *functy;        /* ND_CALL: the called function's type */
    int brk, cont;       /* labels of loops and switches */
    Node *cases;         /* switch: its case nodes, linked by next_case */
    Node *next_case;
    int label;           /* case: its label; default has is_default */
    int is_default;
    int has_default;
    int default_label;
};

struct Obj {
    Obj *next;
    char *name;
    Type *ty;
    int is_local;
    int offset;          /* local: from the frame pointer */
    int is_static;
    int is_extern;
    int is_def;          /* global: defined here (storage emitted) */
    int is_func;
    int align;           /* global: alignment asked for by __attribute__((aligned)) */
    /* global initial value: bytes plus relocations */
    unsigned char *init;
    struct Reloc *relocs;
    /* function */
    Obj *params;         /* function: its parameters, linked by next_param */
    Obj *next_param;
    int stack_param;     /* a parameter beyond the eighth, on the caller's stack */
    Obj *locals;
    Node *body;
    int stack_size;
    int calls_setjmp;    /* function: calls setjmp (gen.c keeps a save area) */
    int setjmp_save;     /* its offset from fp */
    int va_area;         /* variadic: where the first unnamed argument is, from fp - 32 */
    char *asm_name;      /* static locals get a unique name */
};

typedef struct Reloc Reloc;
struct Reloc {
    Reloc *next;
    int offset;
    char *label;
    long long addend;
};

extern Obj *globals;

Obj *parse(void);
int is_setjmp(char *name);
void codegen(Obj *prog, FILE *out);

/* ---- opt.c ---- */
extern int opt_level;                    /* 0: -O0, as gen.c writes it */
void opt_line(char *line);
void opt_flush(FILE *out, int fn);
void opt_begin(int save_base, int result_words); /* a function: where s1..s11 may be saved (0: nowhere);
                                                   how many of a0, a1 its result takes (0: void) */
void opt_local(int offset, int size, int is_unsigned);   /* a local that may be kept in a register */

/* ---- errors ---- */
void error(char *fmt, ...);
void error_tok(Token *tok, char *fmt, ...);
char *format(char *fmt, ...);
char *strndup_(char *s, int n);
/* malloc, calloc and realloc that stop with a message when memory runs out */
void *xmalloc(size_t n);
void *xcalloc(size_t n, size_t size);
void *xrealloc(void *p, size_t n);

#endif
