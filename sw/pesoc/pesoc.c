/* pesoc.c - NHARTS harts on a SoC with two kinds of core (soc/rv32_soc.v
 * compiled with SOC_MP and MP_BIG; roadmap X11; docs/MP.md, "Fast cores
 * and small cores"). scripts/run_pe_soc.py runs it on the RTL and on the
 * reference model.
 *
 * What it asks:
 *   - the register that says which harts are fast cores is there and is
 *     printed (the script knows what the machine was built as);
 *   - both kinds share the one memory: additions by AMO and by LR/SC from
 *     all harts at once lose nothing, and a pair of words under a lock is
 *     never seen torn;
 *   - each hart, alone (the others wait in a loop that reads one word),
 *     does the same piece of work, and its time in clock cycles is
 *     printed on a line that begins with "TIME". The result of the work
 *     is the same on every hart. The script takes the TIME lines out
 *     before it compares the output, and on the RTL requires that every
 *     hart the register calls fast took less time than every hart it
 *     calls small: the register must be true of the hardware. (The model
 *     has no speed; its TIME lines are not judged.)
 */
#include "soc.h"

#ifndef NHARTS
#error "build with -DNHARTS=<n> (scripts/run_pe_soc.py does)"
#endif

#define KINDS REG32(0x02008000)     /* a bit for each hart that is a fast core */

#define ADDS  1000
#define PAIRS 200
#define LRSC  300
#define WORK  20000u                /* steps of the timed work */
#define TABLE 256                   /* words it reads and writes */

static volatile uint32_t lock;
static volatile uint32_t counter, lrsc_counter;
static volatile uint32_t pair_a, pair_b, pair_torn;
static volatile uint32_t phase, arrived[8], turn;
static volatile uint32_t other_cause[8];
static uint32_t result[8], took[8];
static uint32_t table[8][TABLE];

static inline uint32_t amoswap(volatile uint32_t *p, uint32_t v) {
    uint32_t old;
    __asm__ volatile("amoswap.w %0, %2, (%1)"
                     : "=&r"(old) : "r"(p), "r"(v) : "memory");
    return old;
}
static inline uint32_t amoadd(volatile uint32_t *p, uint32_t v) {
    uint32_t old;
    __asm__ volatile("amoadd.w %0, %2, (%1)"
                     : "=&r"(old) : "r"(p), "r"(v) : "memory");
    return old;
}
static inline void lrsc_add(volatile uint32_t *p, uint32_t v) {
    uint32_t t, fail;
    do {
        __asm__ volatile("lr.w %0, (%2)\nadd %0, %0, %3\nsc.w %1, %0, (%2)"
                         : "=&r"(t), "=&r"(fail) : "r"(p), "r"(v) : "memory");
    } while (fail);
}

static void take(void)    { while (amoswap(&lock, 1)) ; }
static void release(void) { amoswap(&lock, 0); }

static void meet(uint32_t hart, uint32_t p) {
    amoadd(&arrived[p], 1);
    if (hart == 0) {
        while (arrived[p] != NHARTS) ;
        phase = p;
    } else
        while (phase < p) ;
}

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    /* Nothing here asks for an interrupt: whatever arrives is a fault
     * (the register missing is a bus error). Hart 0 says so and ends. */
    other_cause[read_csr(mhartid)] = mcause;
    if (read_csr(mhartid) == 0) {
        printf("hart 0: trap, mcause %08x at %08x\n", mcause, mepc);
        exit(1);
    }
    for (;;) ;
}

/* The timed work: a generator stepped in registers, a multiplication, and
 * a table read and written at places that depend on it. */
static uint32_t work(uint32_t *t) {
    uint32_t x = 2463534242u, sum = 0;
    for (uint32_t i = 0; i < TABLE; i++) t[i] = i;
    for (uint32_t i = 0; i < WORK; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        uint32_t *p = &t[x % TABLE];
        *p = *p * 31u + (x >> 7);
        sum += *p;
    }
    return sum;
}

void hart_main(uint32_t hart) {
    uint32_t i, bad = 0;

    /* 1. Both kinds at the one memory at once. */
    meet(hart, 1);
    for (i = 0; i < ADDS; i++) amoadd(&counter, 1);
    for (i = 0; i < LRSC; i++) lrsc_add(&lrsc_counter, hart + 1);
    for (i = 0; i < PAIRS; i++) {
        take();
        uint32_t a = pair_a, b = pair_b;
        if (a != b) pair_torn++;
        pair_a = a + 1;
        pair_b = b + 1;
        release();
    }

    /* 2. The same work on each hart in turn, timed. */
    meet(hart, 2);
    while (turn != hart) ;
    uint32_t t0 = MTIME_LO;                 /* the run is far below 2^32 cycles */
    result[hart] = work(table[hart]);
    took[hart] = MTIME_LO - t0;
    turn = hart + 1;

    /* 3. Hart 0 reports. */
    meet(hart, 3);
    if (hart != 0) return;
    {
        uint32_t kinds = KINDS;
        printf("pesoc: %u harts, fast cores %x\n", (uint32_t)NHARTS, kinds);
        for (i = 0; i < NHARTS; i++) {
            printf("hart %u: %s, work %08x\n", i, kinds >> i & 1 ? "fast" : "small", result[i]);
            printf("TIME hart %u: %u\n", i, took[i]);
            if (other_cause[i]) bad++;
        }
    }
    printf("counter %u, by lr/sc %u, pair %u %u, torn %u, wrong %u\n",
           counter, lrsc_counter, pair_a, pair_b, pair_torn, bad);
    exit(0);
}
