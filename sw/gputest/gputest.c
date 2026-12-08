/* gputest.c - the GPU in the SoC, as a program sees it (docs/GPU.md).
 *
 * Builds command lists with gpu/driver/gpu_cmd.h, lets the GPU draw them
 * and shows each picture. scripts/gpu_soc_test.py runs this on the RTL and
 * on the reference model and compares the pictures and this output, so
 * nothing printed here may depend on how long the GPU takes (on the
 * reference model it is never busy), except two lines near the end, which
 * the script knows.
 */
#include "video.h"
#include "gpu_cmd.h"

#define GPU_CTRL   REG32(0x20040000u)
#define GPU_LIST   REG32(0x20040004u)
#define GPU_PC     REG32(0x20040008u)
#define GPU_COUNT  REG32(0x2004000cu)

#define W 160
#define H 120

static uint32_t words[1200];
static gpu_list list = {words, 0, 1200};

static volatile uint32_t faults;

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    if (mcause == 5 || mcause == 7) {       /* load or store access fault: skip it */
        faults++;
        return mepc + ((*(const volatile uint16_t *)mepc & 3) == 3 ? 4 : 2);
    }
    printf("unexpected trap, mcause %x\n", mcause);
    exit(1);
}

static void show(void) {
    putchar('\f');                          /* "picture complete" */
    while (UART_TXDATA & 0x80000000u) ;
    uint32_t f = VIDEO_FRAME;
    while (VIDEO_FRAME - f < 2) ;
}

static void start(void) {
    gpu_end(&list);
    GPU_LIST = (uint32_t)words;
    GPU_CTRL = 1;
    list.n = 0;
}

static void wait(void) {
    while (GPU_CTRL & 1) ;
}

static void run(const char *what) {
    start();
    wait();
    printf("%s: ctrl %x, %d pixels\n", what, GPU_CTRL, GPU_COUNT);
}

/* A texture and a sprite, a byte a pixel. */
static uint8_t texture[16 * 16];
static uint8_t sprite[12 * 9 + 3];

static gpu_vertex vx(int x16, int y16, unsigned z, unsigned shade, int u, int v) {
    gpu_vertex r = {x16, y16, z, shade, u << 16, v << 16};
    return r;
}

static void quad(unsigned flags, gpu_vertex a, gpu_vertex b, gpu_vertex c, gpu_vertex d, unsigned colour) {
    gpu_tri(&list, flags, &a, &b, &c, colour, 0, (uint32_t)texture, 4, 4);
    gpu_tri(&list, flags, &a, &c, &d, colour, 0, (uint32_t)texture, 4, 4);
}

int main(void) {
    /* Black, six colours, a grey ramp from 7 to 15. */
    static const uint16_t colours[7] = {0x000, 0xa00, 0x0a0, 0xa50, 0x00a, 0xa0a, 0x0aa};
    static const uint8_t grey[9] = {2, 3, 5, 6, 8, 9, 11, 13, 15};
    for (unsigned i = 0; i < 16; i++)
        VIDEO_PALETTE(i) = i < 7 ? colours[i] : 0x111u * grey[i - 7];
    for (unsigned y = 0; y < 16; y++)
        for (unsigned x = 0; x < 16; x++)
            texture[y * 16 + x] = ((x >> 2) ^ (y >> 2)) & 1 ? 12 : 8;
    for (unsigned y = 0; y < 9; y++)
        for (unsigned x = 0; x < 12; x++)
            sprite[3 + y * 12 + x] = (x == 0 || y == 0 || x == 11 || y == 8) ? 6 : (x + y) % 3 ? 0 : 5;

    printf("registers: ctrl %x list %x count %d\n", GPU_CTRL, GPU_LIST, GPU_COUNT);

    /* 1. Fills, blits and copies. */
    gpu_fill(&list, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 1, 0xffff);
    for (unsigned i = 0; i < 6; i++)
        gpu_fill(&list, GPU_FILL_COLOUR, 10 + 22 * i, 10 + 6 * i, 40 + 22 * i, 30 + 6 * i, 2 + i, 0);
    for (unsigned i = 0; i < 8; i++)
        gpu_blit(&list, (uint32_t)sprite + 3, 5 + 19 * i, 70 + (i & 1) * 4, 12, 9, i & 2 ? 0 : -1);
    gpu_blit(&list, (uint32_t)sprite + 3, 154, 114, 12, 9, -1);         /* off two edges */
    gpu_copy(&list, 0, 60, 3, 85, 157, 30, -1);
    gpu_copy(&list, 10, 10, 14, 13, 60, 40, 1);                          /* overlapping, keyed */
    run("fills, blits, copies");
    show();

    /* 2. Triangles: a textured floor, two shaded faces and a flat one, sorted by depth. */
    gpu_fill(&list, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 0, 0xffff);
    unsigned zt = GPU_TRI_ZTEST | GPU_TRI_ZWRITE;
    quad(GPU_TRI_TEX | zt,
         vx(-20 * 16, 80 * 16, 40000, 0, 0, 0), vx(180 * 16, 80 * 16, 40000, 0, 64, 0),
         vx(260 * 16, 130 * 16, 5000, 0, 64, 48), vx(-100 * 16, 130 * 16, 5000, 0, 0, 48), 0);
    quad(GPU_TRI_GOURAUD | GPU_TRI_DITHER | zt,
         vx(30 * 16 + 5, 20 * 16, 20000, 15 * 16, 0, 0), vx(85 * 16, 28 * 16 + 9, 12000, 12 * 16, 0, 0),
         vx(85 * 16, 105 * 16, 12000, 9 * 16, 0, 0), vx(30 * 16 + 5, 90 * 16, 20000, 11 * 16, 0, 0), 0);
    quad(GPU_TRI_GOURAUD | zt,
         vx(85 * 16, 28 * 16 + 9, 12000, 10 * 16, 0, 0), vx(135 * 16, 18 * 16, 22000, 8 * 16, 0, 0),
         vx(135 * 16, 88 * 16, 22000, 7 * 16, 0, 0), vx(85 * 16, 105 * 16, 12000, 8 * 16 + 8, 0, 0), 0);
    /* A flat triangle that passes through the others. */
    {
        gpu_vertex a = vx(5 * 16, 50 * 16, 30000, 0, 0, 0), b = vx(155 * 16, 40 * 16, 8000, 0, 0, 0),
                   c = vx(80 * 16, 75 * 16, 9000, 0, 0, 0);
        gpu_tri(&list, zt, &a, &b, &c, 3, 0, 0, 0, 0);
    }
    run("triangles");
    show();

    /* 3. The processor and the GPU at once. While the GPU draws, the
     * processor works in RAM (its bus has priority, the GPU takes the idle
     * cycles), reads video registers, and then touches pixels: those
     * accesses wait until the GPU is done, so the picture is the same
     * whatever the timing. */
    gpu_fill(&list, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 4, 0xffff);
    quad(GPU_TRI_TEX | GPU_TRI_GOURAUD | zt,
         vx(8 * 16, 8 * 16, 100, 0, 0, 0), vx(152 * 16, 8 * 16, 100, 3 * 16, 40, 0),
         vx(152 * 16, 112 * 16, 100, 3 * 16, 40, 30), vx(8 * 16, 112 * 16, 100, 0, 0, 30), 0);
    start();
    {
        static volatile uint32_t scratch[64];
        uint32_t sum = 0;
        for (unsigned i = 0; i < 2000; i++) {
            scratch[i & 63] = i * 2654435761u;
            sum += scratch[(i * 7) & 63];
        }
        uint32_t size = VIDEO_SIZE;
        VIDEO_PALETTE(4) = 0x00a;
        for (unsigned i = 0; i < 100; i++)
            VIDEO_PIXEL((10 + i) * W + 20 + i) = 2;         /* a diagonal over what the GPU draws */
        uint32_t under = VIDEO_PIXEL(60 * W + 80);
        printf("beside the GPU: sum %x, size %x, pixel %x, ctrl %x, %d pixels\n", sum, size, under, GPU_CTRL,
               GPU_COUNT);
    }
    show();

    /* 4. Errors and odd uses. */
    GPU_LIST = 0x10000000u;                 /* the UART is not memory to the GPU */
    GPU_CTRL = 1;
    wait();
    printf("list at the UART: ctrl %x pc %x\n", GPU_CTRL, GPU_PC);
    words[0] = 0x77;
    GPU_LIST = (uint32_t)words + 2;         /* the low bits are ignored */
    printf("list register: %x\n", GPU_LIST - (uint32_t)words);
    GPU_CTRL = 1;
    wait();
    printf("not a command: ctrl %x pc +%d\n", GPU_CTRL, GPU_PC - (uint32_t)words);
    gpu_blit(&list, 0x7ffffff0u, 50, 50, 4, 4, -1);
    run("blit from nowhere");
    *(volatile uint8_t *)0x20040005u = 0xab;                /* LIST, a byte at a time */
    *(volatile uint8_t *)0x20040004u = 0xff;
    printf("list register after two bytes: %x, the rest %s\n", GPU_LIST & 0xffff,
           ((GPU_LIST ^ (uint32_t)words) & 0xffff0000u) ? "changed" : "kept");
    *(volatile uint8_t *)0x20040001u = 1;                   /* CTRL is its low byte only: no start */
    *(volatile uint16_t *)0x20040002u = 0x0101;
    printf("after writes beside CTRL's low byte: ctrl %x\n", GPU_CTRL);
    faults = 0;
    REG32(0x20040010u) = 1;                 /* past the last register */
    (void)REG32(0x2003fffcu);               /* before the first */
    printf("faults: %d\n", faults);

    /* A start, a stop at once, and then a whole picture: whatever the
     * stopped list drew is gone. (On the reference model it is never
     * stopped: it has finished before the stop.) */
    for (unsigned i = 0; i < 30; i++)
        gpu_copy(&list, 0, 0, 1, 1, 159, 119, -1);
    start();
    GPU_CTRL = 2;
    /* The one line of this program that the two machines print
     * differently: 4 (stopped) on the RTL, 0 on the reference model. */
    printf("a stop at once: ctrl %d\n", GPU_CTRL);
    wait();
    /* And the other: how often the processor saw the GPU busy while it
     * cleared the screen. Never, on the reference model. */
    gpu_fill(&list, GPU_FILL_COLOUR, 0, 0, W - 1, H - 1, 0, 0);
    start();
    {
        unsigned seen = 0;
        while (GPU_CTRL & 1)
            seen++;
        printf("seen busy: %d times\n", seen);
    }
    gpu_fill(&list, GPU_FILL_COLOUR | GPU_FILL_DEPTH, 0, 0, W - 1, H - 1, 7, 0xffff);
    for (unsigned i = 0; i < 9; i++) {
        gpu_vertex a = vx((10 + 16 * i) * 16, 100 * 16, 0, 0, 0, 0), b = vx((18 + 16 * i) * 16 + 8, 15 * 16, 0, 0, 0, 0),
                   c = vx((26 + 16 * i) * 16, 100 * 16, 0, 0, 0, 0);
        gpu_tri(&list, 0, &a, &b, &c, 7 + i, 0, 0, 0, 0);
    }
    run("after a stop");
    show();
    return 0;
}
