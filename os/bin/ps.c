/* ps - the processes: pid, parent, group, state, pages of memory, name. */
#include <stdio.h>
#include <unistd.h>

int main(void) {
    static const char *state[] = { "?", "ready", "run", "sleep", "zombie" };
    struct procinfo pi;
    int r;
    printf("  PID  PPID  PGID STATE  PAGES NAME\n");
    for (int slot = 0; (r = procinfo(slot, &pi)) >= 0; slot++)
        if (r == 1)
            printf("%5d %5d %5d %-6s %5d %s\n", pi.pid, pi.ppid, pi.pgid,
                   state[pi.state >= 1 && pi.state <= 4 ? pi.state : 0], pi.pages, pi.name);
    return 0;
}
