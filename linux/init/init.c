/* init.c - a first process for Linux on this SoC, with a small shell.
 *
 * Freestanding: no C library, Linux system calls made directly (ecall with
 * the number in a7, asm-generic numbering as rv32 Linux uses). It stands in
 * for BusyBox until a C library for rv32 Linux can be built here
 * (PROGRESS.md, Blocked). It mounts /proc and /sys, prints a banner, and
 * reads commands at the prompt "$ ":
 *
 *   echo WORDS   ls [DIR]   cat FILE   cd DIR   pwd   mkdir DIR
 *   uname        help       poweroff (also: exit)
 *
 * poweroff asks the kernel to power off, which asks OpenSBI, whose
 * platform for this SoC (linux/opensbi/platform.c) ends the simulation.
 */
typedef unsigned int  u32;
typedef unsigned long ulong;

enum {
	SYS_getcwd = 17, SYS_mkdirat = 34, SYS_mount = 40, SYS_chdir = 49, SYS_openat = 56,
	SYS_close = 57, SYS_getdents64 = 61, SYS_read = 63, SYS_write = 64, SYS_exit = 93,
	SYS_reboot = 142, SYS_uname = 160,
};
#define AT_FDCWD   (-100)
#define O_RDONLY   0
#define O_DIRECTORY 0200000

static long sys(long n, long a, long b, long c, long d, long e)
{
	register long a0 __asm__("a0") = a;
	register long a1 __asm__("a1") = b;
	register long a2 __asm__("a2") = c;
	register long a3 __asm__("a3") = d;
	register long a4 __asm__("a4") = e;
	register long a7 __asm__("a7") = n;
	__asm__ volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a7) : "memory");
	return a0;
}

static ulong len(const char *s) { ulong n = 0; while (s[n]) n++; return n; }
static int eq(const char *a, const char *b) { while (*a && *a == *b) a++, b++; return *a == *b; }
static void out(const char *s) { sys(SYS_write, 1, (long)s, (long)len(s), 0, 0); }
static void outn(const char *s, ulong n) { sys(SYS_write, 1, (long)s, (long)n, 0, 0); }

static void out_num(long v)
{
	char b[12]; int i = 11;
	b[i] = 0;
	if (v < 0) { out("-"); v = -v; }
	do { b[--i] = (char)('0' + v % 10); v /= 10; } while (v);
	out(b + i);
}

static void fail(const char *what, const char *arg, long err)
{
	out(what); out(": "); out(arg); out(": error "); out_num(-err); out("\n");
}

static void cmd_ls(const char *dir)
{
	static char buf[2048];
	long fd = sys(SYS_openat, AT_FDCWD, (long)dir, O_RDONLY | O_DIRECTORY, 0, 0);
	if (fd < 0) { fail("ls", dir, fd); return; }
	for (;;) {
		long n = sys(SYS_getdents64, fd, (long)buf, sizeof buf, 0, 0);
		if (n <= 0) break;
		for (long off = 0; off < n;) {
			/* struct linux_dirent64: ino (8), off (8), reclen (2), type (1), name */
			unsigned short reclen = *(unsigned short *)(buf + off + 16);
			const char *name = buf + off + 19;
			if (name[0] != '.') { out(name); out("\n"); }
			off += reclen;
		}
	}
	sys(SYS_close, fd, 0, 0, 0, 0);
}

static void cmd_cat(const char *path)
{
	static char buf[1024];
	long fd = sys(SYS_openat, AT_FDCWD, (long)path, O_RDONLY, 0, 0);
	if (fd < 0) { fail("cat", path, fd); return; }
	long n;
	while ((n = sys(SYS_read, fd, (long)buf, sizeof buf, 0, 0)) > 0)
		outn(buf, (ulong)n);
	sys(SYS_close, fd, 0, 0, 0, 0);
}

static void cmd_uname(void)
{
	static char u[6 * 65];      /* struct new_utsname: six fields of 65 bytes */
	if (sys(SYS_uname, (long)u, 0, 0, 0, 0) < 0) return;
	out(u); out(" "); out(u + 65); out(" "); out(u + 130); out(" "); out(u + 260); out("\n");
}

static void poweroff(void)
{
	out("init: powering off\n");
	/* LINUX_REBOOT_MAGIC1, MAGIC2, LINUX_REBOOT_CMD_POWER_OFF */
	sys(SYS_reboot, (long)0xfee1dead, 672274793, 0x4321fedc, 0, 0);
	for (;;)
		;
}

void start(void)
{
	static char line[256];
	char *argv[8];

	sys(SYS_mkdirat, AT_FDCWD, (long)"/proc", 0555, 0, 0);
	sys(SYS_mkdirat, AT_FDCWD, (long)"/sys", 0555, 0, 0);
	sys(SYS_mount, (long)"proc", (long)"/proc", (long)"proc", 0, 0);
	sys(SYS_mount, (long)"sysfs", (long)"/sys", (long)"sysfs", 0, 0);
	out("\ninit: Linux is up; this is linux/init/init.c, not BusyBox. Type help.\n");
	for (;;) {
		out("$ ");
		long n = 0, r;
		while (n < (long)sizeof line - 1 && (r = sys(SYS_read, 0, (long)(line + n), 1, 0, 0)) == 1 &&
		       line[n] != '\n')
			n++;
		if (n == 0 && r <= 0)
			poweroff();     /* the console has gone */
		line[n] = 0;
		int argc = 0;
		for (char *p = line; *p && argc < 8;) {
			while (*p == ' ') *p++ = 0;
			if (!*p) break;
			argv[argc++] = p;
			while (*p && *p != ' ') p++;
		}
		if (argc == 0) continue;
		const char *c = argv[0];
		if (eq(c, "echo")) {
			for (int i = 1; i < argc; i++) { out(argv[i]); out(i + 1 < argc ? " " : ""); }
			out("\n");
		} else if (eq(c, "ls")) cmd_ls(argc > 1 ? argv[1] : ".");
		else if (eq(c, "cat") && argc > 1) for (int i = 1; i < argc; i++) cmd_cat(argv[i]);
		else if (eq(c, "cd") && argc > 1) {
			long e = sys(SYS_chdir, (long)argv[1], 0, 0, 0, 0);
			if (e < 0) fail("cd", argv[1], e);
		} else if (eq(c, "pwd")) {
			if (sys(SYS_getcwd, (long)line, sizeof line, 0, 0, 0) > 0) { out(line); out("\n"); }
		} else if (eq(c, "mkdir") && argc > 1) {
			long e = sys(SYS_mkdirat, AT_FDCWD, (long)argv[1], 0755, 0, 0);
			if (e < 0) fail("mkdir", argv[1], e);
		} else if (eq(c, "uname")) cmd_uname();
		else if (eq(c, "poweroff") || eq(c, "exit")) poweroff();
		else if (eq(c, "help")) out("echo ls cat cd pwd mkdir uname poweroff\n");
		else { out(c); out(": not found\n"); }
	}
}

/* The kernel starts a process with sp at argc; nothing else is needed. */
__asm__(".globl _start\n_start:\n  andi sp, sp, -16\n  call start\n1: j 1b\n");
