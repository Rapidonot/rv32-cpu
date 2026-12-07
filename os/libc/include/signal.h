/* signal.h - the kernel has no signal handlers. signal() can make a
 * process refuse SIGINT and SIGTERM (SIG_IGN) or take them again
 * (SIG_DFL); a handler is accepted and never called. */
#ifndef _SIGNAL_H
#define _SIGNAL_H
#include <unistd.h>
typedef int sig_atomic_t;
typedef void (*sighandler_t)(int);
#define SIG_DFL ((sighandler_t)0)
#define SIG_IGN ((sighandler_t)1)
#define SIG_ERR ((sighandler_t)-1)
sighandler_t signal(int sig, sighandler_t handler);
int raise(int sig);
#endif
