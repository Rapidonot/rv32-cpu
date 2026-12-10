/* typeof (GNU C, and C23): a type named by an expression or by a type,
 * with its three spellings. riscv-tests' qsort uses it for a swap macro
 * (scripts/cc_bench.py). The expression is not evaluated. */
#include "cctest.h"

#define SWAP(a, b) do { typeof(a) t_ = (a); (a) = (b); (b) = t_; } while (0)

struct pt { short x; char tag; };

static int calls;
static int bump(void) { return ++calls; }

int main(void) {
    int i = 3, j = -7;
    SWAP(i, j);
    printf("swap int: %d %d\n", i, j);

    unsigned char c = 250, d = 9;
    SWAP(c, d);
    printf("swap uchar: %u %u\n", c, d);

    long long big = 0x123456789abcLL, small = -2;
    SWAP(big, small);
    printf("swap llong: %d %x %x %x\n", (int)big, (unsigned)((unsigned long long)big >> 32),
           (unsigned)small, (unsigned)(small >> 32));

    double x = 1.5, y = -0.25;
    SWAP(x, y);
    printf("swap double: %d %d\n", (int)(x * 100), (int)(y * 100));

    struct pt p = {1, 'a'}, q = {-3, 'z'};
    SWAP(p, q);
    printf("swap struct: %d %c %d %c\n", p.x, p.tag, q.x, q.tag);

    int *pi = &i, *pj = &j;
    SWAP(pi, pj);
    printf("swap pointers: %d %d\n", *pi, *pj);

    /* the type of an expression: its size and signedness */
    typeof(c + 1) promoted = -1;            /* int, not unsigned char */
    __typeof__(c) narrow = -1;              /* unsigned char */
    __typeof(small) wide = 1;
    printf("sizes: %d %d %d %d\n", (int)sizeof promoted, (int)sizeof narrow, (int)sizeof wide,
           (int)sizeof(typeof(p)));
    printf("signs: %d %d\n", promoted < 0, narrow < 0);

    /* a type name, arrays and pointers built on typeof */
    typeof(int) n = 41;
    typeof(int[3]) arr = {1, 2, 3};
    typeof(arr) arr2;
    typeof(char *) s = "typeof";
    typeof(s) *ps = &s;
    arr2[0] = arr[2];
    printf("names: %d %d %d %s %d\n", n + 1, (int)sizeof arr2, arr2[0], *ps, (int)sizeof(typeof(arr[0])));

    /* not evaluated */
    typeof(bump()) r = 5;
    printf("unevaluated: %d %d\n", r, calls);
    return 0;
}
