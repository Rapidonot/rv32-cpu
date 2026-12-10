/* setjmp and longjmp: setjmp in the places C allows it, and in an
 * assignment and an initializer, where rcc's stack machine has values
 * pending on the stack across the call (the code between setjmp and
 * longjmp reuses that stack); longjmp from deep recursion. Only volatile
 * locals change between setjmp and longjmp (others would be
 * indeterminate). */
#include "cctest.h"

typedef unsigned jmp_buf[14];
int setjmp(jmp_buf env);
void longjmp(jmp_buf env, int val);

static jmp_buf env;
static int reached;

static int deep(int n, int limit) {
    char pad[64];
    memset(pad, n, sizeof pad);
    reached = n;
    if (n == limit) longjmp(env, n + 100);
    return deep(n + 1, limit) + pad[3];
}

static int scribble(int n) {
    volatile int junk[40];
    for (int i = 0; i < 40; i++) junk[i] = n * i;
    return junk[39];
}

int main(void) {
    volatile int count = 0;
    int r = setjmp(env);
    if (r == 0) {
        count++;
        scribble(7);
        deep(0, 12);
    }
    printf("init: r %d reached %d count %d\n", r, reached, count);
    int x;
    x = 1000 + setjmp(env);
    if (x == 1000) { scribble(9); longjmp(env, 5); }
    printf("assign: x %d\n", x);
    if (setjmp(env) == 0) {
        scribble(11);
        deep(0, 3);
    } else {
        printf("if: reached %d\n", reached);
    }
    int a[3] = {1, 2, 3};
    a[1] = 50 * setjmp(env) + a[2];
    if (a[1] == 3) { scribble(13); longjmp(env, 0); }      /* 0 arrives as 1 */
    printf("array: %d %d %d\n", a[0], a[1], a[2]);
    switch (setjmp(env)) {
    case 0: scribble(1); longjmp(env, 2); break;
    case 2: printf("switch: 2\n"); break;
    default: printf("switch: wrong\n");
    }
    return 0;
}
