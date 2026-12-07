/* kill - send a signal (15, or -N) to processes. The shell has its own
 * kill, which also knows jobs (%1); this one is for scripts and pipes. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int sig = SIGTERM, i = 1, r = 0;
    if (argc > 1 && argv[1][0] == '-') { sig = atoi(argv[1] + 1); i = 2; }
    if (i >= argc) { fprintf(stderr, "usage: kill [-SIGNAL] PID...\n"); return 2; }
    for (; i < argc; i++)
        if (kill(atoi(argv[i]), sig) < 0) { fprintf(stderr, "kill: %s: no such process\n", argv[i]); r = 1; }
    return r;
}
