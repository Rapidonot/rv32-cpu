/* A C program to compile inside this system: rcc, the project's own C
 * compiler, turns it into assembly, and as makes the program of that. */
#include <stdio.h>

static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

int main(void) {
    for (int i = 1; i <= 10; i++) printf("fib(%d) = %d\n", i, fib(i));
    return 0;
}
