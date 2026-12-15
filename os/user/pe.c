/* pe.c - a mixed workload for a machine with fast cores and small ones, as
 * the first process (roadmap X11; docs/MP.md, "Fast cores and small
 * cores"; scripts/os_pe.py). At the same time:
 *   BUSY processes that compute without a pause (a generator stepped in
 *        registers, as par.c's), and
 *   WAITERS that sleep a tick, work for a fraction of one, and sleep
 *        again, ROUNDS times.
 * Each sends its result through a pipe, and with it what the kernel
 * counted for it: the timer ticks that ended a turn of its on a fast core
 * and on a small one. The parent prints the results, which are the same
 * on every machine, then where the busy processes' ticks fell and how
 * many ticks it all took, which are what is measured: on a machine with
 * two kinds of core the kernel is to keep the busy ones on the fast cores.
 * Expected output: os/tests/pe.expected. */
#include "ulib.h"

#define BUSY    2
#define WAITERS 4
#define STEPS   600000u
#define ROUNDS  30
#define SHORT   3000u

static uint32_t compute(uint32_t seed, uint32_t steps) {
    uint32_t x = seed * 2654435761u + 1, sum = 0;
    for (uint32_t i = 0; i < steps; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        sum += x;
    }
    return sum;
}

static uint32_t waiter(uint32_t seed) {
    uint32_t sum = 0;
    for (int r = 0; r < ROUNDS; r++) {
        sleep(1);
        sum += compute(seed + (uint32_t)r, SHORT);
    }
    return sum;
}

struct result { uint32_t who, value, fast, small; };

int main(void) {
    int fds[2];
    struct result res[BUSY + WAITERS];
    printf("pe: %d busy, %d that wait\n", BUSY, WAITERS);
    if (pipe(fds) != 0) exit(1);
    int t0 = uptime();
    for (uint32_t w = 0; w < BUSY + WAITERS; w++) {
        int pid = fork();
        if (pid < 0) exit(2);
        if (pid == 0) {
            struct result r = { w, w < BUSY ? compute(w + 1, STEPS) : waiter(w + 1), 0, 0 };
            struct procinfo pi;
            int k, me = getpid();
            for (int slot = 0; (k = procinfo(slot, &pi)) >= 0; slot++)
                if (k == 1 && pi.pid == me) { r.fast = pi.ticks_fast; r.small = pi.ticks_small; }
            /* One write into a pipe with room: whole or not at all. */
            if (write(fds[1], &r, sizeof r) != sizeof r) exit(3);
            exit(0);
        }
    }
    close(fds[1]);
    for (int got = 0; got < BUSY + WAITERS; got++) {
        struct result r;
        int n = 0;
        while (n < (int)sizeof r) {
            int k = read(fds[0], (char *)&r + n, (int)sizeof r - n);
            if (k <= 0) exit(4);
            n += k;
        }
        if (r.who >= BUSY + WAITERS) exit(5);
        res[r.who] = r;
    }
    for (int w = 0; w < BUSY + WAITERS; w++) {
        int st;
        if (wait(-1, &st, 0) < 0 || st != 0) exit(6);
    }
    int t1 = uptime();
    uint32_t bf = 0, bs = 0, wf = 0, ws = 0;
    printf("busy:");
    for (int w = 0; w < BUSY; w++) { printf(" %x", res[w].value); bf += res[w].fast; bs += res[w].small; }
    printf("\nwaiters:");
    for (int w = BUSY; w < BUSY + WAITERS; w++) { printf(" %x", res[w].value); wf += res[w].fast; ws += res[w].small; }
    printf("\nbusy turns ended by a tick: %d on fast cores, %d on small\n", (int)bf, (int)bs);
    printf("waiters' turns ended by a tick: %d on fast cores, %d on small\n", (int)wf, (int)ws);
    printf("pe took %d ticks\n", t1 - t0);
    return 0;
}
