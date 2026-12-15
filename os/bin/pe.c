/* pe - where the processes run in a machine with fast cores (P) and small
 * ones (E), shown while a mixed workload runs: two processes that compute
 * without a pause and four that mostly wait (the workload of os/user/pe.c;
 * docs/MP.md, "Fast cores and small cores").
 *
 * A line for each core says what is on it now, drawn again every FRAME
 * ticks. The workload runs twice: with the scheduler blind to the kinds
 * (every core the same to it, as in a machine of one kind) and then aware
 * of them. After each run: the time it took, and for each process how many
 * of its turns a timer tick ended on a core of each kind, as the kernel
 * counted them. In a machine of one kind it runs once.
 *
 *   pe        the picture drawn in place (escape sequences)
 *   pe -l     each picture below the last one (for a log)
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define BUSY    2
#define WAITERS 4
#define NWORK   (BUSY + WAITERS)
#define STEPS   600000u
#define ROUNDS  30
#define SHORT   3000u
#define FRAME   2           /* ticks between two pictures */

static unsigned compute(unsigned seed, unsigned steps) {
    unsigned x = seed * 2654435761u + 1, sum = 0, i;
    for (i = 0; i < steps; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        sum += x;
    }
    return sum;
}

static unsigned waiter(unsigned seed) {
    unsigned sum = 0;
    int r;
    for (r = 0; r < ROUNDS; r++) {
        sleep(1);
        sum += compute(seed + (unsigned)r, SHORT);
    }
    return sum;
}

struct result { unsigned who, value, fast, small, end; };

static int ncores, nfast, fast[CPU_MAX], in_place = 1;
static int pids[NWORK];

/* One picture: what is on each core now. Counts the busy processes it
 * sees on each kind into seen[0] (fast) and seen[1] (small). */
static void picture(int first, int *seen) {
    struct cpuinfo cis[CPU_MAX];
    int h, w;
    if (cpu(CPU_INFO, ncores, cis) != ncores) return;       /* all the cores at one moment */
    if (in_place && !first) printf("\033[%dA", ncores);
    for (h = 0; h < ncores; h++) {
        struct cpuinfo ci = cis[h];
        printf("core %d %s: ", h, nfast ? (fast[h] ? "P" : "E") : "-");
        for (w = 0; w < NWORK && pids[w] != ci.pid; w++) ;
        if (ci.pid == 0) printf("idle");
        else if (w < BUSY) { printf("busy %d", w + 1); seen[fast[h] ? 0 : 1]++; }
        else if (w < NWORK) printf("waiter %d", w + 1 - BUSY);
        else if (ci.pid == getpid()) printf("pe");
        else printf("pid %d", ci.pid);
        printf(in_place ? "\033[K\n" : "\n");
    }
    if (!in_place) printf("\n");
    fflush(stdout);
}

/* The workload once; the ticks it took, or -1. */
static int run(const char *what) {
    int fds[2], t0, w, done = 0, took = 0, seen[2] = { 0, 0 }, first = 1;
    struct result res[NWORK];
    printf("%s:\n", what);
    fflush(stdout);
    if (pipe(fds) != 0) return -1;
    t0 = uptime();
    for (w = 0; w < NWORK; w++) {
        int pid = fork();
        if (pid < 0) return -1;
        if (pid == 0) {
            struct result r;
            struct procinfo pi;
            int k, slot, me = getpid();
            r.who = (unsigned)w;
            r.value = w < BUSY ? compute((unsigned)w + 1, STEPS) : waiter((unsigned)w + 1);
            r.fast = r.small = 0;
            for (slot = 0; (k = procinfo(slot, &pi)) >= 0; slot++)
                if (k == 1 && pi.pid == me) { r.fast = pi.ticks_fast; r.small = pi.ticks_small; }
            r.end = (unsigned)uptime();
            /* One write into a pipe with room: whole or not at all. */
            _exit(write(fds[1], &r, sizeof r) != sizeof r);
        }
        pids[w] = pid;
    }
    close(fds[1]);
    while (done < NWORK) {
        int st, pid;
        picture(first, seen);
        first = 0;
        sleep(FRAME);
        while ((pid = waitpid(-1, &st, WNOHANG)) > 0) {
            if (st != 0) return -1;
            for (w = 0; w < NWORK; w++) if (pids[w] == pid) pids[w] = -1;
            done++;
        }
    }
    picture(0, seen);
    for (w = 0; w < NWORK; w++) {
        struct result r;
        int n = 0;
        while (n < (int)sizeof r) {
            int k = read(fds[0], (char *)&r + n, sizeof r - (unsigned)n);
            if (k <= 0) return -1;
            n += k;
        }
        if (r.who >= NWORK) return -1;
        res[r.who] = r;
    }
    close(fds[0]);
    for (w = 0; w < NWORK; w++)
        if ((int)res[w].end - t0 > took) took = (int)res[w].end - t0;
    printf("results:");
    for (w = 0; w < NWORK; w++) printf(" %x", res[w].value);
    printf("\n");
    for (w = 0; w < NWORK; w++) {
        if (w < BUSY) printf("busy %d", w + 1); else printf("waiter %d", w + 1 - BUSY);
        if (nfast) printf(": %u turns ended by a tick on P, %u on E\n", res[w].fast, res[w].small);
        else printf(": %u turns ended by a tick\n", res[w].small);
    }
    if (nfast) printf("in the pictures a busy process was on a P core %d times, on an E core %d times\n", seen[0], seen[1]);
    printf("%s: %d ticks\n", what, took);
    return took;
}

int main(int argc, char **argv) {
    struct cpuinfo cis[CPU_MAX];
    int blind, aware, h;
    if (argc > 1 && strcmp(argv[1], "-l") == 0) in_place = 0;
    else if (argc > 1) { fprintf(stderr, "usage: pe [-l]\n"); return 2; }
    ncores = cpu(CPU_INFO, CPU_MAX, cis);
    for (h = 0; h < ncores; h++) {
        fast[h] = cis[h].fast != 0;
        nfast += fast[h];
    }
    if (ncores <= 0) { fprintf(stderr, "pe: this kernel does not tell its processors\n"); return 1; }
    printf("pe: %d busy processes, %d that mostly wait, on ", BUSY, WAITERS);
    if (!nfast) {
        printf("%d core%s of one kind\n", ncores, ncores == 1 ? "" : "s");
        return run("one kind of core") < 0;
    }
    printf("%d fast cores (P) and %d small (E)\n", nfast, ncores - nfast);
    if (cpu(CPU_KINDS, 0, 0) < 0) return 1;
    blind = run("scheduler blind to the kinds");
    cpu(CPU_KINDS, 1, 0);       /* whatever happened: as it was */
    if (blind < 0) return 1;
    aware = run("scheduler aware of the kinds");
    if (aware <= 0) return 1;
    h = (blind * 100 + aware / 2) / aware;      /* hundredths, rounded */
    printf("blind %d ticks, aware %d ticks: %d.%02d times as long blind\n", blind, aware, h / 100, h % 100);
    printf("(a tick is 100,000 cycles of the machine's clock; the reference model has no\n"
           " clock and no speed: there the pictures and the turns mean something, the ticks nothing)\n");
    return 0;
}
