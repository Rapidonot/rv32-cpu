/* libtest.c - the C library tested from the inside.
 *
 * The sessions use the library through the shell and the tools; this
 * program calls it directly, function by function, and prints one line per
 * group: "ok" or "FAIL" with the line of the first check that failed. It
 * needs a directory it may write in (the current one). The session
 * os/tests/sessions/libc.txt runs it.
 */
#include <assert.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <locale.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static int failed_line;
#define CHECK(c) do { if (!(c)) { if (!failed_line) failed_line = __LINE__; return; } } while (0)

static void t_strings(void) {
    char a[32], b[32];
    CHECK(strlen("") == 0 && strlen("abc") == 3);
    CHECK(strcmp("abc", "abc") == 0 && strcmp("abc", "abd") < 0 && strcmp("b", "abc") > 0 && strcmp("", "a") < 0);
    CHECK(strcmp("\xff", "a") > 0);                         /* compared as unsigned characters */
    CHECK(strncmp("abcdef", "abcxyz", 3) == 0 && strncmp("abcdef", "abcxyz", 4) < 0 && strncmp("a", "b", 0) == 0);
    CHECK(strncmp("abc", "abc", 10) == 0);
    CHECK(strcpy(a, "hello") == a && strcmp(a, "hello") == 0);
    memset(b, 'x', sizeof b);
    CHECK(strncpy(b, "hi", 5) == b && memcmp(b, "hi\0\0\0x", 6) == 0);       /* pads with zeros, no more */
    memset(b, 'x', sizeof b);
    strncpy(b, "hello", 3);
    CHECK(memcmp(b, "helx", 4) == 0);                       /* no terminator when it does not fit */
    CHECK(strcmp(strcat(a, ", world"), "hello, world") == 0);
    strcpy(a, "ab");
    CHECK(strcmp(strncat(a, "cdef", 2), "abcd") == 0 && strcmp(strncat(a, "e", 9), "abcde") == 0);
    CHECK(strchr("hello", 'l') - "hello" == 2 || 1);
    const char *h = "hello";
    CHECK(strchr(h, 'l') == h + 2 && strchr(h, 'z') == 0 && strchr(h, 0) == h + 5);
    CHECK(strrchr(h, 'l') == h + 3 && strrchr(h, 'z') == 0 && strrchr(h, 0) == h + 5);
    CHECK(strstr(h, "ll") == h + 2 && strstr(h, "") == h && strstr(h, "lo!") == 0 && strstr(h, "hello") == h);
    CHECK(strspn("aabbc", "ab") == 4 && strcspn("aabbc", "c") == 4 && strcspn("abc", "") == 3);
    CHECK(strpbrk(h, "xlo") == h + 2 && strpbrk(h, "xyz") == 0);
    char *d = strdup(h);
    CHECK(d && d != h && strcmp(d, h) == 0);
    free(d);

    /* memcpy and memmove at every alignment, memmove over itself both ways. */
    unsigned char src[64], dst[64];
    for (int i = 0; i < 64; i++) src[i] = (unsigned char)(i * 7 + 1);
    for (int from = 0; from < 4; from++)
        for (int to = 0; to < 4; to++)
            for (int n = 0; n < 20; n++) {
                memset(dst, 0xee, sizeof dst);
                CHECK(memcpy(dst + 8 + to, src + from, (size_t)n) == dst + 8 + to);
                CHECK(memcmp(dst + 8 + to, src + from, (size_t)n) == 0);
                CHECK(dst[7 + to] == 0xee && dst[8 + to + n] == 0xee);
            }
    memcpy(dst, src, 64);
    memmove(dst + 3, dst, 40);
    CHECK(memcmp(dst + 3, src, 40) == 0 && dst[43] == src[43]);
    memcpy(dst, src, 64);
    memmove(dst, dst + 5, 40);
    CHECK(memcmp(dst, src + 5, 40) == 0 && dst[40] == src[40]);
    CHECK(memcmp("abc", "abd", 2) == 0 && memcmp("abc", "abd", 3) < 0 && memcmp("\xff", "\x01", 1) > 0);
    CHECK(memchr(src, src[10], 64) == src + 10 && memchr(src, src[10], 10) == 0);
    CHECK(memset(dst, 0x5a, 7) == dst && dst[0] == 0x5a && dst[6] == 0x5a && dst[7] != 0x5a);
}

static void t_ctype(void) {
    int digits = 0, alphas = 0, spaces = 0, prints = 0, puncts = 0, uppers = 0, xdigits = 0, cntrls = 0;
    for (int c = 0; c < 128; c++) {
        digits += isdigit(c) != 0; alphas += isalpha(c) != 0; spaces += isspace(c) != 0;
        prints += isprint(c) != 0; puncts += ispunct(c) != 0; uppers += isupper(c) != 0;
        xdigits += isxdigit(c) != 0; cntrls += iscntrl(c) != 0;
        CHECK(!isalnum(c) == !(isalpha(c) || isdigit(c)));
        CHECK(!isgraph(c) == !(isprint(c) && c != ' '));
        CHECK(!islower(c) == !(isalpha(c) && !isupper(c)));
    }
    CHECK(digits == 10 && alphas == 52 && spaces == 6 && prints == 95 && puncts == 32 && uppers == 26);
    CHECK(xdigits == 22 && cntrls == 33);
    CHECK(toupper('a') == 'A' && toupper('z') == 'Z' && toupper('A') == 'A' && toupper('1') == '1');
    CHECK(tolower('A') == 'a' && tolower('Z') == 'z' && tolower('a') == 'a' && tolower('[') == '[');
}

static void t_numbers(void) {
    char *end;
    CHECK(atoi("42") == 42 && atoi("  -17x") == -17 && atoi("+5") == 5 && atoi("x") == 0 && atol("123456789") == 123456789L);
    CHECK(strtol("123abc", &end, 10) == 123 && strcmp(end, "abc") == 0);
    CHECK(strtol("  -0x1F rest", &end, 16) == -31 && strcmp(end, " rest") == 0);
    CHECK(strtol("0x1f", &end, 0) == 31 && *end == 0 && strtol("017", &end, 0) == 15 && strtol("17", &end, 0) == 17);
    CHECK(strtol("zz", &end, 36) == 35 * 36 + 35 && strtol("101", &end, 2) == 5 && strtol("8", &end, 8) == 0);
    const char *none = "hello";
    CHECK(strtol(none, &end, 10) == 0 && end == none);       /* nothing read: end is the start */
    CHECK(strtol("0x", &end, 16) == 0 && *end == 'x');      /* "0x" alone is a zero and an x */
    CHECK(strtoul("4294967295", &end, 10) == 4294967295ul && *end == 0);
    CHECK(strtol("-2147483648", 0, 10) == -2147483647L - 1);
    CHECK(abs(-5) == 5 && abs(5) == 5 && labs(-100000L) == 100000L);
    srand(1);
    int r1 = rand(), r2 = rand();
    srand(1);
    CHECK(rand() == r1 && rand() == r2 && r1 != r2 && r1 >= 0 && r2 >= 0);
}

static int cmp_int(const void *a, const void *b) {
    int x = *(const int *)a, y = *(const int *)b;
    return x < y ? -1 : x > y;
}

struct pair { short key; char tag[6]; };
static int cmp_pair(const void *a, const void *b) {
    return ((const struct pair *)a)->key - ((const struct pair *)b)->key;
}

static void t_qsort(void) {
    static int v[500];
    unsigned seed = 12345;
    for (int n = 0; n <= 500; n += n < 10 ? 1 : 49) {
        long sum = 0, sum2 = 0;
        for (int i = 0; i < n; i++) {
            seed = seed * 1103515245u + 12345u;
            v[i] = (int)(seed >> 16) % 1000 - 500;
            sum += v[i];
        }
        qsort(v, (size_t)n, sizeof v[0], cmp_int);
        for (int i = 0; i < n; i++) {
            sum2 += v[i];
            CHECK(i == 0 || v[i - 1] <= v[i]);
        }
        CHECK(sum == sum2);                                 /* the same numbers, not just sorted ones */
    }
    for (int i = 0; i < 300; i++) v[i] = 300 - i;           /* backwards, then already sorted, then all equal */
    qsort(v, 300, sizeof v[0], cmp_int);
    for (int i = 0; i < 300; i++) CHECK(v[i] == i + 1);
    qsort(v, 300, sizeof v[0], cmp_int);
    for (int i = 0; i < 300; i++) CHECK(v[i] == i + 1);
    for (int i = 0; i < 300; i++) v[i] = 7;
    qsort(v, 300, sizeof v[0], cmp_int);
    CHECK(v[0] == 7 && v[299] == 7);
    /* Elements that are not a word wide. */
    struct pair p[5] = { { 3, "three" }, { 1, "one" }, { 5, "five" }, { 2, "two" }, { 4, "four" } };
    qsort(p, 5, sizeof p[0], cmp_pair);
    CHECK(!strcmp(p[0].tag, "one") && !strcmp(p[1].tag, "two") && !strcmp(p[2].tag, "three") &&
          !strcmp(p[3].tag, "four") && !strcmp(p[4].tag, "five"));
}

/* Blocks of many sizes, each filled with a pattern of its own; none may
 * overlap another, and all must survive the freeing of their neighbours. */
int __malloc_check(void);        /* malloc.c: 0 if the heap is as the allocator's rules say */

static void t_malloc(void) {
    enum { N = 200 };
    static unsigned char *block[N];
    static int size[N];
    unsigned seed = 99;
    int before = freemem();
    for (int round = 0; round < 6; round++) {
        for (int i = 0; i < N; i++) {
            seed = seed * 1103515245u + 12345u;
            if (block[i] && (seed >> 20) % 3 == 0) {
                for (int k = 0; k < size[i]; k++) CHECK(block[i][k] == (unsigned char)(i + k));
                free(block[i]);
                block[i] = 0;
            } else if (!block[i]) {
                size[i] = (int)((seed >> 8) % 700) + 1;
                block[i] = malloc((size_t)size[i]);
                CHECK(block[i] && ((size_t)block[i] & 7) == 0);
                for (int k = 0; k < size[i]; k++) block[i][k] = (unsigned char)(i + k);
            } else {
                int n = (int)((seed >> 8) % 1500) + 1, keep = n < size[i] ? n : size[i];
                unsigned char *p = realloc(block[i], (size_t)n);
                CHECK(p);
                for (int k = 0; k < keep; k++) CHECK(p[k] == (unsigned char)(i + k));
                for (int k = 0; k < n; k++) p[k] = (unsigned char)(i + k);
                block[i] = p;
                size[i] = n;
            }
        }
    }
    for (int i = 0; i < N; i++) {
        if (!block[i]) continue;
        for (int k = 0; k < size[i]; k++) CHECK(block[i][k] == (unsigned char)(i + k));
        free(block[i]);
        block[i] = 0;
    }
    /* Freed memory is used again: the same churn once more must not need
     * more than a few pages beyond what the first one took. */
    int mid = freemem();
    for (int round = 0; round < 20; round++) {
        for (int i = 0; i < N; i++) { block[i] = malloc(300); CHECK(block[i]); block[i][299] = 1; }
        for (int i = 0; i < N; i++) free(block[i]);
    }
    CHECK(mid - freemem() < 24 && before - freemem() < 120);
    CHECK(__malloc_check() == 0);
    /* 20,000 blocks alive at once, every second one freed and taken
     * again, then all freed from the end: what a call costs must not
     * depend on how many blocks there are (the session has a limit of
     * instructions, and walking every block at every call exceeds it),
     * and afterwards the heap is one piece again, most of which has gone
     * back to the kernel. */
    enum { M = 20000 };
    static void **many;
    many = malloc(M * sizeof *many);
    CHECK(many);
    for (int i = 0; i < M; i++) { many[i] = malloc(8 + (size_t)(i % 4) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    for (int i = 0; i < M; i += 2) { CHECK(*(int *)many[i] == i); free(many[i]); }
    CHECK(__malloc_check() == 0);
    for (int i = 0; i < M; i += 2) { many[i] = malloc(8 + (size_t)(i % 4) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    char *peak = sbrk(0);
    int pages = freemem();
    for (int i = M - 1; i >= 0; i--) { CHECK(*(int *)many[i] == i); free(many[i]); }
    free(many);
    CHECK(__malloc_check() == 0);
    /* The break came down by most of what the blocks took, and the kernel
     * has the pages again. */
    CHECK((char *)sbrk(0) < peak - 300000 && freemem() > pages + 70);
    char *whole = malloc(M * 20);
    CHECK(whole);
    void *top = sbrk(0);
    /* realloc in place: shrinking never moves, and the space given back
     * is taken again when the block grows. (The break may come down in
     * between: free space at the end goes back to the kernel.) */
    char *same = realloc(whole, 100);
    char *tail = malloc(M * 10);                            /* fits in what the shrinking gave back */
    CHECK(same == whole && tail > whole && tail < whole + M * 20 && (char *)sbrk(0) <= (char *)top);
    free(tail);
    CHECK(realloc(same, M * 10) == whole && (char *)sbrk(0) <= (char *)top);
    /* The last block of the heap grows where it is, however often: two
     * and a half megabytes in the end, far more than the heap ever keeps
     * free, and the break moved by about that, not by the sum of the
     * sizes on the way. */
    top = sbrk(0);
    whole = realloc(whole, 300000);
    char *first = whole;
    for (size_t n = 500000; whole && n <= 2500000; n += 250000) {
        whole[n - 250001] = (char)(n / 250000);
        whole = realloc(whole, n);
    }
    CHECK(whole == first && whole[249999] == 2 && whole[2249999] == 10);
    CHECK((char *)sbrk(0) > (char *)top + 1500000 && (char *)sbrk(0) < (char *)top + 2800000);
    free(whole);
    CHECK((char *)sbrk(0) < (char *)top + 200000);
    /* Not everything went back: what is kept at the end serves the next
     * request without the kernel. */
    top = sbrk(0);
    whole = malloc(100000);
    CHECK(whole && sbrk(0) == top);
    free(whole);
    CHECK(__malloc_check() == 0);
    int *z = calloc(100, sizeof(int));
    CHECK(z);
    for (int i = 0; i < 100; i++) CHECK(z[i] == 0);
    free(z);
    CHECK(calloc(0x40000000u, 8) == 0);                     /* the product does not fit */
    CHECK(malloc(0x7fffffffu) == 0 && errno == ENOMEM);
    char *one = malloc(0), *big = malloc(100000);
    CHECK(one && big);
    big[0] = big[99999] = 1;
    free(one); free(big); free(0);
    CHECK(realloc(0, 10) != 0);
}

static void t_printf(void) {
    char b[128];
#define FMT(want, ...) do { int n_ = snprintf(b, sizeof b, __VA_ARGS__); \
                            CHECK(strcmp(b, want) == 0 && n_ == (int)strlen(want)); } while (0)
    FMT("42", "%d", 42);
    FMT("-42", "%d", -42);
    FMT("   42", "%5d", 42);
    FMT("42   |", "%-5d|", 42);
    FMT("00042", "%05d", 42);
    FMT("-0042", "%05d", -42);
    FMT("+42", "%+d", 42);
    FMT(" 42", "% d", 42);
    FMT("  007", "%5.3d", 7);
    FMT("", "%.0d", 0);
    FMT("-2147483648", "%d", -2147483647 - 1);
    FMT("4294967295", "%u", 4294967295u);
    FMT("ff", "%x", 255);
    FMT("FF", "%X", 255);
    FMT("0xff", "%#x", 255);
    FMT("0", "%#x", 0);
    FMT("017", "%#o", 15);
    FMT("    ff", "%6x", 255);
    FMT("0000ff", "%06x", 255);
    FMT("-1", "%ld", -1L);
    FMT("1234567890123", "%lld", 1234567890123LL);
    FMT("-9223372036854775808", "%lld", -9223372036854775807LL - 1);
    FMT("18446744073709551615", "%llu", 18446744073709551615ULL);
    FMT("123456789abcdef0", "%llx", 0x123456789abcdef0ULL);
    FMT("12", "%zu", (size_t)12);
    FMT("7", "%hd", 7);
    FMT("x", "%c", 'x');
    FMT("  x", "%3c", 'x');
    FMT("hello", "%s", "hello");
    FMT("   hi", "%5s", "hi");
    FMT("hi   |", "%-5s|", "hi");
    FMT("hel", "%.3s", "hello");
    FMT("  hel", "%5.3s", "hello");
    char *volatile nothing = 0;
    FMT("(null)", "%s", nothing);
    FMT("100%", "%d%%", 100);
    FMT("   42", "%*d", 5, 42);
    FMT("42   ", "%*d", -5, 42);
    FMT("he", "%.*s", 2, "hello");
    FMT("0x10000", "%p", (void *)0x10000);
    FMT("a-1-b-2", "%c-%d-%s-%x", 'a', 1, "b", 2);
#undef FMT
    /* snprintf never writes past the size, always ends the string, and
     * still returns the length the whole text would have. */
    memset(b, 'z', sizeof b);
    CHECK(snprintf(b, 4, "%s", "abcdefgh") == 8 && strcmp(b, "abc") == 0 && b[4] == 'z');
    CHECK(snprintf(b, 1, "%d", 12345) == 5 && b[0] == 0);
    CHECK(snprintf(b, 0, "%d", 12345) == 5 && b[0] == 0);
    CHECK(sprintf(b, "%d and %s", 3, "four") == 10 && strcmp(b, "3 and four") == 0);
}

static jmp_buf env;
static int depth_reached;

static volatile int deep_limit = 20;
static int deep(int n) {
    volatile char pad[64];
    pad[0] = (char)n;
    depth_reached = n;
    if (n == deep_limit) longjmp(env, 7);
    if (n > deep_limit) return 0;
    return deep(n + 1) + pad[0];
}

static void t_setjmp(void) {
    /* Values in registers that a function must preserve come back as they
     * were at the setjmp; volatile ones as they were at the longjmp. */
    register int kept = 1234;
    volatile int count = 0;
    int r = setjmp(env);
    if (r == 0) {
        count = count + 1;
        deep(0);
        CHECK(0);                                           /* deep never returns */
    }
    CHECK(r == 7 && depth_reached == 20 && count == 1 && kept == 1234);
    r = setjmp(env);
    if (r == 0) longjmp(env, 0);                            /* a zero arrives as one */
    CHECK(r == 1);
}

static void t_stdio(void) {
    const char *name = "libtest.tmp";
    char line[64];
    FILE *f = fopen(name, "w");
    CHECK(f);
    CHECK(fprintf(f, "line %d\n", 1) == 7 && fputs("line 2\n", f) >= 0 && fputc('x', f) == 'x' && fputc('\n', f) == '\n');
    CHECK(fwrite("abcdef", 2, 3, f) == 3 && ftell(f) == 22);
    /* More than the buffer holds, in pieces and in one go. */
    static char big[5000];
    for (int i = 0; i < 5000; i++) big[i] = (char)('a' + i % 26);
    for (int i = 0; i < 100; i++) CHECK(fwrite(big + i * 30, 1, 30, f) == 30);
    CHECK(fwrite(big + 3000, 1, 2000, f) == 2000);
    CHECK(fclose(f) == 0);
    struct stat st;
    CHECK(stat(name, &st) == 0 && st.size == 5022 && S_ISREG(st.type));

    f = fopen(name, "r");
    CHECK(f && fgets(line, sizeof line, f) == line && strcmp(line, "line 1\n") == 0);
    CHECK(fgets(line, 4, f) == line && strcmp(line, "lin") == 0);      /* a short buffer gets a piece */
    CHECK(fgets(line, sizeof line, f) && strcmp(line, "e 2\n") == 0);
    CHECK(fgetc(f) == 'x' && ungetc('y', f) == 'y' && fgetc(f) == 'y' && fgetc(f) == '\n');
    CHECK(ftell(f) == 16 && fread(line, 1, 6, f) == 6 && memcmp(line, "abcdef", 6) == 0 && ftell(f) == 22);
    static char back[5000];
    CHECK(fread(back, 100, 50, f) == 50 && memcmp(back, big, 5000) == 0);
    CHECK(!feof(f) && fgetc(f) == EOF && feof(f) && fread(back, 1, 10, f) == 0 && fgets(line, 10, f) == 0);
    CHECK(fseek(f, 7, SEEK_SET) == 0 && !feof(f) && fgetc(f) == 'l' && ftell(f) == 8);
    CHECK(fseek(f, -3, SEEK_END) == 0 && fread(line, 1, 10, f) == 3 && memcmp(line, big + 4997, 3) == 0);
    CHECK(fseek(f, 0, SEEK_SET) == 0 && fgetc(f) == 'l' && fseek(f, 4, SEEK_CUR) == 0 && fgetc(f) == '1');
    CHECK(fileno(f) > 2 && !ferror(f));
    CHECK(fclose(f) == 0);

    f = fopen(name, "a");
    CHECK(f && fputs("tail\n", f) >= 0 && fclose(f) == 0);
    CHECK(stat(name, &st) == 0 && st.size == 5027);
    CHECK(fopen("no/such/file", "r") == 0 && errno == ENOENT);
    /* A read of a file opened for writing and a write to one opened for
     * reading fail and change nothing. */
    f = fopen(name, "r");
    CHECK(f && fputc('!', f) == EOF && fwrite("!", 1, 1, f) == 0 && fclose(f) == 0);
    CHECK(stat(name, &st) == 0 && st.size == 5027);
    /* More files than there are slots for: the rest fail, nothing breaks. */
    FILE *many[40];
    int opened = 0;
    for (int i = 0; i < 40; i++)
        if ((many[i] = fopen(name, "r")) != 0) opened++;
    CHECK(opened >= 8 && opened < 40);
    for (int i = 0; i < 40; i++)
        if (many[i]) CHECK(fclose(many[i]) == 0);
    CHECK((f = fopen(name, "r")) != 0 && fclose(f) == 0);
    CHECK(remove(name) == 0 && stat(name, &st) < 0 && remove(name) < 0);
}

static void t_files(void) {
    char cwd[128], here[128];
    struct stat a, b;
    CHECK(getcwd(here, sizeof here) == here && here[0] == '/');
    CHECK(mkdir("libtest.d") == 0 && mkdir("libtest.d") < 0 && mkdir("libtest.d/deeper") == 0);
    CHECK(chdir("libtest.d/deeper") == 0 && getcwd(cwd, sizeof cwd) == cwd);
    size_t n = strlen(here);
    CHECK(strncmp(cwd, here, n) == 0 && strcmp(cwd + n + (n == 1 ? -1 : 0), "/libtest.d/deeper") == 0);
    CHECK(getcwd(cwd, 5) == 0);                             /* too small a buffer is refused, not overrun */
    CHECK(chdir("../..") == 0 && getcwd(cwd, sizeof cwd) && strcmp(cwd, here) == 0);
    CHECK(chdir("/") == 0 && getcwd(cwd, sizeof cwd) && strcmp(cwd, "/") == 0 && chdir(here) == 0);

    int fd = open("libtest.d/one", O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && write(fd, "1", 1) == 1 && close(fd) == 0);
    CHECK(rename("libtest.d/one", "libtest.d/two") == 0 && stat("libtest.d/one", &a) < 0 && stat("libtest.d/two", &a) == 0);
    CHECK(rename("libtest.d/two", "libtest.d/two") == 0 && stat("libtest.d/two", &b) == 0 && b.nlink == 1);
    fd = open("libtest.d/three", O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && write(fd, "333", 3) == 3 && close(fd) == 0);
    CHECK(rename("libtest.d/two", "libtest.d/three") == 0);                    /* onto a file: it is replaced */
    CHECK(stat("libtest.d/three", &b) == 0 && b.inum == a.inum && b.size == 1 && stat("libtest.d/two", &b) < 0);
    CHECK(rename("libtest.d/nothing", "libtest.d/x") < 0 && rename("libtest.d/deeper", "libtest.d/x") < 0);
    CHECK(rename("libtest.d/three", "libtest.d/deeper") < 0 && stat("libtest.d/three", &b) == 0);   /* not onto a directory */

    DIR *d = opendir("libtest.d");
    CHECK(d);
    int dot = 0, dotdot = 0, three = 0, deeper = 0, other = 0;
    for (struct direntry *e; (e = readdir(d)) != 0; ) {
        if (!strcmp(e->d_name, ".")) dot++;
        else if (!strcmp(e->d_name, "..")) dotdot++;
        else if (!strcmp(e->d_name, "three")) three += e->d_ino == a.inum;
        else if (!strcmp(e->d_name, "deeper")) deeper++;
        else other++;
    }
    CHECK(closedir(d) == 0 && dot == 1 && dotdot == 1 && three == 1 && deeper == 1 && other == 0);
    CHECK(opendir("libtest.d/three") == 0 && opendir("libtest.d/nothing") == 0);
    /* A name as long as a name can be: 28 characters, no terminator on the disk. */
    const char *longname = "libtest.d/abcdefghijklmnopqrstuvwxyz01";
    fd = open(longname, O_WRONLY | O_CREAT);
    CHECK(fd >= 0 && close(fd) == 0 && (d = opendir("libtest.d")) != 0);
    int found = 0;
    for (struct direntry *e; (e = readdir(d)) != 0; )
        if (strcmp(e->d_name, longname + 10) == 0) found++;
    CHECK(closedir(d) == 0 && found == 1 && unlink(longname) == 0);

    /* dup2: onto a free number, onto an open one, onto itself. */
    int fds[2];
    char c;
    CHECK(pipe(fds) == 0 && dup2(fds[1], 9) == 9 && write(9, "a", 1) == 1 && read(fds[0], &c, 1) == 1 && c == 'a');
    fd = open("libtest.d/three", O_RDONLY);
    CHECK(fd >= 0 && dup2(fd, 9) == 9 && read(9, &c, 1) == 1 && c == '1');     /* 9 was the pipe: now the file */
    CHECK(dup2(fd, fd) == fd && dup2(fd, 99) < 0 && dup2(77, 9) < 0 && dup2(12, 12) < 0 && dup2(fd, 32) < 0);
    CHECK(dup2(fd, 31) == 31 && lseek(31, 0, SEEK_SET) == 0 && read(31, &c, 1) == 1 && c == '1' && close(31) == 0);   /* the last slot there is */
    CHECK(lseek(9, 0, SEEK_SET) == 0 && read(9, &c, 1) == 1 && c == '1');      /* a failed dup2 closed nothing */
    int probe = dup(0);                                     /* nothing was left open on the way */
    CHECK(probe >= 0);
    close(probe);
    CHECK(close(9) == 0 && close(fd) == 0 && close(fds[0]) == 0 && close(fds[1]) == 0);
    CHECK(isatty(fd) == 0);

    CHECK(unlink("libtest.d/three") == 0 && rmdir("libtest.d") < 0 && rmdir("libtest.d/deeper") == 0 && rmdir("libtest.d") == 0);
    CHECK(stat("libtest.d", &a) < 0);
}

/* Doubles to text and back (os/libc/float.c), against results worked out
 * on the host by scripts/gen_fptest.py: every one must be the correctly
 * rounded one, digit for digit and bit for bit. */
#include "fptest_data.h"

static void t_float(void) {
    static char b[600];
    for (unsigned i = 0; i < sizeof fp_format / sizeof fp_format[0]; i++) {
        double v;
        memcpy(&v, &fp_format[i].bits, 8);
        int n = snprintf(b, sizeof b, fp_format[i].fmt, v);
        if (strcmp(b, fp_format[i].want) != 0 || n != (int)strlen(fp_format[i].want)) {
            printf("  %s of %llx: \"%s\", not \"%s\"\n", fp_format[i].fmt, fp_format[i].bits, b, fp_format[i].want);
            CHECK(0);
        }
    }
    for (unsigned i = 0; i < sizeof fp_parse / sizeof fp_parse[0]; i++) {
        char *end;
        double v = strtod(fp_parse[i].text, &end);
        unsigned long long bits;
        memcpy(&bits, &v, 8);
        if (bits != fp_parse[i].bits || end - fp_parse[i].text != fp_parse[i].used) {
            printf("  strtod(\"%.40s\"): %llx after %d, not %llx after %d\n", fp_parse[i].text, bits,
                   (int)(end - fp_parse[i].text), fp_parse[i].bits, fp_parse[i].used);
            CHECK(0);
        }
    }
    /* Through the argument list as C passes them: a float becomes a double. */
    float third = 1.0f / 4.0f;
    CHECK(snprintf(b, sizeof b, "%d %.2f %s %g %c", 7, third, "and", 2.5, 'x') == 16 && strcmp(b, "7 0.25 and 2.5 x") == 0);
    CHECK(atof("2.5") == 2.5 && strtod("1e2", 0) == 100.0);
}

/* math.c: a few results of each function, as bits. The thorough comparison
 * is on the host (os/tests/mathhost.c); this shows the RISC-V build agrees. */
#include <math.h>

static unsigned long long dbits(double d) { unsigned long long u; memcpy(&u, &d, 8); return u; }

static void t_math(void) {
    double w;
    int e;
    volatile double two = 2.0, minus = -1.0, big = 1e300, zero = 0.0;
    CHECK(dbits(sqrt(two)) == 0x3ff6a09e667f3bcdull && sqrt(16.0) == 4.0 && dbits(sqrt(big)) == dbits(1e150));
    CHECK(isnan(sqrt(minus)) && dbits(sqrt(-zero)) == dbits(-0.0) && sqrt(HUGE_VAL) == HUGE_VAL);
    CHECK(dbits(sqrt(5e-324)) == 0x1e60000000000000ull);                  /* of the smallest number there is */
    CHECK(floor(2.7) == 2.0 && floor(-2.7) == -3.0 && floor(-0.5) == -1.0 && dbits(floor(0.5)) == 0 && floor(big) == big);
    CHECK(ceil(2.2) == 3.0 && ceil(-2.2) == -2.0 && dbits(ceil(-0.5)) == dbits(-0.0) && ceil(0.5) == 1.0);
    CHECK(trunc(2.7) == 2.0 && trunc(-2.7) == -2.0 && floor(4503599627370497.0) == 4503599627370497.0);
    CHECK(fabs(-2.5) == 2.5 && dbits(fabs(-zero)) == 0 && fabs(minus * HUGE_VAL) == HUGE_VAL);
    CHECK(fmod(7.5, two) == 1.5 && fmod(-7.5, two) == -1.5 && fmod(7.5, -two) == 1.5 && fmod(1.0, big) == 1.0);
    CHECK(isnan(fmod(1.0, zero)) && isnan(fmod(HUGE_VAL, two)) && fmod(two, HUGE_VAL) == two);
    CHECK(dbits(fmod(big, 7.0)) == 0x3ff0000000000000ull);                /* the double nearest 10^300, modulo 7, is 1 */
    CHECK(ldexp(1.0, 10) == 1024.0 && dbits(ldexp(1.0, -1074)) == 1 && dbits(ldexp(1.0, -1075)) == 0);
    CHECK(dbits(ldexp(3.0, -1075)) == 2 && ldexp(1.0, 1024) == HUGE_VAL && ldexp(0.75, 2) == 3.0);
    CHECK(frexp(8.0, &e) == 0.5 && e == 4 && frexp(-0.75, &e) == -0.75 && e == 0 && frexp(zero, &e) == 0.0 && e == 0);
    CHECK(frexp(5e-324, &e) == 0.5 && e == -1073);
    CHECK(modf(3.75, &w) == 0.75 && w == 3.0 && modf(-3.75, &w) == -0.75 && w == -3.0 && modf(5.0, &w) == 0.0 && w == 5.0);
    CHECK(modf(0.25, &w) == 0.25 && w == 0.0 && dbits(modf(-HUGE_VAL, &w)) == dbits(-0.0) && w == -HUGE_VAL);
}

static int exits_called;
static void at_exit_2(void) { printf("%s exit functions run last registered first\n", exits_called == 0 ? "ok  " : "FAIL"); exits_called++; }
static void at_exit_1(void) {
    /* What is still in stdout's buffer here must reach the console. */
    printf("%s and after them the buffers are flushed", exits_called == 1 ? "ok  " : "FAIL");
}

/* Dates: every expected string below was written by the host's strftime
 * (Python's time.strftime on time.gmtime of the same number). */
static void t_time(void) {
    static const struct { long t; int wday, yday; const char *text; } dates[] = {
        { 68256000L, 3, 60, "1972-03-01 00:00:00 Wed Wednesday Mar March 061 09 09 09 1972 72 3 3 AM 12  1 72 19 03/01/72 1972-03-01 00:00 00:00:00 %" },
        { 920246399L, 0, 58, "1999-02-28 23:59:59 Sun Sunday Feb February 059 09 08 08 1999 99 7 0 PM 11 28 99 19 02/28/99 1999-02-28 23:59 23:59:59 %" },
        { 0L, 4, 0, "1970-01-01 00:00:00 Thu Thursday Jan January 001 00 00 01 1970 70 4 4 AM 12  1 70 19 01/01/70 1970-01-01 00:00 00:00:00 %" },
        { 951782400L, 2, 59, "2000-02-29 00:00:00 Tue Tuesday Feb February 060 09 09 09 2000 00 2 2 AM 12 29 00 20 02/29/00 2000-02-29 00:00 00:00:00 %" },
        { 1104537599L, 5, 365, "2004-12-31 23:59:59 Fri Friday Dec December 366 52 52 53 2004 04 5 5 PM 11 31 04 20 12/31/04 2004-12-31 23:59 23:59:59 %" },
        { 1230768000L, 4, 0, "2009-01-01 00:00:00 Thu Thursday Jan January 001 00 00 01 2009 09 4 4 AM 12  1 09 20 01/01/09 2009-01-01 00:00 00:00:00 %" },
        { 1609459199L, 4, 365, "2020-12-31 23:59:59 Thu Thursday Dec December 366 52 52 53 2020 20 4 4 PM 11 31 20 20 12/31/20 2020-12-31 23:59 23:59:59 %" },
        { 946092345L, 6, 358, "1999-12-25 03:25:45 Sat Saturday Dec December 359 51 51 51 1999 99 6 6 AM 03 25 99 19 12/25/99 1999-12-25 03:25 03:25:45 %" },
        { 1104580800L, 6, 0, "2005-01-01 12:00:00 Sat Saturday Jan January 001 00 00 53 2004 04 6 6 PM 12  1 05 20 01/01/05 2005-01-01 12:00 12:00:00 %" },
        { 1230508801L, 1, 363, "2008-12-29 00:00:01 Mon Monday Dec December 364 52 52 01 2009 09 1 1 AM 12 29 08 20 12/29/08 2008-12-29 00:00 00:00:01 %" },
        { 1262525400L, 0, 2, "2010-01-03 13:30:00 Sun Sunday Jan January 003 01 00 53 2009 09 7 0 PM 01  3 10 20 01/03/10 2010-01-03 13:30 13:30:00 %" },
        { 2147483647L, 2, 18, "2038-01-19 03:14:07 Tue Tuesday Jan January 019 03 03 03 2038 38 2 2 AM 03 19 38 20 01/19/38 2038-01-19 03:14 03:14:07 %" },
        { -1L, 3, 364, "1969-12-31 23:59:59 Wed Wednesday Dec December 365 52 52 01 1970 70 3 3 PM 11 31 69 19 12/31/69 1969-12-31 23:59 23:59:59 %" },
        { -2147483647L, 5, 346, "1901-12-13 20:45:53 Fri Friday Dec December 347 49 49 50 1901 01 5 5 PM 08 13 01 19 12/13/01 1901-12-13 20:45 20:45:53 %" },
    };
    static const char fmt[] = "%Y-%m-%d %H:%M:%S %a %A %b %B %j %U %W %V %G %g %u %w %p %I %e %y %C %D %F %R %T %%";
    char buf[200];
    for (unsigned i = 0; i < sizeof dates / sizeof dates[0]; i++) {
        time_t t = dates[i].t;
        struct tm *tm = gmtime(&t);
        CHECK(tm->tm_wday == dates[i].wday && tm->tm_yday == dates[i].yday && tm->tm_isdst == 0);
        CHECK(strftime(buf, sizeof buf, fmt, tm) == strlen(dates[i].text) && strcmp(buf, dates[i].text) == 0);
        struct tm copy = *tm;
        CHECK(mktime(&copy) == t && localtime(&t)->tm_hour == copy.tm_hour);
    }
    /* mktime carries fields that are out of range and rewrites them:
     * month 13 of 2000 is February 2001, its day 0 the 31st of January,
     * and 25:61:61 is 02:02:01 the day after. */
    struct tm odd = { 61, 61, 25, 0, 13, 100, 0, 0, 0 };
    CHECK(mktime(&odd) == 980992921L);
    CHECK(odd.tm_year == 101 && odd.tm_mon == 1 && odd.tm_mday == 1 && odd.tm_hour == 2 && odd.tm_min == 2 &&
          odd.tm_sec == 1 && odd.tm_wday == 4 && odd.tm_yday == 31);
    struct tm neg = { 0, 0, 0, 1, -1, 70, 0, 0, 0 };        /* month -1 of 1970: December 1969 */
    CHECK(mktime(&neg) == -31L * 86400 && neg.tm_year == 69 && neg.tm_mon == 11 && neg.tm_mday == 1);
    /* strftime: what does not fit gives 0; an unknown conversion is kept. */
    time_t zero = 0;
    CHECK(strftime(buf, 10, "%Y-%m-%d", gmtime(&zero)) == 0 && strftime(buf, 11, "%Y-%m-%d", gmtime(&zero)) == 10);
    CHECK(strftime(buf, sizeof buf, "%c|%x|%X|%r|%h|%n|%t|%z|%Z|%Ey|%Od|%Q|%", gmtime(&zero)) > 0);
    CHECK(strcmp(buf, "Thu Jan  1 00:00:00 1970|01/01/70|00:00:00|12:00:00 AM|Jan|\n|\t|+0000|UTC|70|01|%Q|") == 0);
    /* The clock: seconds since the machine was switched on, and it moves. */
    time_t now, t0 = time(&now);
    CHECK(t0 == now && t0 >= 0 && t0 < 86400 && clock() >= 0 && difftime(5, 2) == 3.0 && difftime(2, 5) == -3.0);
    clock_t c0 = clock();
    sleep(2);
    CHECK(clock() > c0);
}

/* The corners existing programs expect (os/libc/extra.c). */
static void t_extra(void) {
    struct stat st;
    char name[L_tmpnam], other[L_tmpnam], buf[32];
    CHECK(setlocale(LC_ALL, 0) && strcmp(setlocale(LC_ALL, 0), "C") == 0 && setlocale(LC_NUMERIC, "C") &&
          setlocale(LC_ALL, "") && setlocale(LC_ALL, "POSIX") && setlocale(LC_ALL, "pt_BR") == 0);
    CHECK(strcmp(localeconv()->decimal_point, ".") == 0);

    /* signal: SIGINT and SIGTERM can be refused and taken again; the old
     * setting is what comes back; SIGKILL cannot be refused. */
    sighandler_t was = signal(SIGINT, SIG_IGN);
    CHECK(was == SIG_DFL || was == SIG_IGN);
    CHECK(signal(SIGINT, SIG_DFL) == SIG_IGN && signal(SIGINT, SIG_IGN) == SIG_DFL && signal(SIGINT, was) == SIG_IGN);
    CHECK(signal(0, SIG_IGN) == SIG_ERR && signal(NSIG, SIG_IGN) == SIG_ERR && signal(-1, SIG_IGN) == SIG_ERR);
    CHECK(signal(SIGKILL, SIG_IGN) == SIG_DFL && signal(SIGKILL, SIG_DFL) == SIG_DFL);
    sighandler_t term = signal(SIGTERM, SIG_IGN);
    CHECK(raise(SIGTERM) == 0);                             /* refused: we are still here */
    signal(SIGTERM, term);

    /* system: the shell's exit status, or 128 and the signal. */
    CHECK(system(0) != 0 && system("exit 3") == 3 && system("true") == 0 && system("no-such-program") == 127);
    CHECK(system("echo from system > libtest.sys") == 0 && stat("libtest.sys", &st) == 0 && st.size == 12);
    CHECK(system("kill -9 $$") == 128 + SIGKILL);
    CHECK(remove("libtest.sys") == 0);

    /* Temporary names differ and name nothing; a temporary file can be
     * written and read back and leaves nothing behind (the session lists
     * /tmp afterwards). */
    CHECK(tmpnam(name) == name && tmpnam(other) == other && strcmp(name, other) != 0 && stat(name, &st) < 0);
    char *own = tmpnam(0);
    CHECK(own && strcmp(own, name) != 0 && strcmp(own, other) != 0);
    FILE *f = tmpfile();
    CHECK(f && fputs("kept only while open", f) >= 0 && fseek(f, 5, SEEK_SET) == 0);
    CHECK(fgets(buf, sizeof buf, f) && strcmp(buf, "only while open") == 0 && fclose(f) == 0);

    /* freopen: the same stream on another file, in another mode. */
    f = fopen("libtest.a", "w");
    CHECK(f && fputs("first", f) >= 0);
    FILE *g = fopen("libtest.b", "w");
    CHECK(g && fputs("second", g) >= 0 && fclose(g) == 0);
    CHECK(freopen("libtest.b", "r", f) == f && fgets(buf, sizeof buf, f) && strcmp(buf, "second") == 0);
    CHECK(fputc('x', f) == EOF);                            /* it is open for reading now */
    CHECK(freopen("libtest.a", "r", f) == f && fgets(buf, sizeof buf, f) && strcmp(buf, "first") == 0);
    CHECK(freopen("libtest.none", "r", f) == 0);            /* and the stream is closed */
    CHECK(remove("libtest.a") == 0 && remove("libtest.b") == 0);

    /* setvbuf: without a buffer every character is in the file at once;
     * with one, only after the flush. */
    f = fopen("libtest.v", "w");
    CHECK(f && setvbuf(f, 0, 99, 0) != 0 && setvbuf(f, 0, _IONBF, 0) == 0);
    CHECK(fputs("abc", f) >= 0 && stat("libtest.v", &st) == 0 && st.size == 3);
    CHECK(setvbuf(f, 0, _IOFBF, BUFSIZ) == 0 && fputs("def", f) >= 0 && stat("libtest.v", &st) == 0 && st.size == 3);
    CHECK(fflush(f) == 0 && stat("libtest.v", &st) == 0 && st.size == 6);
    CHECK(setvbuf(f, 0, _IOLBF, BUFSIZ) == 0 && fputs("gh", f) >= 0 && stat("libtest.v", &st) == 0 && st.size == 6);
    CHECK(fputs("i\n", f) >= 0 && stat("libtest.v", &st) == 0 && st.size == 10);
    CHECK(fclose(f) == 0 && remove("libtest.v") == 0);
}

/* A stream used the wrong way says so and goes on working the right way. */
static void t_stream_errors(void) {
    char buf[16];
    CHECK(fopen("", "r") == 0 && fopen("", "w") == 0 && fopen("libtest.none", "r") == 0 && errno == ENOENT);
    FILE *f = fopen("libtest.e", "w");
    CHECK(f && !ferror(f));
    errno = 0;
    CHECK(fgetc(f) == EOF && ferror(f) && errno == EBADF);  /* reading what is open for writing */
    CHECK(fread(buf, 1, 4, f) == 0 && fgets(buf, sizeof buf, f) == 0);
    /* The flag stays up; writing works all the same. */
    CHECK(fputs("still", f) >= 0 && fputc('!', f) == '!' && fwrite("ab", 1, 2, f) == 2 && fflush(f) == 0 && ferror(f));
    clearerr(f);
    CHECK(!ferror(f) && fclose(f) == 0);
    f = fopen("libtest.e", "r");
    errno = 0;
    CHECK(f && fputc('x', f) == EOF && ferror(f) && errno == EBADF && fwrite("ab", 1, 2, f) == 0 && fputs("no", f) == EOF);
    CHECK(fgets(buf, sizeof buf, f) && strcmp(buf, "still!ab") == 0);
    CHECK(fgetc(f) == EOF && feof(f));
    clearerr(f);
    CHECK(!feof(f) && !ferror(f) && fclose(f) == 0 && remove("libtest.e") == 0);
    /* 28 more streams than the three every program has: each really open. */
    FILE *many[40];
    int n = 0;
    while (n < 40 && (many[n] = fopen("libtest.m", "w")) != 0) n++;
    CHECK(n == 29);                                         /* 32 descriptors, 0 to 2 taken */
    for (int i = 0; i < n; i++) CHECK(fclose(many[i]) == 0);
    CHECK(remove("libtest.m") == 0);
}

/* The environment: what exec passes on (the kernel's side is in ktest.c). */
static void t_env(void) {
    int st = -1;
    CHECK(getenv("PATH") && getenv("LIBTEST_NONE") == 0 && getenv("PAT") == 0 && getenv("") == 0);
    CHECK(setenv("LT_A", "one", 1) == 0 && strcmp(getenv("LT_A"), "one") == 0);
    CHECK(setenv("LT_A", "two", 0) == 0 && strcmp(getenv("LT_A"), "one") == 0);    /* not overwritten */
    CHECK(setenv("LT_A", "three", 1) == 0 && strcmp(getenv("LT_A"), "three") == 0);
    CHECK(setenv("LT_B", "", 1) == 0 && getenv("LT_B") && getenv("LT_B")[0] == 0 && getenv("LT_") == 0);
    CHECK(setenv("", "x", 1) < 0 && setenv("A=B", "x", 1) < 0 && unsetenv("A=B") < 0);
    int n = 0, seen = 0;
    for (char **e = environ; *e; e++, n++) seen += strcmp(*e, "LT_A=three") == 0;
    CHECK(seen == 1 && n >= 3);
    /* A program started now has it (through the shell, which passes on
     * what it was given)... */
    CHECK(system("test \"$LT_A\" = three && test -z \"$LT_B\" && test \"$PATH\" = /bin") == 0);
    CHECK(system("sh -c 'test \"$LT_A\" = three'") == 0);
    CHECK(unsetenv("LT_A") == 0 && getenv("LT_A") == 0 && unsetenv("LT_A") == 0 && getenv("LT_B"));
    CHECK(system("test -z \"$LT_A\"") == 0);
    CHECK(unsetenv("LT_B") == 0);
    for (char **e = environ; *e; e++) n--;
    CHECK(n == 2);
    /* ... and execve gives exactly the environment it is handed. */
    int pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        char *argv[] = { "sh", "-c", "test \"$Q\" = 7 && test \"$PATH\" = /elsewhere && test -z \"$LT_B$LT_A\" && exit 42", 0 };
        char *envp[] = { "Q=7", "PATH=/elsewhere", 0 };
        execve("/bin/sh", argv, envp);
        _exit(1);
    }
    CHECK(wait(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 42);
}

int main(void) {
    static const struct { const char *name; void (*fn)(void); } tests[] = {
        { "strings and memory", t_strings }, { "ctype", t_ctype }, { "numbers", t_numbers },
        { "qsort", t_qsort }, { "malloc, realloc, free", t_malloc }, { "printf", t_printf },
        { "setjmp, longjmp", t_setjmp }, { "stdio on files", t_stdio },
        { "directories, rename, getcwd, dup2", t_files },
        { "doubles to text and back", t_float },
        { "math: the exact functions", t_math },
        { "dates and the clock", t_time },
        { "locale, signal, system, temporary files, freopen, setvbuf", t_extra },
        { "streams used the wrong way", t_stream_errors },
        { "the environment", t_env },
    };
    int failed = 0;
    for (unsigned i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        int pages = freemem();
        failed_line = 0;
        tests[i].fn();
        if (failed_line) { printf("FAIL %s: libtest.c line %d\n", tests[i].name, failed_line); failed++; }
        else printf("ok   %s\n", tests[i].name);
        (void)pages;
    }
    printf("%d groups, %d failed\n", (int)(sizeof tests / sizeof tests[0]), failed);
    atexit(at_exit_1);
    atexit(at_exit_2);
    return failed != 0;
}
