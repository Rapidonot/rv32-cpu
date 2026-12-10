/* The preprocessor: object-like and function-like macros, # and ##,
 * variadic macros, nested expansion, a macro not expanded inside itself,
 * #if with defined and arithmetic, #elif chains, #undef, __LINE__. */
#include "cctest.h"

#define N 10
#define SQ(x) ((x) * (x))
#define MAX(a, b) ((a) > (b) ? (a) : (b))
#define STR(x) #x
#define XSTR(x) STR(x)
#define CAT(a, b) a##b
#define SHOW(...) printf(__VA_ARGS__)
#define TWICE(f, x) f(f(x))
#define EMPTY
#define LEVEL 3

static int var12 = 112;

int main(void) {
    int foo = 5;
#define foo foo + 1
    printf("%d %d %d\n", N, SQ(N + 1), MAX(3, SQ(2)));
    printf("%s %s %s\n", STR(a + b), XSTR(N), STR("q\n"));
    printf("%d\n", CAT(var, 12));
    SHOW("%d %d\n", 1, 2);
    printf("%d\n", foo);
    printf("%d\n", TWICE(SQ, 3));
    EMPTY printf("empty\n");
#if LEVEL > 2 && defined(N)
    printf("level>2\n");
#elif LEVEL == 2
    printf("level2\n");
#else
    printf("low\n");
#endif
#ifdef UNDEFINED
    printf("wrong\n");
#elif !defined UNDEFINED
    printf("elif\n");
#endif
#undef N
#ifndef N
    printf("undef\n");
#endif
#if 0
#if 1
    printf("nested wrong\n");
#endif
#else
    printf("else\n");
#endif
#if (1 << 4) == 16 && -1 < 0 && 10 / 3 == 3 ? 1 : 0
    printf("arith\n");
#endif
    printf("line %d\n", __LINE__);
    return 0;
}
