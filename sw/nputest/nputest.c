/* nputest.c - the neural engine in the SoC, as a program sees it (roadmap
 * X14, docs/NPU.md, docs/SOC.md).
 *
 * What the engine computes is tested where it stands alone (make
 * npu-test) and by sw/npudemo. This tests what joining it to the SoC adds:
 * its registers on the processor's bus, its copies through the RAM's data
 * port in the cycles the processor and the GPU leave, its bus errors, and
 * that a word it writes is the word the processor then reads (the
 * out-of-order core keeps words in caches) and ends a reservation.
 * Nothing printed may depend on how long anything takes: on the reference
 * model the engine and the GPU are done the moment they are started.
 */
#include "soc.h"
#include "video.h"
#include "gpu_cmd.h"

#define NPU(i)   REG32(0x20050000 + 4 * (i))
enum { CTRL, CMD, MADDR, LADDR, LEN, ABASE, WBASE, K, OBASE, FLAGS, NT, BBASE, CYCLES, INFO };
enum { LOAD_W = 1, LOAD_A, LOAD_O, STORE_A, STORE_O, MATMUL };
#define GPU_CTRL   REG32(0x20040000u)
#define GPU_LIST   REG32(0x20040004u)
#define GPU_COUNT  REG32(0x2004000cu)

#define RAM_BASE 0x80000000u
extern char __ram_size[];                       /* its address is the size (the linker's) */
#define RAM_END  (RAM_BASE + (uint32_t)__ram_size)

#define AWORDS 2048                             /* all of the engine's A, in words of this memory */
static uint32_t src[AWORDS], back[AWORDS];
static uint8_t  pic[64 * 64];
static uint32_t words[16];
static gpu_list list = {words, 0, 16};
static uint32_t words2[8];
static gpu_list list2 = {words2, 0, 8};
static int failed;

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    printf("unexpected trap, mcause %x mepc %x mtval %x\n", mcause, mepc, mtval);
    exit(1);
}

static void check(int ok, const char *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    failed += !ok;
}

static void start(uint32_t cmd, void *mem, uint32_t laddr, uint32_t len) {
    NPU(CMD) = cmd; NPU(MADDR) = (uint32_t)mem; NPU(LADDR) = laddr; NPU(LEN) = len;
    NPU(CTRL) = 1;
}
static uint32_t wait(void) {
    uint32_t st;
    while ((st = NPU(CTRL)) & 1) ;
    return st;
}
static uint32_t run(uint32_t cmd, void *mem, uint32_t laddr, uint32_t len) {
    start(cmd, mem, laddr, len);
    return wait();
}

static uint32_t rnd_state = 1;
static uint32_t rnd(void) { return rnd_state = rnd_state * 1664525u + 1013904223u; }

static int same(const uint32_t *a, const uint32_t *b, unsigned n) {
    for (unsigned i = 0; i < n; i++)
        if (a[i] != b[i]) return 0;
    return 1;
}

int main(void) {
    int ok;
    printf("nputest: the neural engine in the SoC\n");

    /* 1. The registers. */
    uint32_t info = NPU(INFO);
    printf("grid %u, memories of 2^%u, 2^%u and 2^%u words\n", (unsigned)(info & 0xff),
           (unsigned)(info >> 8 & 0xff), (unsigned)(info >> 16 & 0xff), (unsigned)(info >> 24));
    ok = NPU(CTRL) == 0;
    for (unsigned r = CMD; r <= BBASE; r++) NPU(r) = 0xa5a50000u + 0x1111u * r + 7;
    for (unsigned twice = 0; twice < 2; twice++)                    /* (a read changes nothing) */
        for (unsigned r = CMD; r <= BBASE; r++) {
            uint32_t want = 0xa5a50000u + 0x1111u * r + 7;
            if (r == CMD) want &= 7;
            if (r == FLAGS) want &= 0x1f07;
            ok &= NPU(r) == want;
        }
    ok &= NPU(14) == 0 && NPU(15) == 0 && NPU(CTRL) == 0;
    check(ok, "registers read as written, nothing starts by itself");

    /* 2. All of A there and back while the processor works in RAM. */
    for (unsigned i = 0; i < AWORDS; i++) src[i] = rnd();
    start(LOAD_A, src, 0, AWORDS);
    {
        static volatile uint32_t scratch[64];
        uint32_t sum = 0;
        for (unsigned i = 0; i < 3000; i++) {
            scratch[i & 63] = i * 2654435761u;
            sum += scratch[(i * 7) & 63];
        }
        ok = sum == 0x1a712554u;
        if (!ok) printf("sum %x\n", (unsigned)sum);
    }
    ok &= wait() == 2;
    start(STORE_A, back, 0, AWORDS);
    for (unsigned i = 0; i < 64; i++) words[i & 15] ^= i;            /* stores of the processor's beside the engine's */
    for (unsigned i = 0; i < 16; i++) words[i] = 0;
    ok &= wait() == 2;
    check(ok && same(src, back, AWORDS), "2048 words to the engine and back beside the processor's own work");
    {
        uint32_t c1 = NPU(CYCLES), c2 = NPU(CYCLES);                /* counted, and not cleared by a read */
        ok = c1 != 0 && c1 == c2;
    }
    NPU(CYCLES) = 0;
    check(ok && NPU(CYCLES) == 0 && run(LOAD_A, src, 0, 0) == 2 && NPU(CYCLES) == 0, "a copy of nothing is done at once");

    /* 3. What the engine wrote is what the processor reads next, whatever
     * it read or wrote there before. */
    ok = 1;
    for (unsigned round = 0; round < 4; round++) {
        unsigned n = 64 << round;                                   /* 64 .. 512 words */
        uint32_t *at = back + 100 * round;
        uint32_t sum = 0;
        for (unsigned i = 0; i < n; i++) at[i] = ~src[i] + round;   /* the processor's own values there */
        for (unsigned i = 0; i < n; i++) sum += at[i];              /* and read */
        ok &= run(STORE_A, at, 8 * round, n) == 2;                  /* the engine's over them */
        for (unsigned i = 0; i < n; i++) ok &= at[i] == src[2 * round + i];
        at[3] = sum;                                                /* the processor's again */
        ok &= run(LOAD_A, at, 4096, 8) == 2 && run(STORE_A, at + 16, 4096, 8) == 2;
        ok &= at[19] == sum && at[16] == src[2 * round];
        ok &= run(LOAD_A, src, 0, AWORDS) == 2;                     /* A as it was */
    }
    check(ok, "the processor reads what the engine wrote");

    /* 4. A reservation ends when the engine writes the word, and only then. */
    {
        uint32_t *w = back + 5, got, sc;
        *w = 111;
        __asm__ volatile("lr.w %0, (%1)" : "=&r"(got) : "r"(w));
        ok = got == 111 && run(STORE_A, w, 0, 1) == 2;
        __asm__ volatile("sc.w %0, %2, (%1)" : "=&r"(sc) : "r"(w), "r"(222));
        ok &= sc != 0 && *w == src[0];
        __asm__ volatile("lr.w %0, (%1)" : "=&r"(got) : "r"(w));
        ok &= got == src[0] && run(STORE_A, w + 1, 4, 1) == 2;
        __asm__ volatile("sc.w %0, %2, (%1)" : "=&r"(sc) : "r"(w), "r"(333));
        ok &= sc == 0 && w[0] == 333 && w[1] == src[1];
        /* The engine's read of the word is not a write of it. */
        __asm__ volatile("lr.w %0, (%1)" : "=&r"(got) : "r"(w));
        ok &= got == 333 && run(LOAD_A, w, 4096, 1) == 2;
        __asm__ volatile("sc.w %0, %2, (%1)" : "=&r"(sc) : "r"(w), "r"(444));
        ok &= sc == 0 && w[0] == 444;
        ok &= run(LOAD_A, src, 0, AWORDS) == 2;                     /* A as it was */
    }
    check(ok, "the engine's write ends a reservation of that word and of no other");

    /* 5. Bus errors and unknown commands end a command with the error bit. */
    ok = run(LOAD_A, (void *)0x10000000u, 0, 4) == 6;               /* the UART is not memory to the engine */
    ok &= run(STORE_A, (void *)0x20000000u, 0, 4) == 6;             /* nor are the pixels */
    ok &= run(STORE_O, (void *)(RAM_BASE - 4), 0, 1) == 6;
    {
        /* ... and such a write lands nowhere: not in the word of RAM that
         * has the same low address bits either. The engine itself reads
         * that word back (the processor's own read of it could be its
         * cache's, which is not told of a write outside RAM). */
        uint32_t *t = back + 200;
        for (unsigned i = 0; i < 4; i++) t[i] = 0x7e570000u + i;
        ok &= run(STORE_A, (void *)((uint32_t)t - RAM_BASE + 0x40000000u), 0, 4) == 6;
        ok &= run(LOAD_A, t, 4096, 4) == 2 && run(STORE_A, back + 300, 4096, 4) == 2;
        for (unsigned i = 0; i < 4; i++) ok &= back[300 + i] == 0x7e570000u + i && t[i] == 0x7e570000u + i;
    }
    ok &= run(LOAD_A, back, 0, AWORDS) == 2;                        /* and the next command is whole */
    ok &= run(LOAD_A, src, 0, AWORDS) == 2;
    check(ok, "addresses outside RAM are the engine's bus error");
    {
        /* A copy that runs off the end of RAM did what came before the end. */
        /* The last two words of RAM are where main saved registers it
         * will never take back (it leaves through exit); one of them was
         * never written before, which a simulator with unknown values
         * shows. They are given values here. */
        uint32_t *end = (uint32_t *)(RAM_END - 8), e0 = 0x600df00du, e1 = 0x0badcafeu;
        end[0] = e0; end[1] = e1;
        ok = run(LOAD_A, end, 800, 4) == 6;
        ok &= run(STORE_A, back, 800, 4) == 2;
        ok &= back[0] == e0 && back[1] == e1 && back[2] == src[202] && back[3] == src[203];
        ok &= run(STORE_O, end + 1, 0, 3) == 6 && end[0] == e0;
        end[1] = e1;
    }
    check(ok, "a copy over the end of RAM stops there");
    NPU(CMD) = 0; NPU(CTRL) = 1; ok = wait() == 6;
    NPU(CMD) = 7; NPU(CTRL) = 1; ok &= wait() == 6;
    NPU(CTRL) = 0; ok &= NPU(CTRL) == 6;                            /* a write without the start bit starts nothing */
    ok &= run(LOAD_A, src, 0, 1) == 2;
    check(ok, "unknown commands end with the error bit");

    /* 6. The GPU and the engine at once: both use the RAM's data port in
     * the cycles the processor leaves. */
    for (unsigned i = 0; i < sizeof pic; i++) pic[i] = (uint8_t)(rnd() >> 28);
    gpu_fill(&list, GPU_FILL_COLOUR, 0, 0, 159, 119, 0, 0);
    gpu_blit(&list, (uint32_t)pic, 10, 20, 64, 64, -1);
    gpu_end(&list);
    for (unsigned i = 0; i < AWORDS; i++) src[i] = rnd();
    GPU_LIST = (uint32_t)words;
    GPU_CTRL = 1;
    start(LOAD_A, src, 0, AWORDS);
    ok = wait() == 2;
    /* (That list begins by filling the screen, which takes the GPU longer
     * than the engine's copy and reads no memory: its reads of the picture
     * came after the engine was done. This one only copies the picture, to
     * another place, so the GPU reads RAM while the engine writes it.) */
    gpu_blit(&list2, (uint32_t)pic, 80, 40, 64, 64, -1);
    gpu_end(&list2);
    while (GPU_CTRL & 1) { }
    uint32_t drew = GPU_COUNT;
    GPU_LIST = (uint32_t)words2;
    GPU_CTRL = 1;                                                   /* the picture again, */
    start(STORE_A, back, 0, AWORDS);                                /* beside the engine's writes */
    ok &= wait() == 2;
    while (GPU_CTRL & 1) { }
    {
        uint32_t sum = 0, want = 0;
        for (unsigned y = 0; y < 64; y++)
            for (unsigned x = 0; x < 64; x++) {
                sum = sum * 31 + VIDEO_PIXEL((40 + y) * 160 + 80 + x);
                want = want * 31 + pic[y * 64 + x];
            }
        ok &= sum == want;
    }
    {
        uint32_t sum = 0, want = 0;
        for (unsigned y = 0; y < 64; y++)
            for (unsigned x = 0; x < 64; x++) {
                sum = sum * 31 + VIDEO_PIXEL((20 + y) * 160 + 10 + x);
                want = want * 31 + pic[y * 64 + x];
            }
        ok &= sum == want && GPU_CTRL == 0 && VIDEO_PIXEL(0) == 0;
        printf("the GPU drew %u pixels, then %u\n", (unsigned)drew, (unsigned)GPU_COUNT);
    }
    check(ok && same(src, back, AWORDS), "the GPU's picture and the engine's copies at once");

    printf("%d failed\n", failed);
    exit(failed);
}
