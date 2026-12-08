/* lampshost.c - the rules of `lamps` (os/bin/lamps_logic.h) on the host:
 * plays the keys given as arguments (one string per level: h j k l move,
 * x sets a lamp) and prints the board after each level's keys. With
 * --check it must clear every level and prints one line; that is how the
 * solutions typed in os/tests/gfx/lamps_all.txt were found, and `make
 * lamps-host` keeps the levels solvable with the lamps they give. With
 * --rules it checks the rules one by one on small towns made for it.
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

/* --rules: each rule on a town small enough to work out by hand. */
static int rule_failures;
#define RULE(c) do { if (!(c)) { printf("FAIL lampshost.c line %d: %s\n", __LINE__, #c); rule_failures++; } } while (0)

static void town(struct lamps *g, const char *r1, const char *r2, const char *r3, int supply) {
    static char rows[GH][GW + 1];
    const char *map[GH];
    for (int y = 0; y < GH; y++) {
        const char *src = y == 1 ? r1 : y == 2 ? r2 : y == 3 ? r3 : "";
        memset(rows[y], '#', GW);
        memcpy(rows[y], src, strlen(src) < GW ? strlen(src) : GW);
        map[y] = rows[y];
    }
    memset(g, 0, sizeof *g);
    lamps_load_map(g, map, supply);
}

static void keys(struct lamps *g, const char *k) {
    for (; *k; k++)
        lamps_key(g, *k == 'k' ? K_UP : *k == 'h' ? K_LEFT : *k == 'l' ? K_RIGHT : *k == 'j' ? K_DOWN :
                     *k == 'x' ? K_LAMP : K_NONE);
}

static int rules(void) {
    static struct lamps g;
    /* A lamp lights four steps along the street, not five, and not
     * through a wall; the count of dark cells follows. */
    town(&g, "#@.......#", "#.#######", "#........#", 3);
    RULE(g.dark == 17 && g.px == 1 && g.py == 1);
    keys(&g, "x");
    RULE(g.lit[1][1] && g.lit[1][5] && !g.lit[1][6] && g.lit[2][1] && g.lit[3][1] && g.lit[3][3] && !g.lit[3][4]);
    RULE(!g.lit[2][2] && g.dark == 17 - 9 && g.left == 2 && g.moves == 1 && g.state == L_PLAY);
    /* No second lamp where one stands; a wall stops you; neither is a turn. */
    keys(&g, "xkh");
    RULE(g.left == 2 && g.moves == 1 && g.px == 1 && g.py == 1);
    /* Lamps run out, and then the key does nothing. */
    keys(&g, "llllllx" "lx");
    RULE(g.left == 0 && g.lamp[1][7] && g.lamp[1][8] && g.px == 8 && g.moves == 1 + 6 + 1 + 1 + 1);
    keys(&g, "hhx");
    RULE(g.left == 0 && !g.lamp[1][6] && g.px == 6 && g.moves == 12);

    /* All lit is the end of the level, and keys do nothing after it. */
    town(&g, "#@...#", "", "", 2);
    keys(&g, "x");
    RULE(g.state == L_CLEAR && g.dark == 0);
    keys(&g, "l");
    RULE(g.px == 1 && g.moves == 1);

    /* A shade takes one step for each of yours, by the shortest way. */
    town(&g, "#@........S#", "", "", 2);
    keys(&g, "l");
    RULE(g.sx[0] == 9 && g.px == 2 && g.state == L_PLAY);
    keys(&g, "h");
    RULE(g.sx[0] == 8 && g.px == 1);
    /* It steps onto you: caught. (You at 1, it at 8: after three steps
     * towards it you are at 4 and it is at 5; the fourth is its own.) */
    keys(&g, "lll");
    RULE(g.px == 4 && g.sx[0] == 5 && g.state == L_PLAY);
    town(&g, "#@.......S#", "", "", 2);
    keys(&g, "llll");
    RULE(g.state == L_CAUGHT && g.caught == 1 && g.px == 5 && g.sx[0] == 5);

    /* While you stand in light it waits; it cannot enter light; and you
     * can walk onto it, which ends the attempt too. */
    town(&g, "#@....S..#", "", "", 2);
    keys(&g, "x");
    RULE(g.alive[0] && g.sx[0] == 6 && g.lit[1][5] && !g.lit[1][6]);
    keys(&g, "llll");
    RULE(g.px == 5 && g.sx[0] == 6 && g.state == L_PLAY);
    keys(&g, "l");
    RULE(g.state == L_CAUGHT && g.px == 6 && g.caught == 1);

    /* A shade caught in the light of a new lamp is gone; one just outside stays. */
    town(&g, "#S...@....S#", "", "", 2);
    keys(&g, "x");
    RULE(!g.alive[0] && g.alive[1] && g.sx[1] == 10 && g.dark == 1);

    /* Two shades do not share a cell: the one behind waits its turn. */
    town(&g, "#@.....SS#", "", "", 2);
    keys(&g, "l");
    RULE(g.sx[0] == 6 && g.sx[1] == 7);
    town(&g, "#@.....S#", "#......S#", "", 2);
    /* Of two ways equally short the first of up, left, right, down is taken. */
    keys(&g, "l");
    RULE(g.sx[0] == 6 && g.sy[0] == 1 && g.sx[1] == 7 && g.sy[1] == 1);

    printf("lamps: the rules on small towns: %s\n", rule_failures ? "FAILED" : "ok");
    return rule_failures != 0;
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
    if (argc > 1 && strcmp(argv[1], "--rules") == 0) return rules();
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
