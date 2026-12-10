/* Functions: recursion, mutual recursion, more than eight arguments,
 * narrow argument and return types, function pointers and tables of
 * them, variadic functions defined here, static locals. */
#include "cctest.h"

typedef __builtin_va_list va_list;
#define va_start(ap, last) __builtin_va_start(ap, last)
#define va_arg(ap, t) __builtin_va_arg(ap, t)
#define va_end(ap)

static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
static int is_odd(int n);
static int is_even(int n) { return n == 0 ? 1 : is_odd(n - 1); }
static int is_odd(int n) { return n == 0 ? 0 : is_even(n - 1); }

static int many(int a, int b, int c, int d, int e, int f, int g, int h, int i, int j, char k, short l) {
    return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h + 9 * i + 10 * j + 11 * k + 12 * l;
}

static unsigned char narrow(int v) { return v; }
static signed char snarrow(int v) { return v; }
static short half(int v) { return v; }
static _Bool truth(int v) { return v; }

static int add(int a, int b) { return a + b; }
static int sub(int a, int b) { return a - b; }
static int mul(int a, int b) { return a * b; }
static int (*ops[])(int, int) = {add, sub, mul};

static int apply(int (*f)(int, int), int a, int b) { return f(a, b); }

static int vsum(int n, ...) {
    va_list ap;
    va_start(ap, n);
    int s = 0;
    for (int i = 0; i < n; i++) s += va_arg(ap, int);
    va_end(ap);
    return s;
}

static void vprint(const char *tag, ...) {
    va_list ap;
    va_start(ap, tag);
    const char *s;
    while ((s = va_arg(ap, const char *))) printf("%s:%s ", tag, s);
    va_end(ap);
    printf("\n");
}

static int counter(void) {
    static int n = 10;
    return n++;
}

static int depth(int n) {
    int local[16];
    for (int i = 0; i < 16; i++) local[i] = n + i;
    if (n == 0) return local[15];
    return depth(n - 1) + local[n % 16];
}

int main(void) {
    printf("fib %d %d\n", fib(10), fib(20));
    printf("even %d %d\n", is_even(10), is_even(7));
    printf("many %d\n", many(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 300, -2));
    printf("narrow %d %d %d %d\n", narrow(300), snarrow(200), half(70000), truth(256));
    for (int i = 0; i < 3; i++) printf("%d ", ops[i](7, 3));
    printf("apply %d %d\n", apply(mul, 6, 7), apply(ops[1], 1, 2));
    printf("vsum %d %d\n", vsum(3, 1, 2, 3), vsum(10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10));
    vprint("w", "a", "bb", "ccc", (char *)0);
    int c1 = counter(), c2 = counter(), c3 = counter();
    printf("static %d %d %d\n", c1, c2, c3);
    printf("depth %d\n", depth(40));
    int (*fp)(int) = fib;
    printf("fp %d %d\n", fp(12), (*fp)(13));
    return 0;
}
