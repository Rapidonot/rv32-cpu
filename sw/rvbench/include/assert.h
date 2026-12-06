/* assert.h for the vendored benchmarks: a failed assertion ends the program
 * with exit code 99, which the expected output does not allow. */
#ifndef RVBENCH_ASSERT_H
#define RVBENCH_ASSERT_H
void exit(int code) __attribute__((noreturn));
#define assert(x) ((x) ? (void)0 : exit(99))
#endif
