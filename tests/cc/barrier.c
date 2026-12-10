/* An empty asm statement, the compiler barrier of GNU C: riscv-tests'
 * rsort writes asm("" : "+r"(bucket)) to stop gcc from optimising across
 * it (scripts/cc_bench.py). It emits nothing; its operands are evaluated,
 * and a "+r" operand keeps its value. Assembly that is not empty is
 * refused (tests/cc/errors/asm_text.c). */
#include "cctest.h"

static int calls;
static int next(void) { return ++calls; }

int main(void) {
    int bucket = 7, other = 3;
    unsigned long long wide = 0x1122334455667788ULL;
    int *p = &other;
    asm("" : "+r"(bucket));
    __asm__ volatile("" : "+r"(bucket), "=r"(other) : "r"(p) : "memory");
    other = 3;
    __asm__ __volatile__("" ::: "memory");
    asm("" "" : : "r"(next()));          /* an input is evaluated: next() runs once */
    asm volatile("" : [b] "+r"(bucket) : [w] "r"((unsigned)wide));
    printf("bucket %d other %d calls %d wide %x\n", bucket, *p, calls, (unsigned)(wide >> 32));
    for (int i = 0; i < 3; i++) {
        bucket += i;
        asm("" : "+r"(bucket));
    }
    printf("loop %d\n", bucket);
    return 0;
}
