/* fsstress.c - a workload for the power-loss test, run as the first
 * process: a fixed pseudo-random sequence of appends, large writes,
 * truncations, removals, links, directories and files that are open
 * without a name, under /s.
 *
 * Everything it writes is made of 64-byte records that carry a checksum,
 * and every write() is a whole number of records. Since the filesystem
 * promises that a write of that size happens entirely or not at all, any
 * file found later must consist of whole, valid records, whenever the
 * power went: that is checked first thing at every start (a machine that
 * was cut off is started again with the same disk), and by
 * scripts/os_fs_test.py on the disk image itself.
 */
#include "ulib.h"

#define REC 64
#define NFILES 6

static uint32_t rng = 12345;
static uint32_t rnd(void) { rng = rng * 1664525u + 1013904223u; return rng >> 8; }

static void make_record(uint8_t *r, uint32_t file, uint32_t seq) {
    uint32_t sum = 0;
    r[0] = 'R'; r[1] = (uint8_t)file; r[2] = (uint8_t)seq; r[3] = (uint8_t)(seq >> 8);
    for (int i = 4; i < REC - 1; i++) r[i] = (uint8_t)(seq * 13 + (uint32_t)i * 7 + file);
    for (int i = 0; i < REC - 1; i++) sum += r[i];
    r[REC - 1] = (uint8_t)sum;
}

static int record_ok(const uint8_t *r) {
    uint32_t sum = 0;
    for (int i = 0; i < REC - 1; i++) sum += r[i];
    return r[0] == 'R' && r[REC - 1] == (uint8_t)sum;
}

static void file_name(char *name, uint32_t f) {
    memcpy(name, "/s/f0", 6);
    name[4] = (char)('0' + f);
}

/* Every file under /s: whole valid records only. Returns the bad ones. */
static int check_all(int *files, int *records) {
    static uint8_t buf[REC * 16];
    int bad = 0;
    for (uint32_t f = 0; f < NFILES; f++) {
        for (int alt = 0; alt < 2; alt++) {
            char name[12];
            file_name(name, f);
            if (alt) { name[5] = 'x'; name[6] = 0; }
            int fd = open(name, O_RDONLY), r;
            if (fd < 0) continue;
            (*files)++;
            while ((r = read(fd, buf, sizeof buf)) > 0) {
                if (r % REC) bad++;
                for (int i = 0; i + REC <= r; i += REC) {
                    (*records)++;
                    if (!record_ok(buf + i)) bad++;
                }
            }
            close(fd);
        }
    }
    return bad;
}

int main(void) {
    static uint8_t out[REC * 300];
    int files = 0, records = 0, ops = 0, nameless = -1;
    mkdir("/s");
    int bad = check_all(&files, &records);
    printf("stress: found %d files with %d records, %d bad\n", files, records, bad);
    if (bad) return 1;
    uint32_t seq = 0;
    for (ops = 0; ops < 400; ops++) {
        uint32_t f = rnd() % NFILES, what = rnd() % 22;
        char name[12], other[12];
        file_name(name, f);
        memcpy(other, name, sizeof name);
        other[5] = 'x'; other[6] = 0;
        if (what < 10) {                                /* append one to three records */
            uint32_t n = 1 + rnd() % 3;
            for (uint32_t i = 0; i < n; i++) make_record(out + i * REC, f, seq++);
            int fd = open(name, O_WRONLY | O_CREAT | O_APPEND);
            if (fd >= 0) { write(fd, out, (int)(n * REC)); close(fd); }
        } else if (what < 13) {                         /* one large write: up to 300 records */
            uint32_t n = 20 + rnd() % 280;
            for (uint32_t i = 0; i < n; i++) make_record(out + i * REC, f, seq++);
            int fd = open(name, O_WRONLY | O_CREAT | O_APPEND);
            if (fd >= 0) { write(fd, out, (int)(n * REC)); close(fd); }
        } else if (what < 15) {                         /* empty it */
            int fd = open(name, O_WRONLY | O_TRUNC);
            if (fd >= 0) close(fd);
        } else if (what < 17) {                         /* remove it */
            unlink(name);
        } else if (what < 19) {                         /* give it a second name, or take that away */
            if (link(name, other) != 0) unlink(other);
        } else if (what >= 20) {
            /* A file with no name, kept open over the operations that
             * follow: if the power goes meanwhile, its blocks belong to
             * nobody, and the next start has to give them back. */
            if (nameless >= 0) close(nameless);
            nameless = open("/s/n", O_RDWR | O_CREAT);
            unlink("/s/n");
            uint32_t n = 1 + rnd() % 40;
            for (uint32_t i = 0; i < n; i++) make_record(out + i * REC, 8, seq++);
            if (nameless >= 0) write(nameless, out, (int)(n * REC));
        } else {                                        /* a directory with a file in it, removed again */
            mkdir("/s/d");
            int fd = open("/s/d/t", O_WRONLY | O_CREAT);
            if (fd >= 0) { make_record(out, 9, seq++); write(fd, out, REC); close(fd); }
            unlink("/s/d/t");
            unlink("/s/d");
        }
    }
    if (nameless >= 0) close(nameless);
    files = records = 0;
    bad = check_all(&files, &records);
    printf("stress: %d operations done, %d files with %d records, %d bad\n", ops, files, records, bad);
    return bad != 0;
}
