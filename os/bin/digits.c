/* digits.c - the neural engine at work (roadmap X14, docs/NPU.md).
 *
 * The 64 held-out digits of the engine's demo (sw/npudemo/net.h, written
 * by scripts/npu_train.py) are read by its network of 256-32-10 twice:
 * by the engine, eight digits to a list of four commands given to the
 * kernel (the system call npu), and by this program's own arithmetic. The
 * two must agree in every output.
 *
 *   digits        the digits as read, the labels, how many are right
 *   digits -c     the same without the processor's own pass
 *   digits -d PICTURE
 *                 one digit from outside (ROADMAP W3, part 3: the web page's
 *                 drawing box): PICTURE is its 256 pixels row by row,
 *                 four bits each (0 nothing, 15 full ink), written six
 *                 bits to a character of 0-9 a-z A-Z + - (171 characters:
 *                 the console takes a line of at most 256). Prints the
 *                 picture, what the engine reads in it and its second
 *                 guess, and whether the processor's arithmetic agrees.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "net.h"

#define T 8                                     /* the engine's grid is T x T */
#define HID_TILES ((NET_HIDDEN + T - 1) / T)
#define OUT_TILES ((NET_OUT + T - 1) / T)
/* Where things are in the engine's memories: W holds both layers'
 * weights, O the biases (words 0..) and the outputs (from word 8), A the
 * digits (words 0..255) and the hidden layer (from word 256). */
#define W2_BASE  (HID_TILES * NET_IN)
#define H_BASE   NET_IN
#define B2_BASE  HID_TILES
#define OUT_BASE 8

static int32_t cpu_out[NET_IMAGES][NET_OUT];
static int32_t npu_out[NET_IMAGES][NET_OUT];
static int8_t  batch[NET_IN * T];               /* word k holds pixel k of eight digits */
static int32_t raw[OUT_TILES * T][T];           /* output c of digit i at [c][i] */

/* The network on the processor, as the engine computes it. */
static void cpu_net(const int8_t *x, int32_t *out) {
    int8_t h[NET_HIDDEN];
    for (int c = 0; c < NET_HIDDEN; c++) {
        const int8_t *w = &net_w1[(c / T) * NET_IN * T + c % T];
        int32_t s = net_b1[c];
        for (int k = 0; k < NET_IN; k++)
            s += x[k] * w[k * T];
        if (s < 0) s = 0;
        s = (s + (1 << (NET_SHIFT - 1))) >> NET_SHIFT;
        h[c] = (int8_t)(s > 127 ? 127 : s);
    }
    for (int c = 0; c < NET_OUT; c++) {
        const int8_t *w = &net_w2[(c / T) * HID_TILES * T * T + c % T];
        int32_t s = net_b2[c];
        for (int k = 0; k < NET_HIDDEN; k++)
            s += h[k] * w[k * T];
        out[c] = s;
    }
}

static int setup(void) {
    struct npu_cmd c[4];
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_LOAD_W; c[0].addr = (uint32_t)net_w1; c[0].len = sizeof net_w1 / 4;
    c[1].cmd = NPU_LOAD_W; c[1].addr = (uint32_t)net_w2; c[1].len = sizeof net_w2 / 4; c[1].laddr = W2_BASE * T;
    c[2].cmd = NPU_LOAD_O; c[2].addr = (uint32_t)net_b1; c[2].len = sizeof net_b1 / 4;
    c[3].cmd = NPU_LOAD_O; c[3].addr = (uint32_t)net_b2; c[3].len = sizeof net_b2 / 4; c[3].laddr = B2_BASE * T;
    return npu(c, 4);
}

/* Eight digits from the given one on: both layers and the answers back,
 * in one list, so that no other program's use of the engine comes
 * between them. */
static int npu_net(const int8_t *images, int32_t (*out)[NET_OUT]) {
    struct npu_cmd c[4];
    for (int k = 0; k < NET_IN; k++)
        for (int i = 0; i < T; i++)
            batch[k * T + i] = images[i * NET_IN + k];
    memset(c, 0, sizeof c);
    c[0].cmd = NPU_LOAD_A; c[0].addr = (uint32_t)batch; c[0].len = sizeof batch / 4;
    c[1].cmd = NPU_MATMUL; c[1].k = NET_IN; c[1].obase = H_BASE; c[1].nt = HID_TILES;
    c[1].flags = NPU_RELU | NPU_BIAS | NPU_SHIFT(NET_SHIFT);
    c[2].cmd = NPU_MATMUL; c[2].abase = H_BASE; c[2].wbase = W2_BASE; c[2].k = HID_TILES * T;
    c[2].obase = OUT_BASE; c[2].nt = OUT_TILES; c[2].bbase = B2_BASE; c[2].flags = NPU_RAW | NPU_BIAS;
    c[3].cmd = NPU_STORE_O; c[3].addr = (uint32_t)raw; c[3].len = sizeof raw / 4; c[3].laddr = OUT_BASE * T;
    if (npu(c, 4) != 4) return -1;
    for (int i = 0; i < T; i++)
        for (int o = 0; o < NET_OUT; o++)
            out[i][o] = raw[o][i];
    return 0;
}

static int argmax(const int32_t *v) {
    int best = 0;
    for (int c = 1; c < NET_OUT; c++)
        if (v[c] > v[best]) best = c;
    return best;
}

/* digits -d: one picture given on the command line. It goes to the engine
 * as the first of eight (the other seven empty), through the same list of
 * commands as the demo's digits. */
#define PIC_CHARS ((NET_IN * 4 + 5) / 6)
static int one(const char *text) {
    static int8_t x[T * NET_IN];
    static int32_t out[T][NET_OUT], cpu[NET_OUT];
    static const char digits64[] = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+-";
    uint8_t six[PIC_CHARS];
    if (strlen(text) != PIC_CHARS) {
        printf("digits: -d needs %d characters (%d given)\n", PIC_CHARS, (int)strlen(text));
        return 2;
    }
    for (int i = 0; i < PIC_CHARS; i++) {
        const char *at = strchr(digits64, text[i]);
        if (!at) {
            printf("digits: -d: '%c' is not one of 0-9 a-z A-Z + -\n", text[i]);
            return 2;
        }
        six[i] = (uint8_t)(at - digits64);
    }
    for (int k = 0; k < NET_IN; k++) {          /* pixel k is bits 4k to 4k+3, the first bit the highest */
        int v = 0;
        for (int n = 4 * k; n < 4 * k + 4; n++)
            v = v << 1 | (six[n / 6] >> (5 - n % 6) & 1);
        x[k] = (int8_t)(v * 8);                 /* 0..120 of the network's 0..127 */
    }
    for (int r = 0; r < 16; r++) {
        printf("  |");
        for (int k = 0; k < 16; k++) {
            int v = x[r * 16 + k] / 8;
            putchar(v == 0 ? ' ' : v < 5 ? '.' : v < 10 ? '+' : '#');
        }
        printf("|\n");
    }
    if (setup() != 4) {
        printf("digits: no neural engine\n");
        return 1;
    }
    if (npu_net(x, out) < 0) {
        printf("digits: the engine failed\n");
        return 1;
    }
    int best = argmax(out[0]), second = best == 0 ? 1 : 0, differ = 0;
    for (int c = 0; c < NET_OUT; c++)
        if (c != best && out[0][c] > out[0][second]) second = c;
    cpu_net(x, cpu);
    for (int c = 0; c < NET_OUT; c++)
        differ += cpu[c] != out[0][c];
    printf("the engine reads: %d (second guess: %d)\n", best, second);
    if (differ)
        printf("the engine and the processor DIFFER in %d outputs\n", differ);
    else
        printf("the engine and the processor agree on all %d outputs\n", NET_OUT);
    return differ != 0;
}

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "-d") == 0) {
        if (argc != 3) {
            printf("usage: digits [-c | -d PICTURE]\n");
            return 2;
        }
        return one(argv[2]);
    }
    int check = !(argc > 1 && strcmp(argv[1], "-c") == 0);
    if (setup() != 4) {
        printf("digits: no neural engine\n");
        return 1;
    }
    for (int i = 0; i < NET_IMAGES; i += T)
        if (npu_net(&net_images[i * NET_IN], &npu_out[i]) < 0) {
            printf("digits: the engine failed\n");
            return 1;
        }
    int right = 0, differ = 0;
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
    if (check) {
        for (int i = 0; i < NET_IMAGES; i++) {
            cpu_net(&net_images[i * NET_IN], cpu_out[i]);
            for (int c = 0; c < NET_OUT; c++)
                differ += cpu_out[i][c] != npu_out[i][c];
        }
        if (differ)
            printf("the engine and the processor DIFFER in %d outputs\n", differ);
        else
            printf("the engine and the processor agree on all %d outputs\n", NET_IMAGES * NET_OUT);
    }
    return differ != 0;
}
