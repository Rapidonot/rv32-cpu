/* edit.c - a full-screen text editor.
 *
 *   edit [-s ROWSxCOLS] FILE
 *
 * What you type goes into the text. The rest is control keys, and the
 * bottom line of the screen names the important ones:
 *
 *   arrows, Home, End, PgUp, PgDn    move (also ^P ^N ^B ^F, ^A ^E, ^Y ^V)
 *   Enter, Backspace, Delete (^D)    as expected
 *   ^S  save                         ^Q  leave (asks once if not saved)
 *   ^W  find text (Enter alone: the same text again)
 *   ^G  go to a line                 ^K  cut the line    ^U  paste it back
 *   ^L  draw the screen again        ^C  give up a question
 * Any other control key rings the bell.
 *
 * The terminal is assumed to understand the usual escape sequences (cursor
 * position, erase to end of line, reverse video) and to be 24 lines of 80
 * characters unless -s says otherwise: there is no way to ask it.
 *
 * The screen is drawn again after every key, but only the lines that
 * changed are sent: the editor remembers what each line of the screen
 * shows. Saving writes a new file beside the old one and then gives it the
 * old one's name, so that a failure in the middle loses nothing.
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { K_UP = 1000, K_DOWN, K_LEFT, K_RIGHT, K_HOME, K_END, K_PGUP, K_PGDN, K_DEL };
#define CTRL(c) ((c) & 0x1f)
#define TAB 8

struct line { char *s; int len, cap; };

static struct line *lines;
static int   nlines, caplines;
static int   cx, cy;                    /* the cursor: byte cx of line cy */
static int   rowoff, coloff;            /* the first line and column on the screen */
static int   rows = 24, cols = 80;
static int   modified, quit_asked;
static const char *filename;
static char  message[80];
static char  clip[512];
static int   clip_len = -1;             /* -1: nothing was cut yet */
static char  last_find[64];
static int   beep;                      /* a key that means nothing was pressed */

/* ---- output --------------------------------------------------------------- */
static char obuf[8192];
static int  olen;

static void flush(void) {
    for (int done = 0, w; done < olen; done += w)
        if ((w = write(1, obuf + done, (size_t)(olen - done))) <= 0) break;
    olen = 0;
}

static void emit(const char *s, int n) {
    if (olen + n > (int)sizeof obuf) flush();
    memcpy(obuf + olen, s, (size_t)n);
    olen += n;
}

static void emitf(const char *fmt, int a, int b) {
    char tmp[32];
    emit(tmp, snprintf(tmp, sizeof tmp, fmt, a, b));
}

/* ---- the text --------------------------------------------------------------- */
static void die(const char *why) {
    consctl(CONS_SETMODE, 0);
    fprintf(stderr, "\033[2J\033[Hedit: %s\n", why);
    exit(1);
}

static void *must(void *p) {
    if (!p) die("out of memory");
    return p;
}

static void line_room(struct line *l, int n) {
    if (l->len + n + 1 <= l->cap) return;
    l->cap = (l->len + n + 1) * 2;
    l->s = must(realloc(l->s, (size_t)l->cap));
}

static void insert_line(int at, const char *s, int len) {
    if (nlines == caplines) {
        caplines = caplines ? caplines * 2 : 64;
        lines = must(realloc(lines, sizeof *lines * (size_t)caplines));
    }
    memmove(lines + at + 1, lines + at, sizeof *lines * (size_t)(nlines - at));
    nlines++;
    lines[at].cap = len + 16;
    lines[at].s = must(malloc((size_t)lines[at].cap));
    memcpy(lines[at].s, s, (size_t)len);
    lines[at].len = len;
}

static void delete_line(int at) {
    free(lines[at].s);
    memmove(lines + at, lines + at + 1, sizeof *lines * (size_t)(nlines - at - 1));
    nlines--;
}

static void load(void) {
    FILE *f = fopen(filename, "r");
    char *buf = must(malloc(256));
    int len = 0, cap = 256, c;
    while (f && (c = fgetc(f)) != EOF) {
        if (c == '\n') {
            insert_line(nlines, buf, len);
            len = 0;
            continue;
        }
        if (len == cap) buf = must(realloc(buf, (size_t)(cap *= 2)));
        buf[len++] = (char)c;
    }
    if (len || !nlines) insert_line(nlines, buf, len);
    free(buf);
    if (f) fclose(f);
    else snprintf(message, sizeof message, "a new file");
}

static void save(void) {
    char tmp[160];
    snprintf(tmp, sizeof tmp, "%s.tmp", filename);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC), ok = fd >= 0;
    long bytes = 0;
    for (int i = 0; ok && i < nlines; i++) {
        /* A last line that is empty is the newline of the one before. */
        if (i == nlines - 1 && lines[i].len == 0 && nlines > 1) break;
        line_room(&lines[i], 1);
        lines[i].s[lines[i].len] = '\n';
        ok = write(fd, lines[i].s, (size_t)lines[i].len + 1) == lines[i].len + 1;
        bytes += lines[i].len + 1;
    }
    if (fd >= 0) close(fd);
    if (ok) ok = rename(tmp, filename) == 0;
    if (ok) {
        modified = 0;
        snprintf(message, sizeof message, "saved, %ld bytes", bytes);
    } else {
        unlink(tmp);
        snprintf(message, sizeof message, "NOT SAVED: cannot write (disk full?)");
    }
}

/* ---- the screen ------------------------------------------------------------- */
#define MAXROWS 60
#define MAXCOLS 160
static char shown[MAXROWS][MAXCOLS + 1];    /* what each line of the screen shows */
static int  shown_valid;
static int  redrawn;                        /* ^L: say so when the screen has been drawn again */

/* The screen column of byte x of a line. */
static int column(const struct line *l, int x) {
    int col = 0;
    for (int i = 0; i < x && i < l->len; i++)
        col = l->s[i] == '\t' ? (col / TAB + 1) * TAB : col + 1;
    return col;
}

/* What a line looks like from column coloff on, cols wide at most. */
static void render(const struct line *l, char *out) {
    int col = 0, n = 0;
    for (int i = 0; i < l->len && col < coloff + cols; i++) {
        unsigned char c = (unsigned char)l->s[i];
        int w = c == '\t' ? TAB - col % TAB : 1;
        for (; w--; col++)
            if (col >= coloff && col < coloff + cols) out[n++] = c == '\t' ? ' ' : isprint(c) ? (char)c : '?';
    }
    out[n] = 0;
}

static void refresh(void) {
    int text_rows = rows - 1;
    char want[MAXCOLS + 1];
    if (cy < rowoff) rowoff = cy;
    if (cy >= rowoff + text_rows) rowoff = cy - text_rows + 1;
    int cursor_col = column(&lines[cy], cx);
    if (cursor_col < coloff) coloff = cursor_col;
    if (cursor_col >= coloff + cols) coloff = cursor_col - cols + 1;
    if (!shown_valid) {
        emit("\033[2J", 4);
        memset(shown, 0, sizeof shown);
    }
    for (int r = 0; r < text_rows; r++) {
        if (rowoff + r < nlines) render(&lines[rowoff + r], want);
        else strcpy(want, "~");
        if (shown_valid && strcmp(want, shown[r]) == 0) continue;
        if (!shown_valid && !want[0]) continue;
        emitf("\033[%d;1H", r + 1, 0);
        emit(want, (int)strlen(want));
        emit("\033[K", 3);
        strcpy(shown[r], want);
    }
    /* The bottom line: the file, the place, and a message or the keys. */
    char left[MAXCOLS + 64];
    snprintf(left, sizeof left, " %s%s  line %d of %d, column %d  %s", filename, modified ? " (changed)" : "",
             cy + 1, nlines, cursor_col + 1, message[0] ? message : "^S save  ^Q leave  ^W find  ^K cut  ^U paste  ^G line");
    snprintf(want, sizeof want, "%-*.*s", cols, cols, left);
    if (!shown_valid || strcmp(want, shown[rows - 1]) != 0) {
        emitf("\033[%d;1H\033[7m", rows, 0);
        emit(want, (int)strlen(want));
        emit("\033[m", 3);
        strcpy(shown[rows - 1], want);
    }
    shown_valid = 1;
    emitf("\033[%d;%dH", cy - rowoff + 1, cursor_col - coloff + 1);
    if (beep) emit("\a", 1);
    beep = 0;
    flush();
}

/* ---- keys ------------------------------------------------------------------- */
static int next_byte(void) {
    static unsigned char buf[64];
    static int pos, len;
    if (pos == len) {
        len = read(0, buf, sizeof buf);
        pos = 0;
        if (len <= 0) die("the console has gone");
    }
    return buf[pos++];
}

/* A key: a character, or K_... for the keys that send escape sequences.
 * Escape itself is no command here, so after one the rest is waited for. */
static int key(void) {
    int c = next_byte();
    if (c != 033) return c;
    c = next_byte();
    if (c != '[' && c != 'O') return 0;
    c = next_byte();
    if (isdigit(c)) {
        int n = 0;
        for (; isdigit(c); c = next_byte()) n = n * 10 + c - '0';
        while (c != '~' && !isalpha(c)) c = next_byte();
        switch (n) {
        case 1: case 7: return K_HOME;
        case 4: case 8: return K_END;
        case 3: return K_DEL;
        case 5: return K_PGUP;
        case 6: return K_PGDN;
        }
        return 0;
    }
    switch (c) {
    case 'A': return K_UP;
    case 'B': return K_DOWN;
    case 'C': return K_RIGHT;
    case 'D': return K_LEFT;
    case 'H': return K_HOME;
    case 'F': return K_END;
    }
    return 0;
}

/* A question on the bottom line. Returns 0 if it was given up (^C). */
static int ask(const char *question, char *answer, int size) {
    int n = 0;
    answer[0] = 0;
    for (;;) {
        snprintf(message, sizeof message, "%s%s", question, answer);
        refresh();
        int c = key();
        if (c == CTRL('c')) { message[0] = 0; return 0; }
        if (c == '\r' || c == '\n') { message[0] = 0; return 1; }
        if ((c == 0x7f || c == '\b') && n) answer[--n] = 0;
        else if (c >= ' ' && c < 0x7f && n < size - 1) { answer[n++] = (char)c; answer[n] = 0; }
    }
}

/* ---- editing ---------------------------------------------------------------- */
static void insert_char(int c) {
    struct line *l = &lines[cy];
    line_room(l, 1);
    memmove(l->s + cx + 1, l->s + cx, (size_t)(l->len - cx));
    l->s[cx++] = (char)c;
    l->len++;
    modified = 1;
}

static void split_line(void) {
    insert_line(cy + 1, lines[cy].s + cx, lines[cy].len - cx);
    lines[cy].len = cx;
    cy++;
    cx = 0;
    modified = 1;
}

/* Join line at with the one after it. */
static void join_lines(int at) {
    struct line *l = &lines[at], *next = &lines[at + 1];
    line_room(l, next->len);
    memcpy(l->s + l->len, next->s, (size_t)next->len);
    l->len += next->len;
    delete_line(at + 1);
    modified = 1;
}

static void delete_char(void) {                 /* the one under the cursor */
    struct line *l = &lines[cy];
    if (cx < l->len) {
        memmove(l->s + cx, l->s + cx + 1, (size_t)(l->len - cx - 1));
        l->len--;
        modified = 1;
    } else if (cy + 1 < nlines) {
        join_lines(cy);
    }
}

static void find(void) {
    char what[64];
    if (!ask("find: ", what, sizeof what)) return;
    if (what[0]) strcpy(last_find, what);
    if (!last_find[0]) return;
    size_t n = strlen(last_find);
    /* From just after the cursor, around the end of the text, back to it. */
    for (int i = 0; i <= nlines; i++) {
        int y = (cy + i) % nlines;
        struct line *l = &lines[y];
        for (int x = i == 0 ? cx + 1 : 0; x + (int)n <= l->len; x++) {
            if (i == nlines && x > cx) break;
            if (memcmp(l->s + x, last_find, n) == 0) { cy = y; cx = x; return; }
        }
    }
    snprintf(message, sizeof message, "\"%s\" is not in the text", last_find);
}

static void process(int c) {
    struct line *l = &lines[cy];
    int text_rows = rows - 1;
    if (c != CTRL('q')) quit_asked = 0;
    switch (c) {
    case K_UP: case CTRL('p'):    if (cy > 0) cy--; break;
    case K_DOWN: case CTRL('n'):  if (cy + 1 < nlines) cy++; break;
    case K_LEFT: case CTRL('b'):
        if (cx > 0) cx--;
        else if (cy > 0) { cy--; cx = lines[cy].len; }
        break;
    case K_RIGHT: case CTRL('f'):
        if (cx < l->len) cx++;
        else if (cy + 1 < nlines) { cy++; cx = 0; }
        break;
    case K_HOME: case CTRL('a'):  cx = 0; break;
    case K_END: case CTRL('e'):   cx = l->len; break;
    case K_PGUP: case CTRL('y'):
        cy = cy > text_rows ? cy - text_rows : 0;
        rowoff = rowoff > text_rows ? rowoff - text_rows : 0;
        break;
    case K_PGDN: case CTRL('v'):
        cy = cy + text_rows < nlines ? cy + text_rows : nlines - 1;
        if (rowoff + text_rows < nlines) rowoff += text_rows;
        break;
    case '\r': case '\n':         split_line(); break;
    case 0x7f: case '\b':
        if (cx > 0) { cx--; delete_char(); }
        else if (cy > 0) { cy--; cx = lines[cy].len; join_lines(cy); }
        break;
    case K_DEL: case CTRL('d'):   delete_char(); break;
    case CTRL('k'):
        clip_len = l->len < (int)sizeof clip ? l->len : (int)sizeof clip;
        memcpy(clip, l->s, (size_t)clip_len);
        if (nlines > 1) delete_line(cy);
        else l->len = 0;
        if (cy >= nlines) cy = nlines - 1;
        cx = 0;
        modified = 1;
        break;
    case CTRL('u'):
        if (clip_len < 0) { snprintf(message, sizeof message, "nothing was cut"); break; }
        insert_line(cy, clip, clip_len);
        cx = 0;
        modified = 1;
        break;
    case CTRL('w'):               find(); break;
    case CTRL('g'): {
        char num[12];
        if (ask("go to line: ", num, sizeof num) && atoi(num) >= 1)
            cy = atoi(num) <= nlines ? atoi(num) - 1 : nlines - 1;
        cx = 0;
        break;
    }
    case CTRL('s'):               save(); break;
    case CTRL('l'):               shown_valid = 0; redrawn = 1; break;
    case '\t':                    insert_char(c); break;
    default:
        if (c >= ' ' && c < 0x7f) insert_char(c);
        else beep = 1;
        break;
    }
    if (cx > lines[cy].len) cx = lines[cy].len;
}

int main(int argc, char **argv) {
    int i = 1;
    /* The console knows its size: 24 x 80, or what fits the framebuffer. */
    int size = consctl(CONS_SIZE, 0);
    if (size > 0) { rows = size >> 8; cols = size & 255; }
    if (argc > 2 && strcmp(argv[1], "-s") == 0) {
        char *x;
        rows = (int)strtol(argv[2], &x, 10);
        cols = *x == 'x' ? atoi(x + 1) : 0;
        i = 3;
    }
    if (i + 1 != argc || rows < 3 || rows > MAXROWS || cols < 20 || cols > MAXCOLS) {
        fprintf(stderr, "usage: edit [-s ROWSxCOLS] FILE    (3x20 to %dx%d; the console's size if not given)\n", MAXROWS, MAXCOLS);
        return 2;
    }
    filename = argv[i];
    if (!isatty(0) || !isatty(1)) { fprintf(stderr, "edit: needs the console\n"); return 1; }
    struct stat st;
    if (stat(filename, &st) == 0 && st.type != T_FILE) { fprintf(stderr, "edit: %s is not a file\n", filename); return 1; }
    load();
    consctl(CONS_SETMODE, CONS_RAW);
    for (;;) {
        refresh();
        if (redrawn) {
            /* A form feed: nothing to a terminal; to the test benches,
             * "this picture is complete" (docs/SOC.md, "Video"). */
            emit("\f", 1);
            flush();
            redrawn = 0;
        }
        message[0] = 0;
        int c = key();
        if (c == CTRL('q')) {
            if (!modified || quit_asked) break;
            quit_asked = 1;
            beep = 1;
            snprintf(message, sizeof message, "not saved: ^S saves, ^Q again leaves without saving");
            continue;
        }
        process(c);
    }
    emit("\033[2J\033[H", 7);
    flush();
    consctl(CONS_SETMODE, 0);
    return 0;
}
