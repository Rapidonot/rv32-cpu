/* init.c - the first process of a system with a disk: it starts a shell on
 * the console and takes in the processes that lose their parents. When the
 * shell ends, so does init, and with it the machine (the kernel shuts down
 * when process 1 exits). /etc/rc, if there is one, is run by a shell first.
 */
#include "ulib.h"

static int run(char *const argv[]) {
    int st = 0, pid = fork(), r;
    if (pid < 0) return -1;
    if (pid == 0) {
        sigign(0);
        exec("/bin/sh", argv);
        printf("init: cannot run /bin/sh\n");
        exit(127);
    }
    while ((r = wait(-1, &st, 0)) != pid)
        if (r < 0) return -1;
    return st;
}

int main(void) {
    struct stat s;
    char *rc[] = { "sh", "/etc/rc", 0 }, *sh[] = { "sh", 0 };
    sigign(SIG_IGNORABLE);
    if (stat("/etc/rc", &s) == 0) run(rc);
    int st = run(sh);
    /* A shell that was killed did not end well either. */
    return st < 0 ? 1 : WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st);
}
