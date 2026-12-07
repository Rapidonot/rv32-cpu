/* dirent.h - reading directories. A directory is a file of struct dirent
 * (fs.h); readdir skips the free entries and ends the name with a zero. */
#ifndef _DIRENT_H
#define _DIRENT_H
#include <unistd.h>
typedef struct _DIR DIR;
struct direntry { uint32_t d_ino; char d_name[DIRSIZ + 1]; };
DIR *opendir(const char *path);
struct direntry *readdir(DIR *d);
int  closedir(DIR *d);
#endif
