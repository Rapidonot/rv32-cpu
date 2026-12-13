/* smoke.c - a short session as the first process: a little of everything
 * the kernel does, for the simulator that is too slow for the whole test
 * suite (ktest.c). Expected output: os/tests/smoke.expected. */
#include "ulib.h"

int main(void) {
    int fds[2], st, n;
    char buf[32];
    printf("smoke test, pid %d\n", getpid());

    /* A child that execs a program writing into a pipe. */
    if (pipe(fds) != 0) return 1;
    int pid = fork();
    if (pid == 0) {
        char *argv[] = { "helper", "echo", "through", "a", "pipe", 0 };
        close(1);
        dup(fds[1]);
        close(fds[0]); close(fds[1]);
        exec("/bin/helper", argv);
        exit(97);
    }
    close(fds[1]);
    /* (Until the pipe ends: a read returns what is there, and with
     * several processors that can be part of what the child is writing.) */
    n = 0;
    for (int r; (r = read(fds[0], buf + n, sizeof buf - 1 - n)) > 0; ) n += r;
    buf[n] = 0;
    wait(pid, &st, 0);
    printf("child %d said: %s", pid, buf);
    printf("its status: %d\n", st);

    /* One that reads kernel memory, one that never stops. */
    pid = fork();
    if (pid == 0) exit(*(volatile int *)0x80004000u);
    wait(pid, &st, 0);
    printf("reading kernel memory: signal %d\n", WTERMSIG(st));
    pid = fork();
    if (pid == 0) for (;;) { }
    sleep(1);
    kill(pid, SIGKILL);
    wait(pid, &st, 0);
    printf("endless loop: signal %d\n", WTERMSIG(st));

    printf("name>");
    n = read(0, buf, sizeof buf - 1);
    buf[n > 0 ? n : 0] = 0;
    printf("hello, %s", buf);
    return 0;
}
