/* ktest.c - the kernel's test suite. It runs as init, the first process.
 *
 * Each test runs in a process of its own, so that one that crashes or
 * hangs the wrong way takes only itself down, and prints one line: "ok" or
 * "FAIL" with where it failed. After each test the number of free pages
 * must be what it was before: nothing a process did, or did wrong, may
 * cost the system memory. The expected output is os/tests/ktest.expected;
 * scripts/run_os.py compares.
 *
 * The tests in the second half do what a program must not be able to do,
 * each in a process that is expected to be killed for it with a particular
 * signal, or to get -1 from the system call it abused.
 */
#include "ulib.h"

#define CHECK(cond) do { if (!(cond)) { printf("  check failed at ktest.c line %d\n", __LINE__); return 1; } } while (0)

static int  runner_pid;
static int  global_value = 1234;
static char big[3 * 4096];              /* bss */

/* Run fn in a child; return its wait status. */
static int in_child(int (*fn)(void)) {
    int st = -1, pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) exit(fn());
    if (wait(pid, &st, 0) != pid) return -2;
    return st;
}

/* Start helper with the given arguments (at most 6); its pid. */
static int spawn(const char *a1, const char *a2, const char *a3) {
    char *argv[] = { "helper", (char *)a1, (char *)a2, (char *)a3, 0 };
    int pid = fork();
    if (pid == 0) {
        exec("/bin/helper", argv);
        exit(97);
    }
    return pid;
}

/* Start "helper env" with the environment envp (0: none given) and collect
 * what it prints in buf; its exit status, or -1 if exec refused. */
static int run_env(char **envp, char *buf, int size) {
    int fds[2], st, n = 0, r;
    char *argv[] = { "helper", "env", 0 };
    if (pipe(fds) < 0) return -2;
    int pid = fork();
    if (pid < 0) return -2;
    if (pid == 0) {
        close(1);
        if (dup(fds[1]) != 1) exit(96);
        close(fds[0]); close(fds[1]);
        syscall(SYS_exec, (long)"/bin/helper", (long)argv, (long)envp);
        exit(97);
    }
    close(fds[1]);
    while ((r = read(fds[0], buf + n, size - 1 - n)) > 0) n += r;
    buf[n] = 0;
    close(fds[0]);
    if (wait(pid, &st, 0) != pid || !WIFEXITED(st)) return -2;
    return WEXITSTATUS(st) == 97 ? -1 : WEXITSTATUS(st);
}

/* ---- the system calls ------------------------------------------------------ */
static int t_getpid(void) {
    CHECK(getpid() > runner_pid);
    CHECK(getppid() == runner_pid);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) exit(getppid() != 0 && getpid() != getppid() ? 0 : 1);
    int st;
    CHECK(wait(pid, &st, 0) == pid && st == 0);
    return 0;
}

static int exit_7(void) { return 7; }

static int t_fork_wait(void) {
    int st = 0;
    CHECK(wait(-1, &st, 0) == -1);                  /* no children */
    st = in_child(exit_7);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 7 && !WIFSIGNALED(st));
    /* Two children, waited for by pid in the other order. */
    int a = fork();
    if (a == 0) exit(1);
    int b = fork();
    if (b == 0) exit(2);
    CHECK(a > 0 && b > 0 && a != b);
    CHECK(wait(b, &st, 0) == b && WEXITSTATUS(st) == 2);
    CHECK(wait(b, &st, 0) == -1);                   /* gone */
    CHECK(wait(-1, &st, 0) == a && WEXITSTATUS(st) == 1);
    CHECK(wait(-1, 0, 0) == -1);
    CHECK(wait(runner_pid, &st, 0) == -1);          /* not a child */
    /* A status pointer is optional. */
    a = fork();
    if (a == 0) exit(0);
    CHECK(wait(a, 0, 0) == a);
    return 0;
}

static int t_wnohang(void) {
    int fds[2], st;
    CHECK(pipe(fds) == 0);
    int pid = fork();
    if (pid == 0) {
        char c;
        read(fds[0], &c, 1);                        /* until the parent says go */
        exit(3);
    }
    CHECK(wait(pid, &st, WNOHANG) == 0);
    CHECK(wait(-1, &st, WNOHANG) == 0);
    CHECK(write(fds[1], "x", 1) == 1);
    CHECK(wait(pid, &st, 0) == pid && WEXITSTATUS(st) == 3);
    CHECK(wait(pid, &st, WNOHANG) == -1);
    return 0;
}

/* After fork each side has its own memory: data, bss, heap and stack. */
static int t_fork_memory(void) {
    int  local = 55, to_child[2], to_parent[2], st;
    char c;
    int *heap = sbrk(4096);
    CHECK(heap != (int *)-1);
    heap[0] = 77;
    big[5000] = 9;
    CHECK(pipe(to_child) == 0 && pipe(to_parent) == 0);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        /* The child changes everything, tells the parent, and then checks
         * that what the parent changed afterwards did not reach it. */
        if (global_value != 1234 || local != 55 || heap[0] != 77 || big[5000] != 9) exit(1);
        global_value = 1; local = 2; heap[0] = 3; big[5000] = 4;
        write(to_parent[1], "a", 1);
        read(to_child[0], &c, 1);
        exit(global_value == 1 && local == 2 && heap[0] == 3 && big[5000] == 4 ? 0 : 2);
    }
    CHECK(read(to_parent[0], &c, 1) == 1);
    CHECK(global_value == 1234 && local == 55 && heap[0] == 77 && big[5000] == 9);
    global_value = 10; local = 20; heap[0] = 30; big[5000] = 40;
    CHECK(write(to_child[1], "b", 1) == 1);
    CHECK(wait(pid, &st, 0) == pid && st == 0);
    CHECK(global_value == 10 && local == 20 && heap[0] == 30 && big[5000] == 40);
    return 0;
}

static int t_exec(void) {
    int fds[2], st, n = 0, r;
    char buf[64];
    CHECK(pipe(fds) == 0);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        char *argv[] = { "helper", "echo", "hello", "from", "exec", 0 };
        close(1);
        if (dup(fds[1]) != 1) exit(96);
        close(fds[0]); close(fds[1]);
        exec("/bin/helper", argv);
        exit(97);
    }
    close(fds[1]);
    while ((r = read(fds[0], buf + n, (int)sizeof buf - 1 - n)) > 0) n += r;
    buf[n] = 0;
    CHECK(strcmp(buf, "hello from exec\n") == 0);
    CHECK(wait(pid, &st, 0) == pid && st == 0);

    /* The exit status and the argument count come through. */
    pid = spawn("exit", "42", 0);
    CHECK(wait(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 42);
    pid = spawn("argc", "x", "y");
    CHECK(wait(pid, &st, 0) == pid && WEXITSTATUS(st) == 4);
    /* Open files survive exec: 0, 1, 2 and the pipe's read end. */
    pid = spawn("fds", 0, 0);
    CHECK(wait(pid, &st, 0) == pid && WEXITSTATUS(st) == 4);

    /* Failures leave the caller running. */
    char *argv[] = { "x", 0 };
    CHECK(exec("/bin/no-such-program", argv) == -1);
    CHECK(exec("", argv) == -1);
    static char *many[40];
    for (int i = 0; i < 39; i++) many[i] = "a";
    CHECK(exec("/bin/helper", many) == -1);         /* too many arguments */
    static char huge[5000];
    memset(huge, 'a', sizeof huge - 1);
    char *argv2[] = { "helper", huge, 0 };
    CHECK(exec("/bin/helper", argv2) == -1);        /* too long */
    /* Arguments that fit the kernel's buffer but not, with their pointers,
     * the page they are passed in: exec fails late, when the new address
     * space is already built, and must give all of it back (the runner
     * counts free pages after this test). */
    huge[4085] = 0;
    CHECK(exec("/bin/helper", argv2) == -1);
    CHECK(global_value == 1234);

    /* The environment: a second vector of strings, in order, after argv;
     * none given is an empty one. */
    static char out[256];
    char *env3[] = { "A=1", "B=two words", "C=", 0 };
    CHECK(run_env(env3, out, sizeof out) == 3 && strcmp(out, "A=1\nB=two words\nC=\n") == 0);
    CHECK(run_env(0, out, sizeof out) == 0 && out[0] == 0);
    char *env0[] = { 0 };
    CHECK(run_env(env0, out, sizeof out) == 0 && out[0] == 0);
    /* It is checked like the arguments: their number, their pointers, and
     * the room both need together. */
    for (int i = 0; i < 32; i++) many[i] = "E=1";
    many[32] = 0;
    CHECK(run_env(many, out, sizeof out) == 32);
    many[32] = "E=1"; many[33] = 0;
    CHECK(run_env(many, out, sizeof out) == -1);
    CHECK(run_env((char **)0x80004000u, out, sizeof out) == -1);
    CHECK(run_env((char **)8, out, sizeof out) == -1);
    char *envbad[] = { "A=1", (char *)0x80004000u, 0 };
    CHECK(run_env(envbad, out, sizeof out) == -1);
    huge[2100] = 0;                                 /* twice this is more than the page */
    char *envhuge[] = { huge, 0 }, *arghuge[] = { "helper", huge, 0 };
    CHECK(syscall(SYS_exec, (long)"/bin/helper", (long)arghuge, (long)envhuge) == -1);
    huge[1500] = 0;                                 /* twice this fits */
    CHECK(run_env(envhuge, out, sizeof out) == 1);
    CHECK(global_value == 1234);
    return 0;
}

static int t_pipe(void) {
    int fds[2], st;
    char buf[16];
    CHECK(pipe(fds) == 0);
    CHECK(fds[0] >= 3 && fds[1] > fds[0]);
    CHECK(write(fds[1], "abcde", 5) == 5);
    CHECK(read(fds[0], buf, 3) == 3 && buf[0] == 'a' && buf[2] == 'c');
    CHECK(read(fds[0], buf, 16) == 2 && buf[0] == 'd' && buf[1] == 'e');
    CHECK(write(fds[0], "x", 1) == -1);             /* wrong ends */
    CHECK(read(fds[1], buf, 1) == -1);
    CHECK(write(fds[1], "x", 0) == 0);
    CHECK(close(fds[1]) == 0);
    CHECK(read(fds[0], buf, 16) == 0);              /* end of file */
    CHECK(read(fds[0], buf, 16) == 0);
    CHECK(close(fds[0]) == 0);

    /* More than the pipe holds: the writer has to wait for the reader. */
    CHECK(pipe(fds) == 0);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        close(fds[0]);
        for (int i = 0; i < 20000; i += 100) {
            char out[100];
            for (int j = 0; j < 100; j++) out[j] = (char)((i + j) * 7);
            if (write(fds[1], out, 100) != 100) exit(1);
        }
        exit(0);
    }
    close(fds[1]);
    int total = 0, r;
    static char in[333];
    while ((r = read(fds[0], in, sizeof in)) > 0) {
        for (int j = 0; j < r; j++) CHECK(in[j] == (char)((total + j) * 7));
        total += r;
    }
    CHECK(r == 0 && total == 20000);
    CHECK(wait(pid, &st, 0) == pid && st == 0);

    /* One write of more than the pipe holds, to a reader that is late:
     * nothing is overwritten and nothing is lost. */
    CHECK(pipe(fds) == 0);
    static char out[5000];
    for (int j = 0; j < 5000; j++) out[j] = (char)(j * 11);
    pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        close(fds[0]);
        exit(write(fds[1], out, 5000) == 5000 ? 0 : 1);
    }
    close(fds[1]);
    CHECK(sleep(2) == 0);
    CHECK(wait(pid, &st, WNOHANG) == 0);            /* the writer is still waiting */
    total = 0;
    while ((r = read(fds[0], in, sizeof in)) > 0) {
        for (int j = 0; j < r; j++) CHECK(in[j] == (char)((total + j) * 11));
        total += r;
    }
    CHECK(r == 0 && total == 5000);
    CHECK(wait(pid, &st, 0) == pid && st == 0);
    return 0;
}

/* Writing to a pipe nobody reads: SIGPIPE. */
static int write_closed(void) {
    int fds[2];
    if (pipe(fds) != 0) return 1;
    close(fds[0]);
    write(fds[1], "x", 1);
    return 2;                                       /* not reached */
}

static int t_sigpipe(void) {
    int st = in_child(write_closed);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGPIPE);
    /* A reader that goes away while the writer waits wakes it. */
    int fds[2];
    CHECK(pipe(fds) == 0);
    int pid = fork();
    if (pid == 0) {
        close(fds[0]);
        static char out[4096];
        for (;;) write(fds[1], out, sizeof out);    /* fills the pipe and blocks */
    }
    CHECK(sleep(2) == 0);
    CHECK(close(fds[0]) == 0);
    close(fds[1]);
    CHECK(wait(pid, &st, 0) == pid && WIFSIGNALED(st) && WTERMSIG(st) == SIGPIPE);
    return 0;
}

static int t_fds(void) {
    char c;
    CHECK(read(99, &c, 1) == -1 && write(99, &c, 1) == -1 && close(99) == -1 && dup(99) == -1);
    /* Every number from the end of the table on: what lies behind the
     * table in the kernel is not a file, whatever it holds. */
    for (int fd = 32; fd < 100; fd++)
        CHECK(read(fd, &c, 1) == -1 && write(fd, &c, 1) == -1 && close(fd) == -1 && dup(fd) == -1 && fstat(fd, 0) == -1);
    CHECK(read(-1, &c, 1) == -1 && write(15, &c, 1) == -1 && close(7) == -1);
    int fds[2];
    CHECK(pipe(fds) == 0);
    int d = dup(fds[1]);
    CHECK(d > fds[1]);
    CHECK(close(fds[1]) == 0);
    CHECK(close(fds[1]) == -1);                     /* already closed */
    CHECK(write(d, "q", 1) == 1);                   /* the duplicate still works */
    CHECK(read(fds[0], &c, 1) == 1 && c == 'q');
    CHECK(close(d) == 0);
    CHECK(read(fds[0], &c, 1) == 0);                /* now the last writer is gone */
    /* The table has NOFILE = 32 slots; the lowest free one is used. */
    int n = 0, fd;
    while ((fd = dup(0)) >= 0) n++;
    CHECK(n == 32 - 4);
    CHECK(pipe(fds) == -1);                         /* no room */
    CHECK(close(5) == 0 && dup(0) == 5);
    for (fd = 3; fd < 32; fd++) CHECK(close(fd) == 0);
    CHECK(close(32) == -1 && dup(32) == -1);
    CHECK(open("/dev/console", O_WRONLY) == 3);
    CHECK(write(3, "", 0) == 0 && read(3, &c, 1) == -1);
    CHECK(open("/no/such/file", O_RDONLY) == -1);
    CHECK(open("/dev/console", 77) == -1);
    return 0;
}

static int touch_freed_heap(void) {
    char *p = sbrk(8192);
    p[0] = 1; p[8191] = 2;
    sbrk(-8192);
    return p[4096];                                 /* must fault */
}

static int t_sbrk(void) {
    char *base = sbrk(0);
    CHECK(base != (char *)-1 && ((uint32_t)base & 4095) == 0);
    int before = freemem();
    CHECK(sbrk(10 * 4096) == base);
    CHECK(freemem() == before);                     /* nothing until it is touched */
    for (int i = 0; i < 10 * 4096; i += 1024) CHECK(base[i] == 0);
    for (int i = 0; i < 10 * 4096; i += 1024) base[i] = (char)i;
    CHECK(before - freemem() >= 10 && before - freemem() <= 11);
    CHECK(sbrk(0) == base + 10 * 4096);
    CHECK(sbrk(-10 * 4096) == base + 10 * 4096);
    CHECK(sbrk(0) == base);
    CHECK(before - freemem() <= 1);                 /* the pages came back (a page table may stay) */
    CHECK(sbrk(100) == base && sbrk(0) == base + 100);
    base[99] = 5;
    CHECK(sbrk(-100) == base + 100);
    CHECK(sbrk(-1) == (void *)-1);                  /* below where the heap starts */
    CHECK(sbrk(0x7fffffff) == (void *)-1);
    CHECK(sbrk(0x70000000) == (void *)-1);
    CHECK(sbrk(0) == base);
    /* More than is free is promised; more than the machine has is not. */
    CHECK(sbrk(64 << 20) == (void *)-1 && sbrk(0) == base);
    CHECK(sbrk(3 << 20) == base && sbrk(64 << 20) == (void *)-1 && sbrk(-(3 << 20)) == base + (3 << 20));
    CHECK(sbrk(0) == base);
    /* Memory given back reads as zeros when asked for again. */
    CHECK(sbrk(4096) == base && base[99] == 0);
    int st = in_child(touch_freed_heap);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGSEGV);
    return 0;
}

static int t_sleep(void) {
    int t0 = uptime();
    CHECK(sleep(3) == 0);
    int t1 = uptime();
    CHECK(t1 - t0 >= 3 && t1 - t0 <= 5);
    CHECK(sleep(0) == 0);
    CHECK(yield() == 0);
    return 0;
}

/* A program that never gives up the processor does not stop the others:
 * the parent gets to run again and can kill it. */
static int t_kill(void) {
    int fds[2], st;
    char c;
    CHECK(pipe(fds) == 0);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        write(fds[1], "r", 1);
        for (;;) { }
    }
    CHECK(read(fds[0], &c, 1) == 1);                /* it is running */
    CHECK(sleep(2) == 0);
    CHECK(kill(pid, 0) == 0);
    CHECK(wait(pid, &st, WNOHANG) == 0);
    CHECK(kill(pid, SIGKILL) == 0);
    CHECK(wait(pid, &st, 0) == pid && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL && !WIFEXITED(st));
    CHECK(kill(pid, 0) == -1 && kill(pid, SIGKILL) == -1);      /* no longer there */
    CHECK(kill(12345, SIGKILL) == -1 && kill(-1, SIGKILL) == -1 && kill(0, SIGKILL) == -1);
    CHECK(kill(getpid(), 99) == -1 && kill(getpid(), -3) == -1);

    /* The same for a program that was exec'd. */
    pid = spawn("spin", 0, 0);
    CHECK(sleep(2) == 0);
    CHECK(kill(pid, SIGINT) == 0);
    CHECK(wait(pid, &st, 0) == pid && WTERMSIG(st) == SIGINT);

    /* Processes that sleep in the kernel: in read, in sleep, in wait. */
    pid = fork();
    if (pid == 0) { read(fds[0], &c, 1); exit(0); }
    int pid2 = fork();
    if (pid2 == 0) { sleep(1000000); exit(0); }
    int pid3 = fork();
    if (pid3 == 0) {
        if (fork() == 0) { sleep(4); exit(0); }
        wait(-1, 0, 0);
        exit(0);
    }
    CHECK(pid > 0 && pid2 > 0 && pid3 > 0);
    CHECK(sleep(1) == 0);
    CHECK(kill(pid, SIGTERM) == 0 && kill(pid2, SIGTERM) == 0 && kill(pid3, SIGTERM) == 0);
    CHECK(wait(pid, &st, 0) == pid && WTERMSIG(st) == SIGTERM);
    CHECK(wait(pid2, &st, 0) == pid2 && WTERMSIG(st) == SIGTERM);
    CHECK(wait(pid3, &st, 0) == pid3 && WTERMSIG(st) == SIGTERM);
    CHECK(sleep(5) == 0);       /* pid3's child ends by itself and goes to init */
    /* A process can kill itself. */
    pid = fork();
    if (pid == 0) { kill(getpid(), SIGTERM); exit(0); }
    CHECK(wait(pid, &st, 0) == pid && WTERMSIG(st) == SIGTERM);
    return 0;
}

/* The slot of process pid in the table, through procinfo; -1 if none. */
static int info_of(int pid, struct procinfo *pi) {
    int r;
    for (int slot = 0; (r = procinfo(slot, pi)) >= 0; slot++)
        if (r == 1 && pi->pid == pid) return slot;
    return -1;
}

/* Process groups (a shell's jobs), signals a process will not take, the
 * process table as ps sees it, and the console's control call. */
static int t_groups(void) {
    struct procinfo pi;
    int st, me = getpid(), fds[2];
    char c;
    CHECK(info_of(me, &pi) >= 0 && pi.ppid == runner_pid && pi.pgid == runner_pid && pi.state == 2);
    CHECK(pi.pages > 3 && strcmp(pi.name, "init") == 0);
    /* The runner waits for us (or is about to again: an orphan's end wakes
     * it; with several processors it can be running on another one then,
     * state 2, which with one processor only this process can be). */
    CHECK(info_of(runner_pid, &pi) >= 0 && pi.ppid == 0 && (pi.state == 3 || pi.state == 1 || pi.state == 2));
    CHECK(info_of(12345, &pi) == -1);
    CHECK(procinfo(-1, &pi) == -1 && procinfo(32, &pi) == -1 && procinfo(1000000, &pi) == -1);
    CHECK(procinfo(0, (struct procinfo *)0x80004000u) == -1 && procinfo(0, (struct procinfo *)8) == -1);
    CHECK(procinfo(0, (struct procinfo *)(void *)info_of) == -1);     /* its own code: read-only */
    /* The processors: this process is running on one of them; the switch
     * for the two kinds is there only in a machine that has two. */
    struct cpuinfo cis[CPU_MAX + 1], ci;
    int n = cpu(CPU_INFO, 0, 0), nf = 0, here = 0;
    CHECK(n >= 1 && n <= CPU_MAX);
    memset(cis, 0x55, sizeof cis);
    CHECK(cpu(CPU_INFO, CPU_MAX, cis) == n && cis[n].pid == 0x55555555);    /* no more written than there are */
    for (int i = 0; i < n; i++) { nf += cis[i].fast != 0; here += cis[i].pid == me; }
    CHECK(nf < n && here == 1);
    ci = cis[0];
    CHECK(cpu(CPU_INFO, 1, &ci) == n && ci.pid != 0x55555555);
    CHECK(cpu(CPU_INFO, -1, cis) == -1 && cpu(CPU_INFO, CPU_MAX + 1, cis) == -1);
    CHECK(cpu(CPU_INFO, 1, (void *)0x80004000u) == -1 && cpu(CPU_INFO, 1, (void *)8) == -1);
    CHECK(cpu(CPU_INFO, 1, (void *)info_of) == -1);
    CHECK(cpu(2, 0, 0) == -1 && cpu(-1, 0, 0) == -1 && cpu(CPU_KINDS, 2, 0) == -1 && cpu(CPU_KINDS, -1, 0) == -1);
    if (nf == 0) CHECK(ci.heeded == 0 && cpu(CPU_KINDS, 0, 0) == -1 && cpu(CPU_KINDS, 1, 0) == -1);
    else CHECK(ci.heeded == 1 && cpu(CPU_KINDS, 0, 0) == 1 && cpu(CPU_KINDS, 0, 0) == 0 && cpu(CPU_KINDS, 1, 0) == 0 && cpu(CPU_KINDS, 1, 0) == 1);

    /* A group of its own; children are born into it; killpg reaches all
     * of the group and nobody else. */
    CHECK(setpgid(0, 0) == 0 && info_of(me, &pi) >= 0 && pi.pgid == me);
    CHECK(pipe(fds) == 0);
    int a = fork();
    if (a == 0) { write(fds[1], "a", 1); sleep(1000000); exit(0); }
    int b = fork();
    if (b == 0) { setpgid(0, 0); write(fds[1], "b", 1); sleep(1000000); exit(0); }
    int d = fork();
    if (d == 0) { write(fds[1], "d", 1); sleep(1000000); exit(0); }
    CHECK(a > 0 && b > 0 && d > 0);
    CHECK(read(fds[0], &c, 1) == 1 && read(fds[0], &c, 1) == 1 && read(fds[0], &c, 1) == 1);
    CHECK(info_of(a, &pi) >= 0 && pi.pgid == me && pi.ppid == me);
    CHECK(info_of(b, &pi) >= 0 && pi.pgid == b);
    CHECK(setpgid(d, b) == 0 && info_of(d, &pi) >= 0 && pi.pgid == b);      /* a child, into another group */
    CHECK(setpgid(runner_pid, me) == -1 && setpgid(12345, 0) == -1 && setpgid(-1, 0) == -1 && setpgid(0, -5) == -1);
    CHECK(killpg(b, 0) == 0 && killpg(12345, SIGTERM) == -1 && killpg(0, SIGTERM) == -1 && killpg(-1, SIGTERM) == -1);
    CHECK(killpg(b, 99) == -1);
    CHECK(killpg(b, SIGTERM) == 0);
    CHECK(wait(b, &st, 0) == b && WTERMSIG(st) == SIGTERM);
    CHECK(wait(d, &st, 0) == d && WTERMSIG(st) == SIGTERM);
    CHECK(wait(a, &st, WNOHANG) == 0);                                      /* not in that group */
    CHECK(killpg(b, 0) == -1);                                              /* nobody is left in it */

    /* SIGINT and SIGTERM can be refused, and the refusal is inherited;
     * nothing else can. The group signal passes over those who refuse. */
    CHECK(sigign(1u << SIGTERM) == 0 && sigign(0xffffffffu) == (int)(1u << SIGTERM));
    CHECK(sigign((1u << SIGINT) | (1u << SIGTERM)) == (int)SIG_IGNORABLE);
    int e = fork();
    if (e == 0) { write(fds[1], "e", 1); sleep(1000000); exit(0); }
    CHECK(e > 0 && read(fds[0], &c, 1) == 1);
    CHECK(kill(e, SIGTERM) == 0 && kill(e, SIGINT) == 0 && kill(me, SIGINT) == 0);
    CHECK(sleep(2) == 0 && wait(e, &st, WNOHANG) == 0);                     /* still there, and so are we */
    CHECK(info_of(e, &pi) >= 0 && pi.pgid == me);
    CHECK(killpg(me, SIGINT) == 0);                                        /* a takes it; e and we do not */
    CHECK(wait(a, &st, 0) == a && WTERMSIG(st) == SIGINT);
    CHECK(wait(e, &st, WNOHANG) == 0);
    CHECK(kill(e, SIGKILL) == 0 && wait(e, &st, 0) == e && WTERMSIG(st) == SIGKILL);
    /* A fault is not a signal one can refuse. */
    e = fork();
    if (e == 0) { sigign(0xffffffffu); exit(*(volatile int *)0); }
    CHECK(wait(e, &st, 0) == e && WTERMSIG(st) == SIGSEGV);
    CHECK(sigign(0) == (int)SIG_IGNORABLE);

    /* A process that waits for a pipe is seen asleep, a dead one as a zombie. */
    int rd[2];
    CHECK(pipe(rd) == 0);
    e = fork();
    if (e == 0) { read(rd[0], &c, 1); exit(0); }
    CHECK(e > 0 && sleep(1) == 0 && info_of(e, &pi) >= 0 && pi.state == 3);
    CHECK(write(rd[1], "x", 1) == 1 && sleep(1) == 0 && info_of(e, &pi) >= 0 && pi.state == 4 && pi.pages == 0);
    CHECK(wait(e, &st, 0) == e && info_of(e, &pi) == -1);

    /* The console's control call. */
    CHECK(consctl(CONS_ISATTY, 0) == 1 && consctl(CONS_ISATTY, fds[0]) == 0 && consctl(CONS_ISATTY, 99) == 0);
    CHECK(consctl(CONS_GETMODE, 0) == 0 && consctl(CONS_SETMODE, 2) == -1 && consctl(CONS_SETMODE, CONS_RAW) == 0);
    CHECK(consctl(CONS_GETMODE, 0) == CONS_RAW && consctl(CONS_SETMODE, 0) == 0 && consctl(CONS_GETMODE, 0) == 0);
    CHECK(consctl(CONS_GETFG, 0) == 0 && consctl(CONS_SETFG, me) == 0 && consctl(CONS_GETFG, 0) == me);
    CHECK(consctl(CONS_SETFG, 0) == 0 && consctl(CONS_INTR, 0) == 0 && consctl(99, 0) == -1);
    /* Nothing is typed at these tests: no byte is waiting. An argument is refused. */
    CHECK(consctl(CONS_AVAIL, 0) == 0 && consctl(CONS_AVAIL, 1) == -1 && consctl(CONS_AVAIL, (int)0x80000000) == -1);
    return 0;
}

/* Three processes that only compute all get the processor and finish. */
static int t_timeslice(void) {
    int fds[2], st;
    CHECK(pipe(fds) == 0);
    int t0 = uptime();
    for (int i = 0; i < 3; i++) {
        int pid = fork();
        CHECK(pid >= 0);
        if (pid == 0) {
            volatile uint32_t x = 0;
            int t = uptime();
            while (uptime() - t < 4) x++;           /* at least four ticks of work */
            char c = (char)('A' + i);
            write(fds[1], &c, 1);
            exit(0);
        }
    }
    int seen = 0;
    for (int i = 0; i < 3; i++) {
        char c;
        CHECK(read(fds[0], &c, 1) == 1 && c >= 'A' && c <= 'C');
        seen |= 1 << (c - 'A');
    }
    CHECK(seen == 7);
    for (int i = 0; i < 3; i++) CHECK(wait(-1, &st, 0) > 0 && st == 0);
    /* Had they run one after the other it would have taken 12 ticks. */
    CHECK(uptime() - t0 < 10);
    return 0;
}

/* The stack grows as it is used, up to its limit. */
static int recurse(int depth) {
    volatile char frame[1000];
    frame[0] = (char)depth;
    frame[999] = (char)depth;
    if (depth == 0) return 0;
    return recurse(depth - 1) + (frame[0] == (char)depth && frame[999] == (char)depth ? 1 : 0);
}
static int recurse_100(void) { return recurse(100) == 100 ? 0 : 1; }
static int recurse_for_ever(void) { return recurse(1000000); }

static int t_stack(void) {
    int before = freemem();
    int st = in_child(recurse_100);                 /* about 100 KiB */
    CHECK(st == 0);
    CHECK(freemem() == before);
    st = in_child(recurse_for_ever);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGSEGV);
    return 0;
}

static int t_console(void) {
    char line[64];
    printf("type a line>");
    int n = read(0, line, sizeof line - 1);
    CHECK(n > 0);
    line[n] = 0;
    printf("read %d bytes: %s", n, line);
    CHECK(strcmp(line, "hello kernel\n") == 0);
    return 0;
}

/* ---- what must not be possible --------------------------------------------- */
#define KERNEL_ADDR   0x80004000u       /* the start of the kernel's code */
#define KERNEL_DATA   0x80100000u       /* somewhere in the kernel's free memory */
#define FIRMWARE_ADDR 0x80000000u
#define UART_ADDR     0x10000000u
#define TIMER_ADDR    0x0200bff8u
#define DEVMAP_ADDR   0xf000bff8u       /* where the kernel maps the timer for itself */

static volatile uint32_t sink;
static int rd(uint32_t addr) { sink = *(volatile uint32_t *)addr; return 0; }
static int wr(uint32_t addr) { *(volatile uint32_t *)addr = 0xdeadbeefu; return 0; }
static int jump(uint32_t addr) { ((void (*)(void))addr)(); return 0; }

static int c_read_null(void)       { return rd(0); }
static int c_write_null(void)      { return wr(0); }
static int c_read_low(void)        { return rd(0xfffc); }
static int c_jump_null(void)       { return jump(0); }
static int c_read_kernel(void)     { return rd(KERNEL_ADDR); }
static int c_write_kernel(void)    { return wr(KERNEL_ADDR); }
static int c_write_kdata(void)     { return wr(KERNEL_DATA); }
static int c_jump_kernel(void)     { return jump(KERNEL_ADDR); }
static int c_read_firmware(void)   { return rd(FIRMWARE_ADDR); }
static int c_write_firmware(void)  { return wr(FIRMWARE_ADDR); }
static int c_read_uart(void)       { return rd(UART_ADDR); }
static int c_write_uart(void)      { return wr(UART_ADDR); }
static int c_write_timer(void)     { return wr(TIMER_ADDR); }
static int c_read_devmap(void)     { return rd(DEVMAP_ADDR); }
static int c_write_devmap(void)    { return wr(DEVMAP_ADDR); }
static int c_read_top(void)        { return rd(0xfffffffcu); }
static int c_read_unmapped(void)   { return rd(0x40000000u); }
static int c_write_text(void)      { return wr((uint32_t)&c_read_null); }
static int c_write_rodata(void)    { return wr((uint32_t)"constant"); }
static int c_exec_data(void) {
    static uint32_t code[2] = { 0x00008067u, 0 };   /* ret */
    return jump((uint32_t)code);
}
static int c_exec_stack(void) {
    volatile uint32_t code[2] = { 0x00008067u, 0 };
    return jump((uint32_t)code);
}
static int c_illegal(void)   { __asm__ volatile(".word 0"); return 0; }
static int c_csr_read(void)  { __asm__ volatile("csrr t0, sstatus"); return 0; }
static int c_csr_satp(void)  { __asm__ volatile("csrw satp, zero"); return 0; }
static int c_csr_stvec(void) { __asm__ volatile("csrw stvec, zero"); return 0; }
static int c_csr_mstatus(void) { __asm__ volatile("csrr t0, mstatus"); return 0; }
static int c_sret(void)      { __asm__ volatile("sret"); return 0; }
static int c_mret(void)      { __asm__ volatile("mret"); return 0; }
static int c_sfence(void)    { __asm__ volatile("sfence.vma"); return 0; }
static int c_ebreak(void)    { __asm__ volatile(".option push; .option norvc; ebreak; .option pop"); return 0; }
/* The interrupt-enable bit of user mode's status is not user mode's to
 * clear: there is no way to stop the timer. A loop that tries is killed
 * like any other. */

static const struct crash { const char *name; int (*fn)(void); int sig; } crashes[] = {
    { "read address 0", c_read_null, SIGSEGV },
    { "write address 0", c_write_null, SIGSEGV },
    { "read below the program", c_read_low, SIGSEGV },
    { "jump to address 0", c_jump_null, SIGSEGV },
    { "read kernel memory", c_read_kernel, SIGSEGV },
    { "write kernel code", c_write_kernel, SIGSEGV },
    { "write kernel data", c_write_kdata, SIGSEGV },
    { "jump into the kernel", c_jump_kernel, SIGSEGV },
    { "read firmware memory", c_read_firmware, SIGSEGV },
    { "write firmware memory", c_write_firmware, SIGSEGV },
    { "read the UART", c_read_uart, SIGSEGV },
    { "write the UART", c_write_uart, SIGSEGV },
    { "write the timer", c_write_timer, SIGSEGV },
    { "read the kernel's device mapping", c_read_devmap, SIGSEGV },
    { "write the kernel's device mapping", c_write_devmap, SIGSEGV },
    { "read the top of the address space", c_read_top, SIGSEGV },
    { "read unmapped memory", c_read_unmapped, SIGSEGV },
    { "write own code", c_write_text, SIGSEGV },
    { "write own constants", c_write_rodata, SIGSEGV },
    { "execute data", c_exec_data, SIGSEGV },
    { "execute the stack", c_exec_stack, SIGSEGV },
    { "illegal instruction", c_illegal, SIGILL },
    { "read sstatus", c_csr_read, SIGILL },
    { "write satp", c_csr_satp, SIGILL },
    { "write stvec", c_csr_stvec, SIGILL },
    { "read mstatus", c_csr_mstatus, SIGILL },
    { "sret", c_sret, SIGILL },
    { "mret", c_mret, SIGILL },
    { "sfence.vma", c_sfence, SIGILL },
    { "ebreak", c_ebreak, SIGTRAP },
};

static int t_crashes(void) {
    int bad = 0;
    for (unsigned i = 0; i < sizeof crashes / sizeof crashes[0]; i++) {
        int st = in_child(crashes[i].fn);
        if (!WIFSIGNALED(st) || WTERMSIG(st) != crashes[i].sig) {
            printf("  %s: status %x, expected signal %d\n", crashes[i].name, st, crashes[i].sig);
            bad++;
        }
    }
    printf("  %d of %d forbidden actions ended the process with the right signal\n",
           (int)(sizeof crashes / sizeof crashes[0]) - bad, (int)(sizeof crashes / sizeof crashes[0]));
    return bad;
}

/* System calls given pointers the caller has no right to: -1, no harm. */
static int t_bad_pointers(void) {
    int fds[2], st;
    char buf[8];
    static const uint32_t bad[] = { 0, 0xfffc, KERNEL_ADDR, KERNEL_DATA, FIRMWARE_ADDR, UART_ADDR,
                                    DEVMAP_ADDR, 0x40000000u, 0x7fffffffu, 0xfffffffcu };
    CHECK(pipe(fds) == 0);
    for (unsigned i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        void *p = (void *)bad[i];
        CHECK(write(fds[1], "12345678", 8) == 8);
        CHECK(read(fds[0], p, 8) == -1);                    /* would write there */
        CHECK(read(fds[0], buf, 8) == 8 && buf[0] == '1' && buf[7] == '8');     /* nothing was lost */
        CHECK(write(fds[1], p, 8) == -1);                   /* would read there */
        CHECK(write(1, p, 1) == -1);
        CHECK(pipe(p) == -1);
        CHECK(exec(p, (char *[]){ "x", 0 }) == -1);
        CHECK(exec("/bin/helper", p) == -1);
        if (p) CHECK(exec("/bin/helper", (char *[]){ "helper", p, 0 }) == -1);
        CHECK(open(p, O_RDONLY) == -1);
        int pid = fork();
        if (pid == 0) exit(0);
        CHECK(pid > 0);
        CHECK(sleep(1) == 0);
        if (p) CHECK(wait(pid, p, 0) == -1);                /* the status cannot be stored */
        CHECK(wait(pid, &st, 0) == pid && st == 0);         /* and the child is still there to wait for */
    }
    /* Read-only memory of the caller's own is no better for a call that
     * writes: its own code, its constants. */
    CHECK(write(fds[1], "12345678", 8) == 8);
    CHECK(read(fds[0], (void *)&t_bad_pointers, 8) == -1);
    CHECK(read(fds[0], (void *)"constant", 8) == -1);
    CHECK(pipe((int *)(void *)&t_bad_pointers) == -1);
    CHECK(read(fds[0], buf, 8) == 8);
    /* A buffer that starts in the caller's memory and runs out of it. */
    char *end = sbrk(0);
    CHECK(sbrk(4096) == end);
    end[4095] = 'z';
    CHECK(write(fds[1], end + 4090, 100) == 6);             /* what could be read was written */
    CHECK(read(fds[0], buf, 8) == 6 && buf[5] == 'z');
    /* A string that is not terminated before its memory ends. */
    memset(end, 'a', 4096);
    CHECK(open(end + 4000, O_RDONLY) == -1);
    CHECK(exec(end + 4090, (char *[]){ "x", 0 }) == -1);
    /* A path longer than the kernel's buffer for one. */
    static char longpath[600];
    memset(longpath, 'p', sizeof longpath - 1);
    CHECK(open(longpath, O_RDONLY) == -1);
    CHECK(exec(longpath, (char *[]){ "x", 0 }) == -1);
    /* Numbers that are not system calls. */
    CHECK(syscall(0, 0, 0, 0) == -1 && syscall(SYS_COUNT, 0, 0, 0) == -1 && syscall(-1, 0, 0, 0) == -1);
    CHECK(syscall(0x7fffffff, 1, 2, 3) == -1);
    CHECK(read(0, buf, -1) == -1 && write(1, buf, -5) == -1);
    return 0;
}

/* A program that takes all the memory there is gets killed (SIGKILL: it
 * did nothing wrong but there is no way to go on); the system goes on,
 * and the pages come back: the check after every test. */
static int eat_memory(void) {
    for (;;) {
        char *p = sbrk(4096);
        if (p == (char *)-1) return 1;
        *p = 1;
    }
}

static int t_out_of_memory(void) {
    int st = in_child(eat_memory);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL);
    /* The same through a system call that has to write to a page that is
     * not there yet: the call fails, nobody is killed for it. */
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        int fds[2];
        if (pipe(fds) != 0) exit(1);
        char *base = sbrk(0);
        for (;;) {
            char *p = sbrk(4096);
            if (p == (char *)-1) exit(2);
            if (freemem() == 0) {
                if (write(fds[1], "x", 1) != 1) exit(3);
                exit(read(fds[0], p, 1) == -1 && base[0] == 1 ? 0 : 4);
            }
            *p = 1;
        }
    }
    CHECK(wait(pid, &st, 0) == pid && st == 0);
    return 0;
}

/* A program that forks until it cannot: fork fails cleanly, and the
 * system has room again once the processes are gone. */
static int t_fork_bomb(void) {
    int fds[2], pids[64], n = 0, st;
    CHECK(pipe(fds) == 0);
    for (;;) {
        int pid = fork();
        if (pid < 0) break;
        if (pid == 0) {
            char c;
            read(fds[0], &c, 1);                    /* until killed */
            exit(0);
        }
        CHECK(n < 64);
        pids[n++] = pid;
    }
    CHECK(n >= 20 && n <= 30);                      /* the process table has 32 slots */
    CHECK(fork() == -1);
    for (int i = 0; i < n; i++) CHECK(kill(pids[i], SIGKILL) == 0);
    for (int i = 0; i < n; i++) CHECK(wait(pids[i], &st, 0) == pids[i] && WTERMSIG(st) == SIGKILL);
    int pid = fork();                               /* there is room again */
    if (pid == 0) exit(0);
    CHECK(pid > 0 && wait(pid, &st, 0) == pid && st == 0);
    return 0;
}

/* Forking with almost no memory left: fork fails before the system is in
 * trouble, and the processes it did make are whole. */
static int t_fork_no_memory(void) {
    int st;
    /* Leave about 60 pages free. */
    while (freemem() > 60) {
        char *p = sbrk(4096);
        CHECK(p != (char *)-1);
        *p = 1;
    }
    int made = 0, failed = 0;
    int fds[2];
    CHECK(pipe(fds) == 0);
    int pids[30];
    for (int i = 0; i < 30 && !failed; i++) {
        int pid = fork();
        if (pid == 0) {
            char c;
            close(fds[1]);
            global_value = i;                       /* a page of its own */
            exit(read(fds[0], &c, 1) == 1 && c == 'k' && global_value == i ? 0 : 1);
        }
        if (pid < 0) failed = 1; else pids[made++] = pid;
    }
    CHECK(failed && made >= 2 && made < 30);
    CHECK(freemem() > 0);
    /* Each of them runs to its end. */
    for (int i = 0; i < made; i++) CHECK(write(fds[1], "k", 1) == 1);
    for (int i = 0; i < made; i++) CHECK(wait(pids[i], &st, 0) == pids[i] && st == 0);
    return 0;
}

/* ---- the runner -------------------------------------------------------------- */
/* The neural engine through its system call (docs/NPU.md): two products
 * against the same sums made here, a copy longer than a page there and
 * back, and what the kernel must refuse. Without the engine the call
 * fails and there is nothing to test. */
#define NK 5                            /* inputs per output */
static int same(const int8_t *a, const int8_t *b, unsigned n) {
    for (unsigned i = 0; i < n; i++)
        if (a[i] != b[i]) return 0;
    return 1;
}
static int8_t  n_abuf[8192], n_back[8192];
static int8_t  n_wbuf[2 * NK * 8];
static int32_t n_bias[16], n_raw[2 * 8 * 8];
static int t_npu(void) {
    struct npu_cmd c[8];
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_LOAD_A; c[0].addr = (uint32_t)n_abuf; c[0].len = 1;
    if (npu(c, 1) == -1) {
        printf("  (no neural engine here)\n");
        return 0;
    }
    uint32_t seed = 12345;
    for (unsigned i = 0; i < sizeof n_abuf; i++) { seed = seed * 1664525u + 1013904223u; n_abuf[i] = (int8_t)(seed >> 24); }
    for (unsigned i = 0; i < sizeof n_wbuf; i++) { seed = seed * 1664525u + 1013904223u; n_wbuf[i] = (int8_t)(seed >> 24); }
    for (unsigned i = 0; i < 16; i++) n_bias[i] = (int32_t)(i * 1000) - 7000;
    /* All of A (2048 words of this memory, two pages of the kernel's) there and back. */
    c[0].len = 2048;
    c[1].cmd = NPU_STORE_A; c[1].addr = (uint32_t)n_back; c[1].len = 2048;
    CHECK(npu(c, 2) == 2);
    CHECK(same(n_abuf, n_back, sizeof n_abuf));
    /* Sixteen outputs of five inputs for eight rows at once, with the
     * bias, as raw sums: byte 8k + i of A is input k of row i, byte
     * 8(tK + k) + j of W the weight of input k for output 8t + j. */
    c[0].len = NK * 2; c[0].laddr = 8 * 100;                        /* A's words 100.. */
    c[1].cmd = NPU_LOAD_W; c[1].addr = (uint32_t)n_wbuf; c[1].len = sizeof n_wbuf / 4; c[1].laddr = 8 * 40;
    c[2].cmd = NPU_LOAD_O; c[2].addr = (uint32_t)n_bias; c[2].len = 16; c[2].laddr = 8 * 60;
    c[3].cmd = NPU_MATMUL; c[3].abase = 100; c[3].wbase = 40; c[3].k = NK; c[3].obase = 0;
    c[3].flags = NPU_RAW | NPU_BIAS; c[3].nt = 2; c[3].bbase = 60;
    c[4].cmd = NPU_STORE_O; c[4].addr = (uint32_t)n_raw; c[4].len = 2 * 8 * 8; c[4].laddr = 0;
    /* The same with ReLU, a shift of 6 and saturation, into A's words 200... */
    c[5] = c[3]; c[5].obase = 200; c[5].flags = NPU_RELU | NPU_BIAS | NPU_SHIFT(6);
    c[6].cmd = NPU_STORE_A; c[6].addr = (uint32_t)n_back; c[6].len = 2 * 8 * 2; c[6].laddr = 8 * 200;
    CHECK(npu(c, 7) == 7);
    for (int t = 0; t < 2; t++)
        for (int j = 0; j < 8; j++)
            for (int i = 0; i < 8; i++) {
                int32_t acc = n_bias[8 * t + j];
                for (int k = 0; k < NK; k++) acc += n_abuf[8 * k + i] * n_wbuf[8 * (t * NK + k) + j];
                CHECK(n_raw[8 * (8 * t + j) + i] == acc);
                int32_t q = acc < 0 ? 0 : (acc + 32) >> 6;
                CHECK(n_back[8 * (8 * t + j) + i] == (q > 127 ? 127 : q));
            }
    /* Refused: lists and memory that are not the caller's to read or to
     * write, and more than the kernel will wait for. */
    static const uint32_t bad[] = { 0, KERNEL_ADDR, KERNEL_DATA, FIRMWARE_ADDR, UART_ADDR, DEVMAP_ADDR, 0xfffffffcu };
    for (unsigned i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        CHECK(npu((void *)bad[i], 1) == -1);
        for (uint32_t cmd = NPU_LOAD_W; cmd <= NPU_STORE_O; cmd++) {
            memset(c, 0, sizeof c);
            c[0].cmd = cmd; c[0].addr = bad[i]; c[0].len = 1;
            CHECK(npu(c, 1) == -1);
        }
    }
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_STORE_A; c[0].addr = (uint32_t)&t_npu & ~3u; c[0].len = 1;       /* its own code */
    CHECK(npu(c, 1) == -1);
    c[0].addr = (uint32_t)n_back + 2; CHECK(npu(c, 1) == -1);                        /* not a word's address */
    c[0].addr = (uint32_t)n_back; c[0].len = NPU_MAX_WORDS + 1; CHECK(npu(c, 1) == -1);
    c[0].cmd = 0; c[0].len = 1; CHECK(npu(c, 1) == -1);
    c[0].cmd = 7; CHECK(npu(c, 1) == -1);
    c[0].cmd = NPU_MATMUL; c[0].nt = NPU_MAX_TILES + 1; c[0].k = 1; CHECK(npu(c, 1) == -1);
    c[0].nt = 1; c[0].k = NPU_MAX_K + 1; CHECK(npu(c, 1) == -1);
    /* As many commands as a list may have, each a copy of nothing; one more is refused. */
    static struct npu_cmd many[NPU_MAX_CMDS + 1];
    for (unsigned i = 0; i <= NPU_MAX_CMDS; i++) many[i].cmd = NPU_LOAD_A;
    CHECK(npu(many, NPU_MAX_CMDS) == (int)NPU_MAX_CMDS);
    CHECK(npu(many, NPU_MAX_CMDS + 1) == -1);
    /* A list that fails in the middle did what came before: the second
     * command is refused, the first has stored. */
    memset(n_back, 0, 8);
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_STORE_A; c[0].addr = (uint32_t)n_back; c[0].len = 2; c[0].laddr = 8 * 100;
    c[1].cmd = NPU_STORE_A; c[1].addr = KERNEL_DATA; c[1].len = 1;
    CHECK(npu(c, 2) == -1);
    CHECK(same(n_back, n_abuf, 8));
    /* ... and nothing that comes after: a third command that would load
     * other bytes over the same two words of A has not been carried out. */
    memset(n_back, 0, 8);
    c[2].cmd = NPU_LOAD_A; c[2].addr = (uint32_t)n_abuf + 64; c[2].len = 2; c[2].laddr = 8 * 100;
    CHECK(!same(n_abuf + 64, n_abuf, 8));
    CHECK(npu(c, 3) == -1);
    CHECK(same(n_back, n_abuf, 8));
    memset(n_back, 0, 8);
    CHECK(npu(c, 1) == 1);
    CHECK(same(n_back, n_abuf, 8));
    /* The longest product allowed ends; a list with two of them is more
     * than the kernel will wait for and stops before the second, and so
     * does one whose copies add up to too much. */
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_MATMUL; c[0].nt = NPU_MAX_TILES; c[0].k = NPU_MAX_K;
    CHECK(npu(c, 1) == 1);
    c[1] = c[0];
    CHECK(npu(c, 2) == -1);
    for (int i = 0; i < 8; i++) { c[i].cmd = NPU_LOAD_W; c[i].addr = (uint32_t)n_abuf; c[i].len = 2048; c[i].nt = 0; c[i].k = 0; }
    CHECK(npu(c, 8) == 8);                                  /* 8 * 2048 * 5 cycles: 81,920 */
    for (int i = 0; i < 20; i++) many[i] = c[0];
    CHECK(npu(many, 19) == 19 && npu(many, 20) == -1);      /* 19 * 10,240 fits, 20 does not... */
    many[19].cmd = NPU_STORE_A; many[19].addr = (uint32_t)n_back; many[19].len = 1040; many[19].laddr = 0;
    CHECK(npu(many, 20) == 20);                             /* ... and 194,560 + 5,200 just does */
    many[19].len = 1089;
    CHECK(npu(many, 20) == -1);
    return 0;
}

static const struct test { const char *name; int (*fn)(void); } tests[] = {
    { "getpid, getppid", t_getpid },
    { "fork, exit, wait", t_fork_wait },
    { "wait without waiting", t_wnohang },
    { "memory after fork is private", t_fork_memory },
    { "exec", t_exec },
    { "pipes", t_pipe },
    { "writing to a pipe without a reader", t_sigpipe },
    { "file descriptors", t_fds },
    { "sbrk", t_sbrk },
    { "sleep, uptime, yield", t_sleep },
    { "kill", t_kill },
    { "process groups, refused signals, the process table", t_groups },
    { "time slices", t_timeslice },
    { "stack growth and its limit", t_stack },
    { "console input", t_console },
    { "forbidden actions", t_crashes },
    { "bad pointers in system calls", t_bad_pointers },
    { "running out of memory", t_out_of_memory },
    { "fork until it fails", t_fork_bomb },
    { "fork with little memory", t_fork_no_memory },
    { "the neural engine", t_npu },
};

int main(void) {
    int failed = 0, st;
    runner_pid = getpid();
    printf("kernel tests, running as pid %d\n", runner_pid);
    /* init's own duty, tested first: a process whose parent is gone
     * becomes init's child, and init can wait for it. */
    int pid = fork();
    if (pid == 0) {
        if (fork() == 0) { sleep(2); exit(5); }
        exit(4);
    }
    int ok = wait(pid, &st, 0) == pid && WEXITSTATUS(st) == 4;
    int orphan = wait(-1, &st, 0);
    ok = ok && orphan > pid && WEXITSTATUS(st) == 5 && wait(-1, &st, 0) == -1;
    printf("%s orphans go to init\n", ok ? "ok  " : "FAIL");
    failed += !ok;

    for (unsigned i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        int before = freemem();
        st = in_child(tests[i].fn);
        /* Orphans a test left behind (the kill test leaves one). */
        while (wait(-1, 0, 0) > 0) { }
        int leak = before - freemem();
        if (st == 0 && leak == 0) {
            printf("ok   %s\n", tests[i].name);
        } else {
            failed++;
            if (WIFSIGNALED(st)) printf("FAIL %s: killed by signal %d\n", tests[i].name, WTERMSIG(st));
            else if (st) printf("FAIL %s: exit status %d\n", tests[i].name, WEXITSTATUS(st));
            else printf("FAIL %s: %d pages were not given back\n", tests[i].name, leak);
        }
    }
    printf("%d tests, %d failed\n", (int)(sizeof tests / sizeof tests[0]) + 1, failed);
    return failed != 0;
}
