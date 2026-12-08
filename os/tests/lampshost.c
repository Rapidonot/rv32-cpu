/* lampshost.c - the rules of `lamps` (os/bin/lamps_logic.h) on the host:
 * plays the keys given as arguments (one string per level: h j k l move,
 * x sets a lamp) and prints the board after each level's keys. With
 * --check it must clear every level and prints one line; that is how the
 * solutions typed in os/tests/gfx/lamps_all.txt were found, and `make
 * lamps-host` keeps the levels solvable with the lamps they give.
 *
 *   cc -o lampshost os/tests/lampshost.c && ./lampshost KEYS1 [KEYS2 [KEYS3]]
 */
#include <stdio.h>
#include <string.h>
#include "../bin/lamps_logic.h"

static void show(const struct lamps *g) {
    for (int y = 0; y < GH; y++) {
        for (int x = 0; x < GW; x++) {
            char c = g->wall[y][x] == 1 ? '#' : g->wall[y][x] ? ' ' : g->lit[y][x] ? '.' : ':';
            if (g->lamp[y][x]) c = '*';
            if (lamps_shade_at(g, x, y) >= 0) c = 'S';
            if (x == g->px && y == g->py) c = '@';
            putchar(c);
        }
        putchar('\n');
    }
    printf("level %d: %s, %d lamps left, %d dark, %d moves, caught %d\n", g->level + 1,
           g->state == L_CLEAR ? "CLEAR" : g->state == L_CAUGHT ? "CAUGHT" : "playing",
           g->left, g->dark, g->moves, g->caught);
}

/* --plan X,Y X,Y ...: walk to each place in turn by the shortest way and
 * set a lamp there; set one at once wherever a shade comes within three
 * steps. Prints the keys that did it. A tool for writing solutions. */
static void step(struct lamps *g, int key, char *keys) {
    if (lamps_key(g, key)) keys[strlen(keys)] = " khljx"[key];
}

static int plan(struct lamps *g, int argc, char **argv) {
    static char keys[2000];
    static struct lamps probe;
    for (int a = 0; (argc < 0 || a < argc) && g->state == L_PLAY; a++) {
        int tx = 0, ty = 0;
        if (argc < 0) {
            /* --auto: the place whose lamp would light the most; of equals, the nearest. */
            int best = 0, bestd = 0;
            probe = *g;
            lamps_flood(&probe, g->px, g->py, GW * GH, 0);
            for (int y = 0; y < GH; y++)
                for (int x = 0; x < GW; x++) {
                    if (g->wall[y][x] || g->lamp[y][x]) continue;
                    int gain = 0;
                    lamps_flood(g, x, y, LAMP_RANGE, 0);
                    for (int v = 0; v < GH; v++)
                        for (int u = 0; u < GW; u++) gain += g->dist[v][u] >= 0 && !g->lit[v][u];
                    if (gain > best || (gain == best && gain && probe.dist[y][x] < bestd)) {
                        best = gain; bestd = probe.dist[y][x]; tx = x; ty = y;
                    }
                }
        } else
        if (sscanf(argv[a], "%d,%d", &tx, &ty) != 2 || g->wall[ty][tx]) { printf("bad place %s\n", argv[a]); return 1; }
        for (;;) {
            int danger = 0;
            lamps_flood(g, g->px, g->py, LAMP_RANGE, 0);
            for (int i = 0; i < g->nshades; i++)
                if (g->alive[i] && g->dist[g->sy[i]][g->sx[i]] > 0) danger = 1;
            if (danger) { printf("(a lamp at %d,%d for a shade)\n", g->px, g->py); step(g, K_LAMP, keys); }
            if (g->state != L_PLAY) break;
            if (g->px == tx && g->py == ty) { step(g, K_LAMP, keys); break; }
            probe = *g;
            lamps_flood(&probe, tx, ty, GW * GH, 0);
            int best = 0;
            for (int d = 0; d < 4; d++) {
                int nx = g->px + lamp_dx[d], ny = g->py + lamp_dy[d];
                if (probe.dist[ny][nx] >= 0 && probe.dist[ny][nx] < probe.dist[g->py][g->px]) { best = K_UP + d; break; }
            }
            if (!best) { printf("no way to %d,%d\n", tx, ty); return 1; }
            step(g, best, keys);
            if (g->state != L_PLAY) break;
        }
    }
    show(g);
    printf("keys: %s\n", keys);
    return 0;
}

int main(int argc, char **argv) {
    static struct lamps g;
    int check = argc > 1 && strcmp(argv[1], "--check") == 0, cleared = 0;
    lamps_start(&g);
    if (argc > 2 && (strcmp(argv[1], "--plan") == 0 || strcmp(argv[1], "--auto") == 0)) {
        lamps_load(&g, argv[2][0] - '1');
        g.left = 99;
        return plan(&g, argv[1][2] == 'a' ? -1 : argc - 3, argv + 3);
    }
    for (int a = 1 + check; a < argc && a - 1 - check < NLEVELS; a++) {
        lamps_load(&g, a - 1 - check);
        for (const char *k = argv[a]; *k; k++) {
            int key = *k == 'k' ? K_UP : *k == 'h' ? K_LEFT : *k == 'l' ? K_RIGHT : *k == 'j' ? K_DOWN :
                      *k == 'x' ? K_LAMP : K_NONE;
            int turn = lamps_key(&g, key);
            if (!turn && !check) printf("(key %d '%c' did nothing)\n", (int)(k - argv[a]), *k);
            if (g.state != L_PLAY && k[1] && !check) printf("(keys after the end: %s)\n", k + 1);
        }
        if (!check) show(&g);
        cleared += g.state == L_CLEAR;
    }
    if (check) {
        printf("lamps: %d of %d levels cleared by the given keys, %d moves\n", cleared, NLEVELS, g.moves);
        return cleared != NLEVELS;
    }
    return 0;
}
