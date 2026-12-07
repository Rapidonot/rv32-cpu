/* file.c - open files and pipes.
 *
 * A file descriptor is an index into the process's table of pointers to
 * struct file; fork and dup share the struct (and so the position, when
 * there are files with positions) by counting references.
 */
#include "kernel.h"

static struct file files[NFILE];

struct file *file_alloc(void) {
    for (struct file *f = files; f < files + NFILE; f++)
        if (f->ref == 0) {
            memset(f, 0, sizeof *f);
            f->ref = 1;
            return f;
        }
    return 0;
}

struct file *file_dup(struct file *f) {
    f->ref++;
    return f;
}

/* ---- pipes ------------------------------------------------------------------ */
/* A pipe is a ring buffer in a page of its own. nread and nwrite count
 * all bytes ever read and written; the buffer is empty when they are
 * equal and full when they are PIPE_SIZE apart. Readers sleep on &nread,
 * writers on &nwrite. */
#define PIPE_SIZE 2048
struct pipe {
    uint32_t nread, nwrite;
    int      readopen, writeopen;
    uint8_t  data[PIPE_SIZE];
};

int pipe_alloc(struct file **rd, struct file **wr) {
    struct pipe *pi = kalloc();
    *rd = file_alloc();
    *wr = *rd ? file_alloc() : 0;
    if (!pi || !*rd || !*wr) {
        if (pi) kfree(pi);
        if (*rd) (*rd)->ref = 0;
        if (*wr) (*wr)->ref = 0;
        return -1;
    }
    pi->readopen = pi->writeopen = 1;
    (*rd)->type = FD_PIPE; (*rd)->readable = 1; (*rd)->pipe = pi;
    (*wr)->type = FD_PIPE; (*wr)->writable = 1; (*wr)->pipe = pi;
    return 0;
}

static void pipe_close(struct pipe *pi, int writable) {
    if (writable) { pi->writeopen = 0; wakeup(&pi->nread); }
    else          { pi->readopen = 0;  wakeup(&pi->nwrite); }
    if (!pi->readopen && !pi->writeopen) kfree(pi);
}

/* Blocks until all n bytes are in the pipe. With no reader left the
 * writer gets SIGPIPE, as on Unix, and the call fails. */
static int pipe_write(struct pipe *pi, uint32_t uva, int n) {
    int done = 0;
    while (done < n) {
        if (!pi->readopen) { proc_kill(cur->pid, SIGPIPE); return -1; }
        if (cur->killed) return -1;
        if (pi->nwrite - pi->nread == PIPE_SIZE) {
            wakeup(&pi->nread);
            sleep_on(&pi->nwrite);
            continue;
        }
        const uint8_t *ka = uva2ka(cur, uva + (uint32_t)done, 0);
        if (!ka) break;
        pi->data[pi->nwrite++ % PIPE_SIZE] = *ka;
        done++;
    }
    wakeup(&pi->nread);
    return done ? done : (n ? -1 : 0);
}

/* Blocks until there is something to read, then returns what there is, at
 * most n bytes; 0 when the pipe is empty and no writer is left. */
static int pipe_read(struct pipe *pi, uint32_t uva, int n) {
    while (pi->nread == pi->nwrite && pi->writeopen) {
        if (cur->killed) return -1;
        sleep_on(&pi->nread);
    }
    int done = 0;
    while (done < n && pi->nread != pi->nwrite) {
        uint8_t *ka = uva2ka(cur, uva + (uint32_t)done, 1);
        if (!ka) break;
        *ka = pi->data[pi->nread++ % PIPE_SIZE];
        done++;
    }
    wakeup(&pi->nwrite);
    return (done || !n || pi->nread == pi->nwrite) ? done : -1;
}

/* ---- files -------------------------------------------------------------------- */
void file_close(struct file *f) {
    if (f->ref < 1) panic("file_close");
    if (--f->ref) return;
    if (f->type == FD_PIPE) pipe_close(f->pipe, f->writable);
    f->type = FD_NONE;
}

int file_read(struct file *f, uint32_t uva, int n) {
    if (!f->readable || n < 0) return -1;
    if (n == 0) return 0;
    if (f->type == FD_PIPE) return pipe_read(f->pipe, uva, n);
    if (f->type == FD_CONSOLE) return console_read(uva, n);
    return -1;
}

int file_write(struct file *f, uint32_t uva, int n) {
    if (!f->writable || n < 0) return -1;
    if (n == 0) return 0;
    if (f->type == FD_PIPE) return pipe_write(f->pipe, uva, n);
    if (f->type == FD_CONSOLE) return console_write(uva, n);
    return -1;
}
