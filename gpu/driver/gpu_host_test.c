/* gpu_host_test.c - gpu_cmd.h on the host, for scripts/gpu_test.py.
 *
 * Reads one command a line and prints the words gpu_cmd.h builds for it,
 * one line of hex words each (an empty line for a command that builds
 * nothing). The script compares them with what its own Python builds.
 *
 *   F flags x0 y0 x1 y1 colour depth
 *   C sx sy dx dy w h key
 *   B addr dx dy w h key
 *   T flags colour key tex lw lh  then six numbers for each of three corners
 */
#include <stdio.h>
#include "gpu_cmd.h"

int main(void)
{
    char kind;
    while (scanf(" %c", &kind) == 1) {
        uint32_t w[GPU_TRI_WORDS];
        gpu_list l = {w, 0, GPU_TRI_WORDS};
        long long a[24];
        int n = kind == 'T' ? 24 : kind == 'B' ? 6 : 7;
        for (int i = 0; i < n; i++)
            if (scanf("%lld", &a[i]) != 1)
                return 2;
        if (kind == 'F') {
            gpu_fill(&l, a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
        } else if (kind == 'C') {
            gpu_copy(&l, a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
        } else if (kind == 'B') {
            gpu_blit(&l, a[0], a[1], a[2], a[3], a[4], a[5]);
        } else if (kind == 'T') {
            gpu_vertex v[3];
            for (int i = 0; i < 3; i++) {
                const long long *c = a + 6 + 6 * i;
                v[i] = (gpu_vertex){c[0], c[1], c[2], c[3], c[4], c[5]};
            }
            gpu_tri(&l, a[0], &v[0], &v[1], &v[2], a[1], a[2], a[3], a[4], a[5]);
        } else {
            return 2;
        }
        for (unsigned i = 0; i < l.n; i++)
            printf("%08x%s", (unsigned)w[i], i + 1 < l.n ? " " : "");
        printf("\n");
    }
    return 0;
}
