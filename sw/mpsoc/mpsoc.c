/* mpsoc.c - NHARTS harts on the SoC (soc/rv32_soc.v compiled with SOC_MP;
 * docs/MP.md). What it prints does not depend on how the harts' steps fall
 * between each other, so the same text must come from the RTL with any
 * arbitration of the bus and from the reference model with any
 * interleaving (scripts/run_mp_soc.py compares both with
 * expected.<NHARTS>.txt).
 *
 * What it asks of the SoC beyond what tests/mp asks of the cores:
 *   - every hart fetches its own code from the one RAM and has its own
 *     stack in it;
 *   - AMOs and a lock built from them work through the SoC's bus and
 *     memory (a counter and a pair of words that must not lose updates);
 *   - LR/SC likewise;
 *   - the timer block has an msip for every hart and one hart's write to
 *     another's interrupts that one and no other;
 *   - it has an mtimecmp for every hart, and each one's timer interrupt
 *     arrives at that hart, in the order of the times asked for;
 *   - the UART is one device: lines printed by different harts, each
 *     under the lock, arrive whole.
 */
#include "soc.h"

#ifndef NHARTS
#error "build with -DNHARTS=<n> (scripts/run_mp_soc.py does)"
#endif

#define MSIP_OF(h)        REG32(0x02000000 + 4 * (h))
#define MTIMECMP_LO_OF(h) REG32(0x02004000 + 8 * (h))
#define MTIMECMP_HI_OF(h) REG32(0x02004004 + 8 * (h))

#define ADDS  2000      /* atomic additions per hart */
#define PAIRS 300       /* locked updates of the pair per hart */
#define LRSC  500       /* LR/SC additions per hart */

static volatile uint32_t lock;              /* 0 free, 1 held */
static volatile uint32_t counter, lrsc_counter;
static volatile uint32_t pair_a, pair_b, pair_torn;
static volatile uint32_t phase;             /* hart 0 moves everyone on */
static volatile uint32_t arrived[8];        /* per phase: harts that got there */
static volatile uint32_t turn;
static volatile uint32_t ipi_cause[8], ipi_count[8], other_cause[8];
static volatile uint32_t timer_count[8];
static volatile uint32_t timer_order[8], timer_n;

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
/* Add with LR/SC, trying again until SC succeeds; returns the tries. */
static inline uint32_t lrsc_add(volatile uint32_t *p, uint32_t v) {
    uint32_t tries = 0, t, fail;
    do {
        __asm__ volatile("lr.w %0, (%2)\nadd %0, %0, %3\nsc.w %1, %0, (%2)"
                         : "=&r"(t), "=&r"(fail) : "r"(p), "r"(v) : "memory");
        tries++;
    } while (fail);
    return tries;
}

static void take(void)    { while (amoswap(&lock, 1)) ; }
static void release(void) { amoswap(&lock, 0); }

/* All harts meet: each says it is at phase p, hart 0 waits for all of
 * them and then lets them go on. */
static void meet(uint32_t hart, uint32_t p) {
    amoadd(&arrived[p], 1);
    if (hart == 0) {
        while (arrived[p] != NHARTS) ;
        phase = p;
    } else
        while (phase < p) ;
}

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    uint32_t hart = read_csr(mhartid);
    (void)mtval;
    if (mcause == 0x80000003u) {            /* software: the IPI */
        MSIP_OF(hart) = 0;
        ipi_cause[hart] = mcause;
        ipi_count[hart]++;
    } else if (mcause == 0x80000007u) {     /* timer */
        MTIMECMP_HI_OF(hart) = 0xffffffffu;
        MTIMECMP_LO_OF(hart) = 0xffffffffu;
        timer_count[hart]++;
        timer_order[amoadd(&timer_n, 1)] = hart;
    } else {
        other_cause[hart] = mcause;         /* reported by hart 0 at the end */
        clear_csr(mie, 0xfff);
        if (!(mcause >> 31)) for (;;) ;     /* an exception: this hart stops, the run times out */
    }
    return mepc;
}

void hart_main(uint32_t hart) {
    uint32_t i, k, bad = 0;

    /* 1. Additions that must not be lost. */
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

    /* 2. Every hart prints its line when it is its turn. */
    meet(hart, 2);
    while (turn != hart) ;
    printf("hart %u of %u: mhartid %u\n", hart, (uint32_t)NHARTS, read_csr(mhartid));
    turn = hart + 1;

    /* 3. Hart 0 interrupts each other hart in turn through its msip. */
    meet(hart, 3);
    if (hart == 0) {
        for (k = 1; k < NHARTS; k++) {
            MSIP_OF(k) = 1;
            while (ipi_count[k] == 0) ;
            for (i = 0; i < NHARTS; i++)    /* nobody else took it */
                if (ipi_count[i] != (i >= 1 && i <= k ? 1u : 0u)) bad++;
            printf("ipi to %u: cause %08x, msip now %u\n", k, ipi_cause[k], MSIP_OF(k));
        }
    } else {
        set_csr(mie, MIE_MSIE);
        set_csr(mstatus, MSTATUS_MIE);
        while (ipi_count[hart] == 0) ;
        clear_csr(mie, MIE_MSIE);
    }

    /* 4. Every hart asks for its own timer interrupt, the later the lower
     * its number, so they arrive from the last hart down to hart 0. */
    meet(hart, 4);
    {
        uint32_t now = MTIME_LO;            /* the run is far below 2^32 cycles */
        MTIMECMP_LO_OF(hart) = now + 20000u * (NHARTS - hart);
        MTIMECMP_HI_OF(hart) = 0;
    }
    set_csr(mie, MIE_MTIE);
    set_csr(mstatus, MSTATUS_MIE);
    while (timer_count[hart] == 0) ;
    clear_csr(mstatus, MSTATUS_MIE);

    /* 5. Hart 0 reports. */
    meet(hart, 5);
    if (hart != 0) return;
    printf("timer order:");
    for (i = 0; i < timer_n; i++) printf(" %u", timer_order[i]);
    printf("\n");
    for (i = 0; i < NHARTS; i++)
        if (timer_count[i] != 1 || other_cause[i]) bad++;
    printf("counter %u, by lr/sc %u, pair %u %u, torn %u, wrong %u\n",
           counter, lrsc_counter, pair_a, pair_b, pair_torn, bad);
    exit(0);
}
