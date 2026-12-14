/* npudemo.c - handwritten-style digits read by a small network, on the
 * processor alone and on the neural engine (roadmap N1, docs/NPU.md).
 *
 * Runs on npu/npu_soc.v (the pipeline core and the engine). The network
 * (net.h, from scripts/npu_train.py): 256 pixels, 32 hidden units with
 * ReLU, 10 outputs; int8 weights and activations, int32 sums. Both ways
 * compute exactly the same integers: the processor in C below, the engine
 * with two MATMUL commands per eight digits. Every output is compared, and
 * the cycles of each way are printed (mcycle). The engine's way includes
 * all its work on the processor: arranging the digits for it, starting
 * the commands, waiting, and reading the answers.
 */
#include "soc.h"
#include "net.h"

#define NPU(i)   REG32(0x20050000 + 4 * (i))
enum { CTRL, CMD, MADDR, LADDR, LEN, ABASE, WBASE, K, OBASE, FLAGS, NT, BBASE, CYCLES, INFO };
enum { LOAD_W = 1, LOAD_A, LOAD_O, STORE_A, STORE_O, MATMUL };
enum { RELU = 1, RAW = 2, BIAS = 4 };

#define T 8                                      /* the engine's grid is T x T */
#define HID_TILES ((NET_HIDDEN + T - 1) / T)
#define OUT_TILES ((NET_OUT + T - 1) / T)

static int32_t cpu_out[NET_IMAGES][NET_OUT];
static int32_t npu_out[NET_IMAGES][NET_OUT];
/* Eight digits arranged for the engine: word k holds pixel k of each. */
static int8_t  batch[NET_IN * T] __attribute__((aligned(4)));
/* What the engine writes back: output column c of digit i at [c][i]. */
static int32_t raw[OUT_TILES * T][T];

static inline uint32_t cycles(void) { return read_csr(mcycle); }

/* The integer network on the processor, as the engine computes it. */
static void cpu_net(const int8_t *x, int32_t *out) {
    int8_t h[NET_HIDDEN];
    for (int c = 0; c < NET_HIDDEN; c++) {
        const int8_t *w = &net_w1[(c / T) * NET_IN * T + c % T];
        int32_t s = net_b1[c];
        for (int k = 0; k < NET_IN; k++)
            s += x[k] * w[k * T];
        if (s < 0) s = 0;
        s = (s + (1 << (NET_SHIFT - 1))) >> NET_SHIFT;
        h[c] = s > 127 ? 127 : s;
    }
    for (int c = 0; c < NET_OUT; c++) {
        const int8_t *w = &net_w2[(c / T) * HID_TILES * T * T + c % T];
        int32_t s = net_b2[c];
        for (int k = 0; k < NET_HIDDEN; k++)
            s += h[k] * w[k * T];
        out[c] = s;
    }
}

static void npu_run(uint32_t cmd) {
    NPU(CMD) = cmd;
    NPU(CTRL) = 1;
    uint32_t st;
    while ((st = NPU(CTRL)) & 1)
        ;
    if (st & 4) {
        printf("engine: error in command %u\n", (unsigned)cmd);
        exit(1);
    }
}

static void npu_dma(uint32_t cmd, const void *mem, uint32_t laddr, uint32_t words) {
    NPU(MADDR) = (uint32_t)mem;
    NPU(LADDR) = laddr;
    NPU(LEN) = words;
    npu_run(cmd);
}

/* Engine memories: W holds both layers' weights, O the biases (words 0..)
 * and the outputs (from word 8), A the digits (words 0..255) and the
 * hidden layer (from word 256). */
#define W2_BASE (HID_TILES * NET_IN)
#define H_BASE  NET_IN
#define B2_BASE HID_TILES
#define OUT_BASE 8

static void npu_setup(void) {
    npu_dma(LOAD_W, net_w1, 0, sizeof net_w1 / 4);
    npu_dma(LOAD_W, net_w2, W2_BASE * T, sizeof net_w2 / 4);
    npu_dma(LOAD_O, net_b1, 0, sizeof net_b1 / 4);
    npu_dma(LOAD_O, net_b2, B2_BASE * T, sizeof net_b2 / 4);
}

static void npu_net(int first) {
    /* Pixel k of digit first+i goes to batch[k*8 + i], four bytes a store. */
    uint32_t *b = (uint32_t *)batch;
    for (int k = 0; k < NET_IN; k++) {
        const int8_t *p = &net_images[first * NET_IN + k];
        b[2 * k]     = (uint8_t)p[0]          | (uint8_t)p[NET_IN] << 8 |
                       (uint8_t)p[2 * NET_IN] << 16 | (uint32_t)(uint8_t)p[3 * NET_IN] << 24;
        b[2 * k + 1] = (uint8_t)p[4 * NET_IN] | (uint8_t)p[5 * NET_IN] << 8 |
                       (uint8_t)p[6 * NET_IN] << 16 | (uint32_t)(uint8_t)p[7 * NET_IN] << 24;
    }
    npu_dma(LOAD_A, batch, 0, sizeof batch / 4);
    NPU(ABASE) = 0; NPU(WBASE) = 0; NPU(K) = NET_IN; NPU(OBASE) = H_BASE;
    NPU(FLAGS) = RELU | BIAS | NET_SHIFT << 8; NPU(NT) = HID_TILES; NPU(BBASE) = 0;
    npu_run(MATMUL);
    NPU(ABASE) = H_BASE; NPU(WBASE) = W2_BASE; NPU(K) = HID_TILES * T; NPU(OBASE) = OUT_BASE;
    NPU(FLAGS) = RAW | BIAS; NPU(NT) = OUT_TILES; NPU(BBASE) = B2_BASE;
    npu_run(MATMUL);
    npu_dma(STORE_O, raw, OUT_BASE * T, sizeof raw / 4);
    for (int i = 0; i < T; i++)
        for (int c = 0; c < NET_OUT; c++)
            npu_out[first + i][c] = raw[c][i];
}

static int argmax(const int32_t *v) {
    int best = 0;
    for (int c = 1; c < NET_OUT; c++)
        if (v[c] > v[best]) best = c;
    return best;
}

int main(void) {
    printf("npudemo: %d digits, a network of %d-%d-%d in int8\n", NET_IMAGES, NET_IN, NET_HIDDEN, NET_OUT);
    uint32_t info = NPU(INFO);
    if ((info & 0xff) != T) {
        printf("the engine's grid is %u, not %d\n", (unsigned)(info & 0xff), T);
        exit(1);
    }

    uint32_t t0 = cycles();
    for (int i = 0; i < NET_IMAGES; i++)
        cpu_net(&net_images[i * NET_IN], cpu_out[i]);
    uint32_t t1 = cycles();
    npu_setup();
    uint32_t t2 = cycles();
    NPU(CYCLES) = 0;
    for (int i = 0; i < NET_IMAGES; i += T)
        npu_net(i);
    uint32_t t3 = cycles();
    uint32_t busy = NPU(CYCLES);

    int differ = 0;
    for (int i = 0; i < NET_IMAGES; i++)
        for (int c = 0; c < NET_OUT; c++)
            if (cpu_out[i][c] != npu_out[i][c]) {
                if (differ < 4)
                    printf("digit %d output %d: cpu %d, engine %d\n", i, c, (int)cpu_out[i][c], (int)npu_out[i][c]);
                differ++;
            }
    if (differ)
        printf("cpu and engine DIFFER in %d outputs\n", differ);
    else
        printf("cpu and engine agree on all %d outputs\n", NET_IMAGES);

    int right = 0;
    printf("read:   ");
    for (int i = 0; i < NET_IMAGES; i++) {
        int p = argmax(npu_out[i]);
        right += p == net_labels[i];
        putchar('0' + p);
    }
    printf("\nlabels: ");
    for (int i = 0; i < NET_IMAGES; i++)
        putchar('0' + net_labels[i]);
    printf("\nright: %d of %d\n", right, NET_IMAGES);
    uint32_t sum = 0;
    for (int i = 0; i < NET_IMAGES; i++)
        for (int c = 0; c < NET_OUT; c++)
            sum = sum * 31 + (uint32_t)npu_out[i][c];
    printf("checksum of the outputs: %08x\n", (unsigned)sum);
    printf("cycles: cpu %u, engine %u (loading the weights %u more; the engine busy %u)\n",
           (unsigned)(t1 - t0), (unsigned)(t3 - t2), (unsigned)(t2 - t1), (unsigned)busy);
    printf("speed-up: %u.%02u\n", (unsigned)((t1 - t0) / (t3 - t2)),
           (unsigned)((t1 - t0) % (t3 - t2) * 100 / (t3 - t2)));
    exit(differ ? 1 : 0);
}
