/* Control flow: if/else chains, loops with break and continue, do-while,
 * switch with fall-through and default, goto, nested loops, and
 * short-circuit evaluation with side effects. */
#include "cctest.h"

static int calls;
static int t(int v) { calls++; return v; }

static const char *classify(int n) {
    switch (n) {
    case 0: return "zero";
    case 1:
    case 2: return "small";
    case -1: return "minus one";
    case 100: return "hundred";
    default:
        if (n < 0) return "negative";
        return "large";
    }
}

static int collatz(unsigned n) {
    int steps = 0;
    while (n != 1) {
        if (n & 1) n = 3 * n + 1;
        else n /= 2;
        steps++;
    }
    return steps;
}

static int fallthrough(int k) {
    int r = 0;
    switch (k) {
    case 3: r += 100;
    case 2: r += 10;
    case 1: r += 1; break;
    case 7: { int z = 5; r = z * 2; } break;
    }
    return r;
}

int main(void) {
    for (int i = -3; i < 5; i++) printf("%s ", classify(i));
    printf("%s %s\n", classify(100), classify(1000));
    int total = 0;
    for (int i = 1; i <= 30; i++) total += collatz(i);
    printf("collatz %d\n", total);
    int s = 0;
    for (int i = 0; i < 100; i++) {
        if (i % 3 == 0) continue;
        if (i > 50) break;
        s += i;
    }
    printf("loop %d\n", s);
    int i = 0;
    do { i += 7; } while (i < 50);
    printf("do %d\n", i);
    int found = -1;
    for (int a = 0; a < 10; a++)
        for (int b = 0; b < 10; b++)
            if (a * b == 42) { found = a * 10 + b; goto done; }
done:
    printf("goto %d\n", found);
    for (int k = 0; k < 9; k++) printf("%d ", fallthrough(k));
    printf("\n");
    calls = 0;
    int r = t(0) && t(1);
    r += t(1) || t(0);
    r += t(1) && t(2) && t(0) && t(5);
    r += t(0) || t(0) || t(3);
    printf("short %d calls %d\n", r, calls);
    int n = 0;
    while (1) { if (++n == 17) break; }
    printf("while1 %d\n", n);
    int m = 0;
    for (;;) { m++; if (m > 4) break; }
    printf("for %d\n", m);
    int x = 5;
    if (x > 3) if (x > 10) printf("big\n"); else printf("medium\n");
    else printf("small\n");
    unsigned u = 0;
    switch (u - 1) { case 0xffffffffu: printf("unsigned case\n"); break; default: printf("wrong\n"); }
    return 0;
}
