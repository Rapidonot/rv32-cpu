/* Initializers of locals: what is not named must be zero even when the
 * stack held something else before (scribble() fills it first), for small
 * and large arrays, strings shorter than their array, structs and nested
 * aggregates with brace elision. */
#include "cctest.h"

struct mixed { char c; int i; short s; char d; };
struct outer { int a; struct mixed m[2]; char tag[5]; };

static unsigned sum_bytes(const void *p, int n) {
    const unsigned char *b = p;
    unsigned s = 0;
    for (int i = 0; i < n; i++) s = s * 31 + b[i];
    return s;
}

static void scribble(void) {
    char junk[512];
    for (int i = 0; i < 512; i++) junk[i] = (char)(0x5a + i);
    printf("scribbled %d\n", junk[511]);
}

static void check(void) {
    char s[7] = "ab";
    char t[3] = {'x'};
    int big[20] = {1, 2};
    int grid[3][3] = {1, 2, 3, 4};
    struct mixed m = {1};
    struct outer o = {7, {{'a', 1}, 'b', 2, 3}, "hi"};
    unsigned char odd[67] = {9};
    printf("s %u t %u big %u grid %u\n", sum_bytes(s, sizeof s), sum_bytes(t, sizeof t),
           sum_bytes(big, sizeof big), sum_bytes(grid, sizeof grid));
    printf("m %d %d %d %d\n", m.c, m.i, m.s, m.d);
    printf("o %d %c %d %c %d %d %s %u\n", o.a, o.m[0].c, o.m[0].i, o.m[1].c, o.m[1].i, o.m[1].s, o.tag,
           sum_bytes(o.tag, sizeof o.tag));
    printf("odd %u\n", sum_bytes(odd, sizeof odd));
    for (int i = 0; i < 20; i++) printf("%d ", big[i]);
    printf("\n");
}

int main(void) {
    scribble();
    check();
    scribble();
    check();
    return 0;
}
