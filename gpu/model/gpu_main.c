/* gpu_main.c - runs the GPU's reference model as the testbench runs the RTL
 * (tb/tb_gpu.v), and writes the same report.
 *
 *   gpu_model <mem.hex> <steps.txt> <out.txt> [v2 [words.txt [pokes.txt]]]
 *
 * v2: with the commands of GPU v2 (TRI_VERTS, TRI_PERSP), as gpu/rtl/gpu2.v.
 * words.txt: for every TRI_VERTS or TRI_PERSP of a list that is not stopped,
 * a line "T" and the 26 words of the TRI it is set up as (TRI_PERSP: 29,
 * with q's plane), or "E" where there is
 * nothing to draw; the testbench writes the same from the RTL's set-up.
 *
 * pokes.txt: words written into the memory between lists, as the
 * testbench's +pokes: "<step> <address in hex> <word in hex>", written
 * before that step's list runs.
 *
 * mem.hex: the memory at MEM_BASE, one hex word a line. steps.txt: one line
 * a list, "<address in hex> <stop>"; a nonzero stop means the testbench
 * stops the GPU in the middle of that list, after which nothing is known
 * about the picture, so nothing is reported for it but the fact.
 */
#include <stdio.h>
#include <stdlib.h>
#include "gpu_model.h"

#define MEM_BASE  0x80000000u
#define MEM_WORDS 65536

static uint32_t mem[MEM_WORDS];

static int rd(void *ctx, uint32_t addr, uint32_t *data)
{
    (void)ctx;
    /* The memory is at MEM_BASE and again at 0, as in the testbench. */
    if (addr >= MEM_BASE)
        addr -= MEM_BASE;
    if (addr >= 4 * MEM_WORDS)
        return 1;
    *data = mem[addr / 4];
    return 0;
}

static FILE *words;
static void on_setup(void *ctx, const uint32_t *t, int n)
{
    (void)ctx;
    if (!t) {
        fprintf(words, "E\n");
        return;
    }
    fprintf(words, "T");
    for (int i = 0; i < n; i++)
        fprintf(words, " %08x", t[i]);
    fprintf(words, "\n");
}

int main(int argc, char **argv)
{
    static gpu_model g;
    if (argc < 4 || argc > 7) {
        fprintf(stderr, "usage: gpu_model mem.hex steps.txt out.txt\n");
        return 2;
    }
    FILE *f = fopen(argv[1], "r");
    if (!f) { perror(argv[1]); return 2; }
    for (int i = 0; i < MEM_WORDS && fscanf(f, "%x", &mem[i]) == 1; i++)
        ;
    fclose(f);
    FILE *steps = fopen(argv[2], "r"), *out = fopen(argv[3], "w");
    if (!steps || !out) { perror("steps or out"); return 2; }
    g.read = rd;
    g.v2 = argc >= 5 ? 2 : 0;
    FILE *pokes = argc == 7 ? fopen(argv[6], "r") : NULL;
    unsigned pstep = 0, paddr = 0, pdata = 0;
    int pgot = pokes ? fscanf(pokes, "%u %x %x", &pstep, &paddr, &pdata) : 0;
    if (argc >= 6) {
        words = fopen(argv[5], "w");
        if (!words) { perror(argv[5]); return 2; }
        g.on_setup = on_setup;
    }
    unsigned addr, stop;
    for (int n = 0; ; n++) {
        while (pgot == 3 && pstep == (unsigned)n) {
            mem[(paddr & (4 * MEM_WORDS - 1)) / 4] = pdata;
            pgot = fscanf(pokes, "%u %x %x", &pstep, &paddr, &pdata);
        }
        if (fscanf(steps, "%x %u", &addr, &stop) != 2)
            break;
        if (stop) {
            fprintf(out, "S %d stopped\n", n);
            continue;
        }
        g.list = addr;
        gpu_model_run(&g);
        fprintf(out, "S %d ctrl=%x pc=%08x count=%u\n", n, g.ctrl, g.pc, g.count);
        for (int y = 0; y < GPU_H; y++) {
            for (int x = 0; x < GPU_W; x++)
                fprintf(out, "%x", g.fb[y * GPU_W + x]);
            fprintf(out, "\n");
        }
        for (int y = 0; y < GPU_H; y++) {
            for (int x = 0; x < GPU_W; x++)
                fprintf(out, "%04x", g.zb[y * GPU_W + x]);
            fprintf(out, "\n");
        }
    }
    fclose(out);
    if (words)
        fclose(words);
    return 0;
}
