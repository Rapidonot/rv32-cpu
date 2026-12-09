/* monitor.c - a small monitor for the board demo (ROADMAP S7).
 *
 * A command line over the UART with a handful of commands and a few small
 * programs, for showing the board to someone. Machine mode, no paging, no
 * operating system: what the board core and SoC have. It echoes what is
 * typed (terminals do not), handles backspace, and survives a bad address
 * given to peek or poke (the access fault is reported, the command ends).
 *
 *   help              the commands
 *   info              the processor (misa, mimpid), the clock, uptime
 *   leds N            the six LEDs, N in hex
 *   buttons           the two buttons
 *   peek ADDR [N]     N words from ADDR (hex)
 *   poke ADDR VALUE   one word (hex)
 *   mandel            the Mandelbrot set in characters, fixed point
 *   primes N          the primes below N (decimal, at most 20000)
 *   life [N]          N generations of a glider gun on a 48 x 14 torus
 *   hanoi N           the moves for N discs (at most 10)
 *   cycles CMD...     run a command and count its clock cycles
 *   exit              end (in simulation the run ends; on the board the
 *                     core idles until reset)
 *
 * The testbench types sw/monitor/uart_in.txt, a line each time it sees the
 * prompt '>', and expected.txt is the whole session.
 */
#include "soc.h"

#define CLOCK_HZ 27000000u      /* the board's oscillator; the SoC's mtime counts clock cycles */

static char line[80];
static volatile int faulted;

/* An access fault in peek or poke: say so, skip the instruction, and let
 * the command see `faulted`. Anything else is a bug: report and stop. */
uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    if (mcause == 5 || mcause == 7 || mcause == 4 || mcause == 6) {
        faulted = 1;
        printf("fault: %s at %08x\n", mcause == 5 || mcause == 4 ? "load" : "store", mtval);
        uint16_t insn = *(volatile uint16_t *)mepc;
        return mepc + ((insn & 3) == 3 ? 4 : 2);
    }
    printf("\n[unexpected trap mcause=%08x mepc=%08x mtval=%08x]\n", mcause, mepc, mtval);
    exit(254);
}

/* Reading a line. The UART holds one received byte, and a byte takes as
 * long to send as to receive, so echoing with putchar (which waits for the
 * transmitter) would let a line that arrives back to back overrun the
 * receiver. The echo goes into a queue instead, sent a byte at a time
 * whenever the transmitter is free, while the receiver is polled. */
#define UART_TX_BUSY 0x80000000u
static char echo_q[256];
static unsigned echo_head, echo_tail;   /* free-running; the queue holds tail - head bytes */

static void echo(char c) {
    if (echo_tail - echo_head < sizeof echo_q) echo_q[echo_tail++ % sizeof echo_q] = c;
}

static void echo_some(void) {
    if (echo_head != echo_tail && !(UART_TXDATA & UART_TX_BUSY))
        UART_TXDATA = (uint8_t)echo_q[echo_head++ % sizeof echo_q];
}

static void read_line(void) {
    int n = 0;
    for (;;) {
        uint32_t v = UART_RXDATA;
        if (v & UART_RX_EMPTY) {
            echo_some();
            continue;
        }
        int c = (int)(v & 0xff);
        if (c == '\r' || c == '\n') {
            echo('\n');
            break;
        }
        if (c == 8 || c == 127) {
            if (n > 0) {
                n--;
                echo('\b');
                echo(' ');
                echo('\b');
            }
            continue;
        }
        if (c >= ' ' && c < 127 && n < (int)sizeof line - 1) {
            line[n++] = (char)c;
            echo((char)c);
        }
    }
    while (echo_head != echo_tail) echo_some();
    line[n] = 0;
}

/* Words of the line, split in place. */
static char *argv_[8];
static int split(char *s) {
    int n = 0;
    while (*s && n < 8) {
        while (*s == ' ') *s++ = 0;
        if (!*s) break;
        argv_[n++] = s;
        while (*s && *s != ' ') s++;
    }
    return n;
}

static int parse(const char *s, int base, uint32_t *v) {
    uint32_t x = 0;
    if (base == 16 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) s += 2;
    if (!*s) return 0;
    for (; *s; s++) {
        int d;
        if (*s >= '0' && *s <= '9') d = *s - '0';
        else if (base == 16 && *s >= 'a' && *s <= 'f') d = *s - 'a' + 10;
        else if (base == 16 && *s >= 'A' && *s <= 'F') d = *s - 'A' + 10;
        else return 0;
        x = x * (uint32_t)base + (uint32_t)d;
    }
    *v = x;
    return 1;
}

static uint64_t now(void) {
    uint32_t hi, lo;
    do {
        hi = MTIME_HI;
        lo = MTIME_LO;
    } while (hi != MTIME_HI);
    return ((uint64_t)hi << 32) | lo;
}

static void cmd_info(void) {
    uint32_t misa = read_csr(misa), up = (uint32_t)(now() / CLOCK_HZ);
    printf("rv32-cpu, machine mode; misa %08x (", misa);
    for (int i = 0; i < 26; i++)
        if (misa & (1u << i)) putchar('a' + i);
    printf(")\nclock %u Hz (assumed), uptime %u s\n", CLOCK_HZ, up);
}

/* The Mandelbrot set, 64 x 24 characters, in fixed point with 16
 * fractional bits and 64-bit products (the M extension's mul and mulh). */
static int32_t fmul(int32_t a, int32_t b) { return (int32_t)(((int64_t)a * b) >> 16); }

static void cmd_mandel(void) {
    static const char shade[] = " .:-=+*#%@";
    for (int y = 0; y < 24; y++) {
        int32_t ci = -78643 + y * 6838;             /* -1.2 .. 1.2 */
        for (int x = 0; x < 64; x++) {
            int32_t cr = -137626 + x * 3072;        /* -2.1 .. 0.9 */
            int32_t zr = 0, zi = 0, i;
            for (i = 0; i < 36; i++) {
                int32_t r2 = fmul(zr, zr), i2 = fmul(zi, zi);
                if (r2 + i2 > 4 << 16) break;
                zi = 2 * fmul(zr, zi) + ci;
                zr = r2 - i2 + cr;
            }
            putchar(i == 36 ? ' ' : shade[1 + i % 9]);
        }
        putchar('\n');
    }
}

static uint32_t sieve[(20000 + 31) / 32];      /* a bit per number: composite */

static void cmd_primes(uint32_t n) {
    int count = 0, col = 0;
    if (n > 20000) n = 20000;
    memset(sieve, 0, sizeof sieve);
    for (uint32_t i = 2; i < n; i++) {
        if (sieve[i / 32] & (1u << (i % 32))) continue;
        count++;
        for (uint32_t j = i * i; j < n; j += i) sieve[j / 32] |= 1u << (j % 32);
        if (n <= 200) {
            printf("%u ", i);
            if (++col == 16) {
                putchar('\n');
                col = 0;
            }
        }
    }
    if (col) putchar('\n');
    printf("%d primes below %u\n", count, n);
}

#define LW 48
#define LH 14
static uint8_t grid[2][LH][LW];

static void cmd_life(uint32_t gens) {
    static const char *gun[] = {          /* Gosper's glider gun, top left */
        "........................O",
        "......................O.O",
        "............OO......OO............OO",
        "...........O...O....OO............OO",
        "OO........O.....O...OO",
        "OO........O...O.OO....O.O",
        "..........O.....O.......O",
        "...........O...O",
        "............OO",
    };
    int cur = 0;
    memset(grid, 0, sizeof grid);
    for (int y = 0; y < 9; y++)
        for (int x = 0; gun[y][x]; x++)
            grid[0][y + 1][x + 1] = gun[y][x] == 'O';
    for (uint32_t g = 0; g < gens; g++) {
        /* The torus's neighbours without division (the board's divider
         * takes 30-odd cycles). */
        for (int y = 0; y < LH; y++) {
            const uint8_t *up = grid[cur][y ? y - 1 : LH - 1], *row = grid[cur][y],
                          *down = grid[cur][y < LH - 1 ? y + 1 : 0];
            for (int x = 0; x < LW; x++) {
                int l = x ? x - 1 : LW - 1, r = x < LW - 1 ? x + 1 : 0;
                int n = up[l] + up[x] + up[r] + row[l] + row[r] + down[l] + down[x] + down[r];
                grid[!cur][y][x] = n == 3 || (n == 2 && row[x]);
            }
        }
        cur = !cur;
    }
    int alive = 0;
    for (int y = 0; y < LH; y++) {
        for (int x = 0; x < LW; x++) {
            putchar(grid[cur][y][x] ? 'O' : '.');
            alive += grid[cur][y][x];
        }
        putchar('\n');
    }
    printf("generation %u, %d alive\n", gens, alive);
}

static int moves;
static void hanoi(int n, char from, char to, char via, int show) {
    if (!n) return;
    hanoi(n - 1, from, via, to, show);
    moves++;
    if (show) printf("%c%c%s", from, to, moves % 16 ? " " : "\n");
    hanoi(n - 1, via, to, from, show);
}

static void run(int argc);

static void cmd_cycles(int argc) {
    if (argc < 2) {
        puts("usage: cycles COMMAND [ARGS]");
        return;
    }
    for (int i = 0; i + 1 < argc; i++) argv_[i] = argv_[i + 1];
    uint32_t c0 = read_csr(mcycle), i0 = read_csr(minstret);
    run(argc - 1);
    uint32_t c = read_csr(mcycle) - c0, n = read_csr(minstret) - i0;
    printf("%u cycles, %u instructions\n", c, n);
}

static void run(int argc) {
    const char *c = argv_[0];
    uint32_t a = 0, b = 1;
    if (!strcmp(c, "help")) {
        puts("help  info  leds N  buttons  peek ADDR [N]  poke ADDR VALUE\n"
             "mandel  primes N  life [N]  hanoi N  cycles CMD...  exit\n"
             "numbers: ADDR, VALUE and leds in hex; the others decimal");
    } else if (!strcmp(c, "info")) {
        cmd_info();
    } else if (!strcmp(c, "leds") && argc == 2 && parse(argv_[1], 16, &a)) {
        GPIO_OUT = a & 0x3f;
        printf("leds %02x\n", a & 0x3f);
    } else if (!strcmp(c, "buttons")) {
        uint32_t v = GPIO_IN;
        printf("buttons %u %u (1: not pressed)\n", v & 1, (v >> 1) & 1);
    } else if (!strcmp(c, "peek") && argc >= 2 && parse(argv_[1], 16, &a) &&
               (argc == 2 || (parse(argv_[2], 10, &b) && b >= 1 && b <= 64))) {
        faulted = 0;
        for (uint32_t i = 0; i < b && !faulted; i++) {
            uint32_t v = *(volatile uint32_t *)((a & ~3u) + 4 * i);
            if (!faulted) printf("%08x: %08x\n", (a & ~3u) + 4 * i, v);
        }
    } else if (!strcmp(c, "poke") && argc == 3 && parse(argv_[1], 16, &a) && parse(argv_[2], 16, &b)) {
        faulted = 0;
        *(volatile uint32_t *)(a & ~3u) = b;
        if (!faulted) printf("%08x <- %08x\n", a & ~3u, b);
    } else if (!strcmp(c, "mandel")) {
        cmd_mandel();
    } else if (!strcmp(c, "primes") && argc == 2 && parse(argv_[1], 10, &a)) {
        cmd_primes(a);
    } else if (!strcmp(c, "life") && (argc == 1 || (argc == 2 && parse(argv_[1], 10, &b)))) {
        cmd_life(argc == 1 ? 30 : b);
    } else if (!strcmp(c, "hanoi") && argc == 2 && parse(argv_[1], 10, &a) && a <= 10) {
        moves = 0;
        hanoi((int)a, 'A', 'C', 'B', a <= 4);
        if (a <= 4 && moves % 16) putchar('\n');
        printf("%d moves\n", moves);
    } else if (!strcmp(c, "cycles")) {
        cmd_cycles(argc);
    } else if (!strcmp(c, "exit")) {
        puts("bye");
        exit(0);
    } else {
        printf("%s: not understood; try help\n", c);
    }
}

int main(void) {
    GPIO_OUT = 0x01;
    puts("\nrv32-cpu monitor. Type help.");
    for (;;) {
        printf("> ");
        read_line();
        int argc = split(line);
        if (argc) run(argc);
    }
}
