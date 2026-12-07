/* errno.h - the kernel says only "failed" (-1), so errno is seldom more
 * than EIO; the library sets the few it can tell apart. */
#ifndef _ERRNO_H
#define _ERRNO_H
extern int errno;
#define ENOENT 2
#define EIO    5
#define EBADF  9
#define ENOMEM 12
#define EEXIST 17
#define EINVAL 22
#define ERANGE 34
#define EDOM   33
#endif
