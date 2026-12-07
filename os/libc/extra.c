/* extra.c - the corners of the C library that existing programs expect to
 * find: time.h on a machine without a clock, the one locale, signal() on a
 * kernel without handlers, system(), temporary files.
 */
#include <locale.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* ---- time ------------------------------------------------------------------- */
time_t time(time_t *t) {
    time_t now = uptime() / CLOCKS_PER_SEC;
    if (t) *t = now;
    return now;
}

clock_t clock(void) { return uptime(); }
double difftime(time_t a, time_t b) { return (double)(a - b); }

/* Days since 1 January 1970 of a date in the Gregorian calendar, and back
 * (the usual arithmetic on eras of 400 years, with the year beginning in
 * March so that the leap day comes last). */
static long days_from_civil(long y, int m, int d) {
    y -= m <= 2;
    long era = (y >= 0 ? y : y - 399) / 400;
    long yoe = y - era * 400;
    long doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    long doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468;
}

static int is_leap(long y) { return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0; }

struct tm *gmtime(const time_t *t) {
    static struct tm tm;
    long days = *t / 86400, rem = *t % 86400;
    if (rem < 0) { rem += 86400; days--; }
    tm.tm_hour = (int)(rem / 3600);
    tm.tm_min = (int)(rem / 60 % 60);
    tm.tm_sec = (int)(rem % 60);
    tm.tm_wday = (int)(((days % 7) + 11) % 7);          /* 1 January 1970 was a Thursday */
    long z = days + 719468;
    long era = (z >= 0 ? z : z - 146096) / 146097;
    long doe = z - era * 146097;
    long yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    long y = yoe + era * 400;
    long doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    long mp = (5 * doy + 2) / 153;
    tm.tm_mday = (int)(doy - (153 * mp + 2) / 5 + 1);
    tm.tm_mon = (int)(mp < 10 ? mp + 2 : mp - 10);
    y += tm.tm_mon <= 1;
    tm.tm_year = (int)(y - 1900);
    tm.tm_yday = (int)(days - days_from_civil(y, 1, 1));
    tm.tm_isdst = 0;
    return &tm;
}

struct tm *localtime(const time_t *t) { return gmtime(t); }

/* Fields out of their ranges are carried over (month 14 is February of
 * the next year, day 0 the last of the month before), and the structure
 * is rewritten in order, as the standard asks. */
time_t mktime(struct tm *tm) {
    long y = tm->tm_year + 1900L + tm->tm_mon / 12;
    int m = tm->tm_mon % 12;
    if (m < 0) { m += 12; y--; }
    long days = days_from_civil(y, m + 1, 1) + tm->tm_mday - 1;
    time_t t = days * 86400 + tm->tm_hour * 3600L + tm->tm_min * 60L + tm->tm_sec;
    *tm = *gmtime(&t);
    return t;
}

/* The week of the year with weeks starting on first (0 Sunday, 1 Monday);
 * days before the first such day are week 0. */
static int week_of(const struct tm *tm, int first) {
    return (tm->tm_yday + 7 - (tm->tm_wday - first + 7) % 7) / 7;
}

/* The ISO 8601 week and the year it belongs to. */
static int iso_week(const struct tm *tm, int *year) {
    int wday = (tm->tm_wday + 6) % 7;                   /* Monday is 0 */
    int week = (tm->tm_yday - wday + 10) / 7;
    *year = tm->tm_year + 1900;
    if (week < 1) {
        (*year)--;
        int dec31 = (wday - tm->tm_yday - 1 + 7 * 60) % 7;     /* weekday of 31 December before */
        week = (dec31 == 3 || (dec31 == 4 && is_leap(*year))) ? 53 : 52;
    } else if (week == 53) {
        int days = is_leap(*year) ? 366 : 365;
        int jan1_next = (wday + days - tm->tm_yday) % 7;       /* weekday of the next 1 January */
        if (jan1_next <= 3) { week = 1; (*year)++; }
    }
    return week;
}

size_t strftime(char *buf, size_t size, const char *fmt, const struct tm *tm) {
    static const char *days[] = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };
    static const char *months[] = { "January", "February", "March", "April", "May", "June", "July", "August",
                                    "September", "October", "November", "December" };
    size_t n = 0;
    char tmp[64];
    for (; *fmt; fmt++) {
        const char *piece = tmp;
        int len = -1, iso_year, hour12 = tm->tm_hour % 12 ? tm->tm_hour % 12 : 12;
        if (*fmt != '%') { tmp[0] = *fmt; len = 1; }
        else {
            if (fmt[1] == 'E' || fmt[1] == 'O') fmt++;          /* the alternative forms are the plain ones */
            switch (*++fmt) {
            case 'a': piece = days[tm->tm_wday % 7]; len = 3; break;
            case 'A': piece = days[tm->tm_wday % 7]; break;
            case 'b': case 'h': piece = months[tm->tm_mon % 12]; len = 3; break;
            case 'B': piece = months[tm->tm_mon % 12]; break;
            case 'c': strftime(tmp, sizeof tmp, "%a %b %e %H:%M:%S %Y", tm); break;
            case 'C': snprintf(tmp, sizeof tmp, "%02d", (tm->tm_year + 1900) / 100); break;
            case 'd': snprintf(tmp, sizeof tmp, "%02d", tm->tm_mday); break;
            case 'D': case 'x': strftime(tmp, sizeof tmp, "%m/%d/%y", tm); break;
            case 'e': snprintf(tmp, sizeof tmp, "%2d", tm->tm_mday); break;
            case 'F': strftime(tmp, sizeof tmp, "%Y-%m-%d", tm); break;
            case 'g': iso_week(tm, &iso_year); snprintf(tmp, sizeof tmp, "%02d", iso_year % 100); break;
            case 'G': iso_week(tm, &iso_year); snprintf(tmp, sizeof tmp, "%d", iso_year); break;
            case 'H': snprintf(tmp, sizeof tmp, "%02d", tm->tm_hour); break;
            case 'I': snprintf(tmp, sizeof tmp, "%02d", hour12); break;
            case 'j': snprintf(tmp, sizeof tmp, "%03d", tm->tm_yday + 1); break;
            case 'm': snprintf(tmp, sizeof tmp, "%02d", tm->tm_mon + 1); break;
            case 'M': snprintf(tmp, sizeof tmp, "%02d", tm->tm_min); break;
            case 'n': piece = "\n"; break;
            case 'p': piece = tm->tm_hour < 12 ? "AM" : "PM"; break;
            case 'r': snprintf(tmp, sizeof tmp, "%02d:%02d:%02d %s", hour12, tm->tm_min, tm->tm_sec, tm->tm_hour < 12 ? "AM" : "PM"); break;
            case 'R': snprintf(tmp, sizeof tmp, "%02d:%02d", tm->tm_hour, tm->tm_min); break;
            case 'S': snprintf(tmp, sizeof tmp, "%02d", tm->tm_sec); break;
            case 't': piece = "\t"; break;
            case 'T': case 'X': snprintf(tmp, sizeof tmp, "%02d:%02d:%02d", tm->tm_hour, tm->tm_min, tm->tm_sec); break;
            case 'u': snprintf(tmp, sizeof tmp, "%d", tm->tm_wday ? tm->tm_wday : 7); break;
            case 'U': snprintf(tmp, sizeof tmp, "%02d", week_of(tm, 0)); break;
            case 'V': snprintf(tmp, sizeof tmp, "%02d", iso_week(tm, &iso_year)); break;
            case 'w': snprintf(tmp, sizeof tmp, "%d", tm->tm_wday); break;
            case 'W': snprintf(tmp, sizeof tmp, "%02d", week_of(tm, 1)); break;
            case 'y': snprintf(tmp, sizeof tmp, "%02d", (tm->tm_year + 1900) % 100); break;
            case 'Y': snprintf(tmp, sizeof tmp, "%d", tm->tm_year + 1900); break;
            case 'z': piece = "+0000"; break;
            case 'Z': piece = "UTC"; break;
            case '%': piece = "%"; break;
            case 0:   fmt--; piece = ""; break;
            default:  tmp[0] = '%'; tmp[1] = *fmt; tmp[2] = 0; break;
            }
        }
        if (len < 0) len = (int)strlen(piece);
        if (n + (size_t)len >= size) return 0;          /* it does not fit: the standard's answer is 0 */
        memcpy(buf + n, piece, (size_t)len);
        n += (size_t)len;
    }
    if (size) buf[n] = 0;
    return n;
}

/* ---- locale ------------------------------------------------------------------ */
struct lconv *localeconv(void) {
    static struct lconv c = { ".", "", "" };
    return &c;
}

char *setlocale(int category, const char *locale) {
    (void)category;
    return !locale || !*locale || !strcmp(locale, "C") || !strcmp(locale, "POSIX") ? "C" : 0;
}

/* ---- signals ----------------------------------------------------------------- */
sighandler_t signal(int sig, sighandler_t handler) {
    if (sig <= 0 || sig >= NSIG) return SIG_ERR;
    unsigned bit = 1u << sig, old = (unsigned)sigign(0);
    if (bit & SIG_IGNORABLE) sigign(handler == SIG_IGN ? old | bit : old & ~bit);
    else sigign(old);
    return old & bit ? SIG_IGN : SIG_DFL;
}

int raise(int sig) { return kill(getpid(), sig); }

/* ---- processes and temporary files ------------------------------------------- */
/* The command through the shell. Returns its exit status, or 128 plus the
 * signal that ended it; with no command, whether there is a shell. */
int system(const char *command) {
    struct stat st;
    if (!command) return stat("/bin/sh", &st) == 0;
    fflush(0);
    int status = 0, pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        char *argv[] = { "sh", "-c", (char *)command, 0 };
        exec("/bin/sh", argv);
        _exit(127);
    }
    if (wait(pid, &status, 0) < 0) return -1;
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
}

char *tmpnam(char *buf) {
    static char own[L_tmpnam];
    static int count;
    if (!buf) buf = own;
    snprintf(buf, L_tmpnam, "/tmp/t%d_%d", getpid(), count++);
    return buf;
}

/* A file without a name: it is removed while it is open, and the
 * filesystem keeps it until it is closed. */
FILE *tmpfile(void) {
    char name[L_tmpnam];
    int fd = open(tmpnam(name), O_RDWR | O_CREAT | O_TRUNC);
    if (fd < 0) return 0;
    unlink(name);
    FILE *f = fdopen(fd, "w+");
    if (!f) close(fd);
    return f;
}
