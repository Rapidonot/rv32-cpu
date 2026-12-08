/* lamps_logic.h - the rules of the game `lamps` (os/bin/lamps.c), apart
 * from everything that draws or reads keys, so that the same rules can be
 * compiled for the host (os/tests/lampshost.c).
 *
 * LAMPLIGHTER. A town of streets between walls, at night. You carry a few
 * lamps. A lamp set down lights the street around it: every cell that can
 * be reached from it in at most LAMP_RANGE steps, around corners but not
 * through walls. A level is done when no cell of street is dark.
 *
 * Shades live in the dark. Each time you take a step or set down a lamp,
 * every shade takes one step towards you along the shortest way through
 * dark cells; if you stand in light there is no such way and they wait. A
 * shade cannot enter light, and one that is caught in the light of a new
 * lamp is gone. A shade that reaches you ends the attempt, and the level
 * starts again.
 *
 * Everything is decided by the keys alone: there is no clock and nothing
 * random, so a sequence of keys always gives the same pictures.
 */
#ifndef LAMPS_LOGIC_H
#define LAMPS_LOGIC_H

#define GW 20
#define GH 13
#define LAMP_RANGE 4
#define MAX_SHADES 6
#define NLEVELS 3

/* '#' wall, '.' street, '@' where you start, 'S' a shade, ' ' nothing. */
static const char *const lamp_levels[NLEVELS][GH] = {
    {
        "                    ",
        "  ###############   ",
        "  #@....#.......#   ",
        "  #.###.#.#####.#   ",
        "  #.#.....#...#.#   ",
        "  #.#.###.#.#.#.#   ",
        "  #...#.....#...#   ",
        "  #.###.###.###.#   ",
        "  #.......#....S#   ",
        "  ###############   ",
        "                    ",
        "                    ",
        "                    ",
    },
    {
        "####################",
        "#@.......#.........#",
        "#.######.#.#######.#",
        "#.#....#...#.....#.#",
        "#.#.##.#####.###.#.#",
        "#...#S.......#.#...#",
        "#.#.##.#####.#.###.#",
        "#.#....#...#.....#.#",
        "#.######.#.#####.#.#",
        "#........#.......#S#",
        "####################",
        "                    ",
        "                    ",
    },
    {
        "####################",
        "#S.....#....#.....S#",
        "#.####.#.##.#.####.#",
        "#.#..........#...#.#",
        "#.#.###.##.###.#.#.#",
        "#...#....@.....#...#",
        "#.#.###.##.###.#.#.#",
        "#.#..........#...#.#",
        "#.####.#.##.#.####.#",
        "#......#....#......#",
        "####.####..####.####",
        "#S................S#",
        "####################",
    },
};
static const int lamp_supply[NLEVELS] = { 9, 12, 16 };

enum { L_PLAY, L_CAUGHT, L_CLEAR };
enum { K_NONE, K_UP, K_LEFT, K_RIGHT, K_DOWN, K_LAMP };

struct lamps {
    int  level;                         /* 0 .. NLEVELS - 1 */
    int  state;                         /* L_PLAY, L_CAUGHT, L_CLEAR */
    char wall[GH][GW];                  /* 1 wall, 2 nothing, 0 street */
    char lit[GH][GW], lamp[GH][GW];
    int  px, py;
    int  nshades, sx[MAX_SHADES], sy[MAX_SHADES], alive[MAX_SHADES];
    int  left;                          /* lamps still carried */
    int  dark;                          /* cells of street not lit */
    int  moves, caught;                 /* turns taken in all; times caught */
    short dist[GH][GW];                 /* scratch: steps from somewhere, -1 unreached */
};

static const int lamp_dx[4] = { 0, -1, 1, 0 }, lamp_dy[4] = { -1, 0, 0, 1 };

/* A town from its map: GH rows of GW characters. */
static void lamps_load_map(struct lamps *g, const char *const map[GH], int supply) {
    g->state = L_PLAY;
    g->nshades = 0;
    g->left = supply;
    g->dark = 0;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) {
            char c = map[y][x];
            g->wall[y][x] = c == '#' ? 1 : c == ' ' ? 2 : 0;
            g->lit[y][x] = g->lamp[y][x] = 0;
            if (!g->wall[y][x]) g->dark++;
            if (c == '@') { g->px = x; g->py = y; }
            if (c == 'S' && g->nshades < MAX_SHADES) {
                g->sx[g->nshades] = x; g->sy[g->nshades] = y; g->alive[g->nshades++] = 1;
            }
        }
}

static void lamps_load(struct lamps *g, int level) {
    g->level = level;
    lamps_load_map(g, lamp_levels[level], lamp_supply[level]);
}

static void lamps_start(struct lamps *g) {
    g->moves = g->caught = 0;
    lamps_load(g, 0);
}

/* Steps from (x0, y0) to every cell within `range` steps, through street
 * that is not lit if dark_only. The start itself always counts. */
static void lamps_flood(struct lamps *g, int x0, int y0, int range, int dark_only) {
    static short qx[GW * GH], qy[GW * GH];
    int head = 0, tail = 0;
    for (int y = 0; y < GH; y++)
        for (int x = 0; x < GW; x++) g->dist[y][x] = -1;
    g->dist[y0][x0] = 0;
    qx[tail] = (short)x0; qy[tail++] = (short)y0;
    while (head < tail) {
        int x = qx[head], y = qy[head++];
        if (g->dist[y][x] >= range) continue;
        for (int d = 0; d < 4; d++) {
            int nx = x + lamp_dx[d], ny = y + lamp_dy[d];
            if (nx < 0 || ny < 0 || nx >= GW || ny >= GH) continue;
            if (g->wall[ny][nx] || g->dist[ny][nx] >= 0) continue;
            if (dark_only && g->lit[ny][nx]) continue;
            g->dist[ny][nx] = (short)(g->dist[y][x] + 1);
            qx[tail] = (short)nx; qy[tail++] = (short)ny;
        }
    }
}

static int lamps_shade_at(const struct lamps *g, int x, int y) {
    for (int i = 0; i < g->nshades; i++)
        if (g->alive[i] && g->sx[i] == x && g->sy[i] == y) return i;
    return -1;
}

/* One key. Returns 1 if it was a turn (something happened). */
static int lamps_key(struct lamps *g, int key) {
    if (g->state != L_PLAY) return 0;
    if (key >= K_UP && key <= K_DOWN) {
        int nx = g->px + lamp_dx[key - K_UP], ny = g->py + lamp_dy[key - K_UP];
        if (nx < 0 || ny < 0 || nx >= GW || ny >= GH || g->wall[ny][nx]) return 0;
        g->px = nx; g->py = ny;
        g->moves++;
        if (lamps_shade_at(g, nx, ny) >= 0) { g->state = L_CAUGHT; g->caught++; return 1; }
    } else if (key == K_LAMP) {
        if (!g->left || g->lamp[g->py][g->px]) return 0;
        g->left--;
        g->lamp[g->py][g->px] = 1;
        g->moves++;
        lamps_flood(g, g->px, g->py, LAMP_RANGE, 0);
        for (int y = 0; y < GH; y++)
            for (int x = 0; x < GW; x++)
                if (g->dist[y][x] >= 0 && !g->lit[y][x]) { g->lit[y][x] = 1; g->dark--; }
        for (int i = 0; i < g->nshades; i++)
            if (g->alive[i] && g->lit[g->sy[i]][g->sx[i]]) g->alive[i] = 0;
        if (g->dark == 0) { g->state = L_CLEAR; return 1; }
    } else {
        return 0;
    }
    /* The shades' turn: only if there is a way to you through the dark. */
    if (!g->lit[g->py][g->px]) {
        lamps_flood(g, g->px, g->py, GW * GH, 1);
        for (int i = 0; i < g->nshades; i++) {
            if (!g->alive[i] || g->dist[g->sy[i]][g->sx[i]] <= 0) continue;
            for (int d = 0; d < 4; d++) {
                int nx = g->sx[i] + lamp_dx[d], ny = g->sy[i] + lamp_dy[d];
                if (nx < 0 || ny < 0 || nx >= GW || ny >= GH) continue;
                if (g->dist[ny][nx] < 0 || g->dist[ny][nx] >= g->dist[g->sy[i]][g->sx[i]]) continue;
                if (lamps_shade_at(g, nx, ny) >= 0) continue;
                g->sx[i] = nx; g->sy[i] = ny;
                break;
            }
            if (g->sx[i] == g->px && g->sy[i] == g->py) { g->state = L_CAUGHT; g->caught++; return 1; }
        }
    }
    return 1;
}

#endif
