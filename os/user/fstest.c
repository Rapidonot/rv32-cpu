/* fstest.c - the filesystem's tests, run as the first process on a
 * machine with a disk (os/kernel/fs.c, docs/OS.md).
 *
 * The first time it runs on a disk it tests every file system call and
 * leaves files behind, with a marker; the machine is then shut down and
 * started again with the same disk, and the second run checks that what
 * was left is all there. Expected output: os/tests/fstest.expected and
 * fstest2.expected.
 */
#include "ulib.h"

#define CHECK(cond) do { if (!(cond)) { printf("  check failed at fstest.c line %d\n", __LINE__); return 1; } } while (0)

static char buf[4096];

static uint8_t pattern(uint32_t i, uint32_t salt) { return (uint8_t)(i * 31 + (i >> 8) * 7 + salt); }

/* Write n bytes of pattern to fd, in pieces of `piece`. */
static int write_pattern(int fd, uint32_t n, uint32_t salt, uint32_t piece) {
    for (uint32_t done = 0; done < n; ) {
        uint32_t k = n - done < piece ? n - done : piece;
        for (uint32_t j = 0; j < k; j++) buf[j] = (char)pattern(done + j, salt);
        if (write(fd, buf, (int)k) != (int)k) return -1;
        done += k;
    }
    return 0;
}

/* Does the file hold exactly n bytes of pattern? */
static int check_pattern(const char *path, uint32_t n, uint32_t salt) {
    int fd = open(path, O_RDONLY), r;
    uint32_t done = 0;
    if (fd < 0) return -1;
    while ((r = read(fd, buf, sizeof buf)) > 0) {
        for (int j = 0; j < r; j++)
            if ((uint8_t)buf[j] != pattern(done + (uint32_t)j, salt)) { close(fd); return -2; }
        done += (uint32_t)r;
    }
    close(fd);
    return r == 0 && done == n ? 0 : -3;
}

static int put(const char *path, const char *text) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC);
    if (fd < 0) return -1;
    int n = (int)strlen(text), r = write(fd, text, n);
    close(fd);
    return r == n ? 0 : -1;
}

static int is(const char *path, const char *text) {
    char tmp[128];
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    int n = read(fd, tmp, sizeof tmp - 1);
    close(fd);
    if (n < 0) return 0;
    tmp[n] = 0;
    return strcmp(tmp, text) == 0;
}

static int t_files(void) {
    struct stat st;
    char c;
    CHECK(open("/t/nothing", O_RDONLY) == -1);
    CHECK(mkdir("/t") == 0);
    int fd = open("/t/a", O_RDWR | O_CREAT);
    CHECK(fd >= 3);
    CHECK(write(fd, "hello", 5) == 5);
    CHECK(fstat(fd, &st) == 0 && st.type == T_FILE && st.size == 5 && st.nlink == 1);
    CHECK(read(fd, &c, 1) == 0);                        /* at the end */
    CHECK(lseek(fd, 0, SEEK_SET) == 0);
    CHECK(read(fd, buf, 100) == 5 && buf[0] == 'h' && buf[4] == 'o');
    CHECK(lseek(fd, 1, SEEK_SET) == 1 && write(fd, "EL", 2) == 2);
    CHECK(lseek(fd, -1, SEEK_END) == 4 && read(fd, &c, 1) == 1 && c == 'o');
    CHECK(lseek(fd, -2, SEEK_CUR) == 3 && lseek(fd, -10, SEEK_CUR) == -1 && lseek(fd, 0, 9) == -1);
    CHECK(close(fd) == 0);
    CHECK(is("/t/a", "hELlo"));
    CHECK(stat("/t/a", &st) == 0 && st.size == 5);
    CHECK(stat("/t/zzz", &st) == -1 && stat("/t/a", (struct stat *)0x80004000u) == -1);
    /* O_CREAT on a file that exists opens it; O_TRUNC empties it; O_APPEND. */
    fd = open("/t/a", O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && fstat(fd, &st) == 0 && st.size == 5 && close(fd) == 0);
    fd = open("/t/a", O_WRONLY | O_APPEND);
    CHECK(fd >= 0 && write(fd, "!", 1) == 1 && lseek(fd, 0, SEEK_SET) == 0 && write(fd, "?", 1) == 1);
    CHECK(close(fd) == 0 && is("/t/a", "hELlo!?"));
    fd = open("/t/a", O_WRONLY | O_TRUNC);
    CHECK(fd >= 0 && fstat(fd, &st) == 0 && st.size == 0 && close(fd) == 0);
    /* Modes are enforced. */
    CHECK(put("/t/a", "x") == 0);
    fd = open("/t/a", O_RDONLY);
    CHECK(fd >= 0 && write(fd, "y", 1) == -1 && close(fd) == 0);
    fd = open("/t/a", O_WRONLY);
    CHECK(fd >= 0 && read(fd, &c, 1) == -1 && close(fd) == 0);
    CHECK(open("/t/a", 3) == -1 && open("/t/a", 0x8000) == -1);
    fd = open("/t/a", O_RDONLY | O_TRUNC);                /* may not write: does not empty it either */
    CHECK(fd >= 0 && close(fd) == 0 && is("/t/a", "x"));
    /* A hole: bytes never written read as zeros. */
    fd = open("/t/hole", O_RDWR | O_CREAT);
    CHECK(fd >= 0 && lseek(fd, 70000, SEEK_SET) == 70000 && write(fd, "end", 3) == 3);
    CHECK(fstat(fd, &st) == 0 && st.size == 70003);
    CHECK(lseek(fd, 30000, SEEK_SET) == 30000 && read(fd, buf, 4096) == 4096);
    for (int i = 0; i < 4096; i++) CHECK(buf[i] == 0);
    CHECK(lseek(fd, 70000, SEEK_SET) == 70000 && read(fd, buf, 10) == 3 && buf[2] == 'd');
    CHECK(close(fd) == 0 && unlink("/t/hole") == 0);
    /* Reading into memory that cannot be written, writing from memory
     * that cannot be read. */
    fd = open("/t/a", O_RDWR);
    CHECK(fd >= 0 && read(fd, (void *)0x80004000u, 1) == -1 && write(fd, (void *)0x80004000u, 1) == -1);
    CHECK(read(fd, (void *)&t_files, 1) == -1);
    CHECK(close(fd) == 0 && is("/t/a", "x"));
    CHECK(unlink("/t/a") == 0 && unlink("/t/a") == -1 && open("/t/a", O_RDONLY) == -1);
    CHECK(unlink("/t") == 0);
    return 0;
}

static int count_entries(const char *path) {
    struct dirent de;
    int fd = open(path, O_RDONLY), n = 0;
    if (fd < 0) return -1;
    while (read(fd, &de, sizeof de) == sizeof de)
        if (de.inum) n++;
    close(fd);
    return n;
}

static int t_dirs(void) {
    struct stat st, st2;
    CHECK(mkdir("/d") == 0 && mkdir("/d") == -1);
    CHECK(mkdir("/d/e") == 0 && mkdir("/d/e/f") == 0 && mkdir("/nowhere/x") == -1);
    CHECK(stat("/d", &st) == 0 && st.type == T_DIR && st.nlink == 2);
    CHECK(put("/d/e/f/file", "deep") == 0);
    CHECK(chdir("/d/e") == 0 && is("f/file", "deep") && is("./f/../f/file", "deep") && is("/d/e/f/file", "deep"));
    CHECK(put("here", "1") == 0 && is("/d/e/here", "1"));
    CHECK(chdir("..") == 0 && is("e/here", "1"));
    CHECK(chdir("/d/e/here") == -1 && chdir("/d/zzz") == -1);       /* not directories */
    /* The empty path names nothing: not the current directory either. */
    CHECK(open("", O_RDONLY) == -1 && stat("", &st) == -1 && chdir("") == -1 && mkdir("") == -1 &&
          unlink("") == -1 && open("", O_WRONLY | O_CREAT) == -1);
    CHECK(stat(".", &st) == 0 && stat("/d", &st2) == 0 && st.inum == st2.inum);
    CHECK(chdir("/") == 0 && chdir("..") == 0 && stat(".", &st) == 0 && st.inum == 1);  /* the root's parent is the root */
    CHECK(stat("/d/e/..", &st) == 0 && st.inum == st2.inum);
    CHECK(stat("//d///e//", &st) == 0 && st.type == T_DIR);
    CHECK(open("/d/e/here/x", O_RDONLY) == -1 && put("/d/e/here/x", "no") == -1);  /* through a file */
    /* A directory can be read, not written, and not removed while full. */
    CHECK(count_entries("/d/e") == 4);                              /* . .. f here */
    CHECK(open("/d", O_WRONLY) == -1 && open("/d", O_RDWR) == -1 && open("/d", O_RDONLY | O_TRUNC) == -1);
    CHECK(unlink("/d/e") == -1 && unlink("/d/e/f") == -1);
    CHECK(unlink("/d/e/.") == -1 && unlink("/d/e/..") == -1 && unlink("/") == -1);
    CHECK(unlink("/d/e/f/file") == 0 && unlink("/d/e/f") == 0 && unlink("/d/e/here") == 0);
    CHECK(stat("/d/e", &st) == 0 && st.nlink == 1);
    /* The current directory cannot be removed from under a process. */
    CHECK(chdir("/d/e") == 0 && unlink("/d/e") == -1 && chdir("/") == 0);
    CHECK(unlink("/d/e") == 0 && unlink("/d") == 0 && stat("/d", &st) == -1);
    /* Names: 28 characters are the limit. */
    CHECK(put("/abcdefghijklmnopqrstuvwxyz01", "28") == 0 && is("/abcdefghijklmnopqrstuvwxyz01", "28"));
    CHECK(put("/abcdefghijklmnopqrstuvwxyz012", "29") == -1 && !is("/abcdefghijklmnopqrstuvwxyz012", "28"));
    /* All 28 count: two names that differ in the last one only. */
    CHECK(!is("/abcdefghijklmnopqrstuvwxyz02", "28") && put("/abcdefghijklmnopqrstuvwxyz02", "other") == 0);
    CHECK(is("/abcdefghijklmnopqrstuvwxyz01", "28") && is("/abcdefghijklmnopqrstuvwxyz02", "other"));
    CHECK(unlink("/abcdefghijklmnopqrstuvwxyz02") == 0 && is("/abcdefghijklmnopqrstuvwxyz01", "28"));
    CHECK(unlink("/abcdefghijklmnopqrstuvwxyz01") == 0);
    /* Many files in one directory; the entries of removed ones are reused. */
    CHECK(mkdir("/many") == 0 && chdir("/many") == 0);
    char name[8] = "f000";
    for (int i = 0; i < 100; i++) {
        name[1] = (char)('0' + i / 100); name[2] = (char)('0' + i / 10 % 10); name[3] = (char)('0' + i % 10);
        CHECK(put(name, name) == 0);
    }
    CHECK(count_entries(".") == 102 && stat(".", &st) == 0 && st.size == 102 * 32);
    for (int i = 0; i < 100; i += 2) {
        name[2] = (char)('0' + i / 10 % 10); name[3] = (char)('0' + i % 10);
        CHECK(unlink(name) == 0);
    }
    CHECK(count_entries(".") == 52);
    for (int i = 0; i < 100; i++) {
        name[2] = (char)('0' + i / 10 % 10); name[3] = (char)('0' + i % 10);
        CHECK(is(name, name) == (i % 2));
        if (i % 2 == 0) CHECK(put(name, "new") == 0);
    }
    CHECK(stat(".", &st) == 0 && st.size == 102 * 32);              /* no growth */
    for (int i = 0; i < 100; i++) {
        name[2] = (char)('0' + i / 10 % 10); name[3] = (char)('0' + i % 10);
        CHECK(unlink(name) == 0);
    }
    CHECK(chdir("/") == 0 && unlink("/many") == 0);
    return 0;
}

static int t_links(void) {
    struct stat st;
    CHECK(put("/l1", "linked") == 0 && link("/l1", "/l2") == 0);
    CHECK(stat("/l2", &st) == 0 && st.nlink == 2 && is("/l2", "linked"));
    CHECK(link("/l1", "/l2") == -1 && link("/nothing", "/l3") == -1 && link("/", "/l3") == -1);
    CHECK(unlink("/l1") == 0 && is("/l2", "linked") && stat("/l2", &st) == 0 && st.nlink == 1);
    /* A file that is open stays until it is closed, name or no name. */
    int fd = open("/l2", O_RDWR);
    CHECK(fd >= 0 && unlink("/l2") == 0 && open("/l2", O_RDONLY) == -1);
    CHECK(read(fd, buf, 10) == 6 && write(fd, "+more", 5) == 5 && lseek(fd, 0, SEEK_SET) == 0);
    CHECK(read(fd, buf, 20) == 11 && fstat(fd, &st) == 0 && st.nlink == 0);
    CHECK(close(fd) == 0);
    return 0;
}

/* 300 KiB: past the 12 direct blocks and the 256 of the first table. */
#define BIG 307200u
static int t_big(void) {
    struct stat st;
    int fd = open("/bigfile", O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && write_pattern(fd, BIG, 5, 4096) == 0 && close(fd) == 0);
    CHECK(stat("/bigfile", &st) == 0 && st.size == BIG);
    CHECK(check_pattern("/bigfile", BIG, 5) == 0);
    /* Overwrite a stretch in the middle, across block boundaries, with
     * one large write (several transactions). */
    static char chunk[50000];
    for (uint32_t i = 0; i < sizeof chunk; i++) chunk[i] = (char)pattern(100000 + i, 5);
    fd = open("/bigfile", O_RDWR);
    CHECK(fd >= 0 && lseek(fd, 100000, SEEK_SET) == 100000);
    CHECK(write(fd, chunk, sizeof chunk) == (int)sizeof chunk && close(fd) == 0);
    CHECK(check_pattern("/bigfile", BIG, 5) == 0);
    CHECK(unlink("/bigfile") == 0);
    return 0;
}

static int t_processes(void) {
    int fds[2], st, n = 0, r;
    /* A program from the disk. */
    CHECK(pipe(fds) == 0);
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        char *argv[] = { "helper", "echo", "from", "the", "disk", 0 };
        close(1); dup(fds[1]); close(fds[0]); close(fds[1]);
        exec("/bin/helper", argv);
        exit(97);
    }
    close(fds[1]);
    while ((r = read(fds[0], buf + n, 100 - n)) > 0) n += r;
    buf[n] = 0;
    CHECK(strcmp(buf, "from the disk\n") == 0 && wait(pid, &st, 0) == pid && st == 0);
    close(fds[0]);
    /* Not a program; a directory. */
    CHECK(put("/notprog", "#!nothing") == 0);
    char *argv[] = { "x", 0 };
    CHECK(exec("/notprog", argv) == -1 && exec("/bin", argv) == -1 && unlink("/notprog") == 0);
    /* Parent and child share the position in a file opened before fork;
     * each has its own current directory. */
    CHECK(mkdir("/p") == 0 && put("/p/f", "") == 0);
    int fd = open("/p/f", O_WRONLY);
    CHECK(fd >= 0 && write(fd, "one ", 4) == 4);
    pid = fork();
    if (pid == 0) {
        if (write(fd, "two ", 4) != 4 || chdir("/p") != 0 || !is("f", "one two ")) exit(1);
        exit(0);
    }
    CHECK(wait(pid, &st, 0) == pid && st == 0);
    CHECK(write(fd, "three", 5) == 5 && close(fd) == 0 && is("/p/f", "one two three"));
    CHECK(!is("f", "one two three"));                   /* the parent is still in / */
    /* A process killed while it holds files open: they are closed. */
    pid = fork();
    if (pid == 0) {
        open("/p/f", O_RDONLY); chdir("/p");
        for (;;) { }
    }
    sleep(1);
    CHECK(kill(pid, SIGKILL) == 0 && wait(pid, &st, 0) == pid);
    CHECK(unlink("/p/f") == 0 && unlink("/p") == 0);
    return 0;
}

/* Fill the disk: the write that does not fit fails, what was written
 * stays, and removing the file gives the space back. */
static int t_full(void) {
    struct stat st;
    int fd = open("/fill", O_WRONLY | O_CREAT);
    CHECK(fd >= 0);
    uint32_t total = 0;
    int r;
    memset(buf, 'f', sizeof buf);
    while ((r = write(fd, buf, sizeof buf)) > 0) total += (uint32_t)r;
    CHECK(total > 100000);
    CHECK(fstat(fd, &st) == 0 && st.size == total);
    CHECK(put("/other", "no room") == -1 || 1);         /* may or may not fit; must not break anything */
    CHECK(mkdir("/nodir") == -1 || unlink("/nodir") == 0);
    CHECK(close(fd) == 0 && unlink("/fill") == 0);
    unlink("/other");
    CHECK(put("/after", "room again") == 0 && is("/after", "room again") && unlink("/after") == 0);
    /* The same for inodes. */
    CHECK(mkdir("/i") == 0 && chdir("/i") == 0);
    char name[8] = "n000";
    int made = 0;
    for (; made < 1000; made++) {
        name[1] = (char)('0' + made / 100); name[2] = (char)('0' + made / 10 % 10); name[3] = (char)('0' + made % 10);
        fd = open(name, O_WRONLY | O_CREAT);
        if (fd < 0) break;
        close(fd);
    }
    CHECK(made > 50 && made < 1000);
    for (int i = 0; i < made; i++) {
        name[1] = (char)('0' + i / 100); name[2] = (char)('0' + i / 10 % 10); name[3] = (char)('0' + i % 10);
        CHECK(unlink(name) == 0);
    }
    CHECK(chdir("/") == 0 && unlink("/i") == 0);
    return 0;
}

/* What the second run must find. */
static int leave(void) {
    CHECK(mkdir("/keep") == 0 && mkdir("/keep/dir") == 0 && mkdir("/keep/dir/sub") == 0);
    CHECK(put("/keep/a.txt", "written before the restart\n") == 0);
    CHECK(put("/keep/dir/sub/x", "x") == 0 && link("/keep/a.txt", "/keep/dir/also-a") == 0);
    int fd = open("/keep/big.bin", O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && write_pattern(fd, BIG, 9, 1000) == 0 && close(fd) == 0);
    CHECK(put("/keep/gone", "removed before the restart") == 0 && unlink("/keep/gone") == 0);
    return 0;
}

static int found(void) {
    struct stat st;
    CHECK(is("/keep/a.txt", "written before the restart\n") && is("/keep/dir/also-a", "written before the restart\n"));
    CHECK(stat("/keep/a.txt", &st) == 0 && st.nlink == 2 && st.size == 27);
    CHECK(is("/keep/dir/sub/x", "x") && stat("/keep/gone", &st) == -1);
    CHECK(check_pattern("/keep/big.bin", BIG, 9) == 0);
    CHECK(count_entries("/keep") == 5 && count_entries("/keep/dir") == 4);
    /* And it can all be removed again. */
    CHECK(unlink("/keep/big.bin") == 0 && unlink("/keep/a.txt") == 0 && unlink("/keep/dir/also-a") == 0);
    CHECK(unlink("/keep/dir/sub/x") == 0 && unlink("/keep/dir/sub") == 0 && unlink("/keep/dir") == 0);
    CHECK(unlink("/keep") == 0 && unlink("/tested") == 0);
    return 0;
}

static const struct test { const char *name; int (*fn)(void); } first[] = {
    { "files: open, read, write, lseek, stat", t_files },
    { "directories and paths", t_dirs },
    { "links, and files without a name", t_links },
    { "a large file", t_big },
    { "programs and processes", t_processes },
    { "a full disk", t_full },
    { "files left for the next start", leave },
}, second[] = {
    { "files from before the restart", found },
};

int main(void) {
    struct stat st;
    int again = stat("/tested", &st) == 0, failed = 0;
    const struct test *tests = again ? second : first;
    int n = again ? (int)(sizeof second / sizeof second[0]) : (int)(sizeof first / sizeof first[0]);
    printf("filesystem tests, %s start\n", again ? "second" : "first");
    for (int i = 0; i < n; i++) {
        int before = freemem(), status = -1;
        int pid = fork();
        if (pid == 0) exit(tests[i].fn());
        wait(pid, &status, 0);
        int leak = before - freemem();
        if (status == 0 && leak == 0) printf("ok   %s\n", tests[i].name);
        else { failed++; printf("FAIL %s: status %x, %d pages not given back\n", tests[i].name, status, leak); }
    }
    if (!again && !failed) failed += put("/tested", "") != 0;
    printf("%d tests, %d failed\n", n, failed);
    return failed != 0;
}
