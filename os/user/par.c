/* par.c - a parallel workload, as the first process (docs/MP.md; `make
 * os-par`, scripts/os_par.py). WORKERS processes each do the same piece of
 * work and send their result through a pipe; the parent prints the results
 * in the workers' order and how many timer ticks it all took. Twice, for
 * two kinds of work:
 *   compute  a generator stepped in registers: no loads or stores in the
 *            loop, so the harts need the bus they share for nothing;
 *   memory   a table of 4,096 words read and written again and again:
 *            a load and a store in every round of the loop, all of them
 *            through that one bus.
 * The results are the same on any number of processors; the ticks are what
 * is measured (a tick is 100,000 clock cycles on the RTL). Then prompt(),
 * below.
 * Expected output: os/tests/par.expected. */
#include "ulib.h"

#define WORKERS 4
#define STEPS   600000u
#define TABLE   4096u

static uint32_t table[TABLE];

static uint32_t compute(uint32_t seed) {
    uint32_t x = seed * 2654435761u + 1, sum = 0;
    for (uint32_t i = 0; i < STEPS; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        sum += x;
    }
    return sum;
}

static uint32_t memory(uint32_t seed) {
    uint32_t sum = seed;
    for (uint32_t i = 0; i < TABLE; i++) table[i] = i * seed;
    for (uint32_t i = 0; i < STEPS; i++) {
        uint32_t *p = &table[i & (TABLE - 1)];
        sum += *p;
        *p = sum ^ i;
    }
    return sum;
}

struct result { uint32_t worker, value; };

static void run(const char *name, uint32_t (*work)(uint32_t)) {
    int fds[2];
    uint32_t value[WORKERS];
    if (pipe(fds) != 0) exit(1);
    int t0 = uptime();
    for (uint32_t w = 0; w < WORKERS; w++) {
        int pid = fork();
        if (pid < 0) exit(2);
        if (pid == 0) {
            struct result r = { w, work(w + 1) };
            /* One write of eight bytes into an empty pipe: whole or not at all. */
            if (write(fds[1], &r, sizeof r) != sizeof r) exit(3);
            exit(0);
        }
    }
    close(fds[1]);
    for (int got = 0; got < WORKERS; got++) {
        struct result r;
        int n = 0;
        while (n < (int)sizeof r) {
            int k = read(fds[0], (char *)&r + n, (int)sizeof r - n);
            if (k <= 0) exit(4);
            n += k;
        }
        if (r.worker >= WORKERS) exit(5);
        value[r.worker] = r.value;
    }
    for (int w = 0; w < WORKERS; w++) {
        int st;
        if (wait(-1, &st, 0) < 0 || st != 0) exit(6);
    }
    int t1 = uptime();
    close(fds[0]);
    printf("%s:", name);
    for (int w = 0; w < WORKERS; w++) printf(" %x", value[w]);
    printf("\n%s took %d ticks\n", name, t1 - t0);
}

/* A processor that has nothing to run must take up a process that becomes
 * runnable at once, not at its next timer tick: the kernel interrupts it.
 * TRIES times a child waits for a byte from a pipe; the parent sends it (a
 * short call into the kernel, which wakes the child), goes on working for
 * a third of a tick or so without entering the kernel, and then asks,
 * without waiting, whether the child has ended. With one processor it
 * cannot have, unless a tick fell into the work. With several and one of
 * them free it always has. With the interrupt missing it has only when a
 * free processor's own tick happened to fall into the work. */
#define TRIES 40
#define WORK  10000u

static void prompt(void) {
    int ended = 0;
    for (int t = 0; t < TRIES; t++) {
        int fds[2], st;
        char c = 'x';
        if (pipe(fds) != 0) exit(7);
        int pid = fork();
        if (pid < 0) exit(7);
        if (pid == 0) {
            close(fds[1]);
            read(fds[0], &c, 1);
            exit(0);
        }
        close(fds[0]);
        sleep(2);                           /* the child is in its read by now */
        if (write(fds[1], &c, 1) != 1) exit(8);
        for (uint32_t i = 0; i < WORK; i++) __asm__ volatile("");
        if (wait(pid, &st, WNOHANG) == pid) ended++;
        else if (wait(pid, &st, 0) != pid) exit(9);
        close(fds[1]);
    }
    printf("prompt: %d of %d children had ended when the parent looked\n", ended, TRIES);
}

int main(void) {
    printf("par: %d workers\n", WORKERS);
    run("compute", compute);
    run("memory", memory);
    prompt();
    return 0;
}
