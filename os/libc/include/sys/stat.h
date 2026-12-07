#ifndef _SYS_STAT_H
#define _SYS_STAT_H
#include <unistd.h>
#define S_ISDIR(t) ((t) == T_DIR)
#define S_ISREG(t) ((t) == T_FILE)
#endif
