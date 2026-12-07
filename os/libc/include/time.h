/* time.h - the machine has no clock that knows the date: the only time
 * there is counts from when it was switched on (uptime(), in ticks of
 * 100,000 clock cycles, taken as 270 to the second, which is the board's
 * 27 MHz). time() is that many seconds after 1 January 1970, and there is
 * one time zone, UTC. */
#ifndef _TIME_H
#define _TIME_H
#include <stddef.h>
typedef long time_t;
typedef long clock_t;
#define CLOCKS_PER_SEC 270
struct tm { int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst; };
time_t time(time_t *t);
clock_t clock(void);
double difftime(time_t a, time_t b);
time_t mktime(struct tm *tm);
struct tm *gmtime(const time_t *t);
struct tm *localtime(const time_t *t);
size_t strftime(char *buf, size_t size, const char *fmt, const struct tm *tm);
#endif
