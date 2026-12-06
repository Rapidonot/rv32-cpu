/* soc.h - the SoC's devices (docs/SOC.md) and the small C library in libc.c. */
#ifndef SOC_H
#define SOC_H

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

#define REG32(addr)   (*(volatile uint32_t *)(addr))

#define MSIP          REG32(0x02000000)     /* bit 0: software interrupt request */
#define MTIMECMP_LO   REG32(0x02004000)
#define MTIMECMP_HI   REG32(0x02004004)
#define MTIME_LO      REG32(0x0200bff8)
#define MTIME_HI      REG32(0x0200bffc)

#define UART_TXDATA   REG32(0x10000000)     /* write: send a byte; read: bit 31 = busy */
#define UART_RXDATA   REG32(0x10000004)     /* read: bit 31 = empty, bit 30 = overrun, 7:0 = byte */
#define UART_DIV      REG32(0x10000008)     /* clock cycles per bit, minus one */
#define UART_CTRL     REG32(0x1000000c)     /* bit 0: interrupt while a received byte waits */
#define UART_RX_EMPTY   0x80000000u
#define UART_RX_OVERRUN 0x40000000u

#define GPIO_OUT      REG32(0x10010000)     /* six LEDs */
#define GPIO_IN       REG32(0x10010004)     /* two buttons */

#define MIE_MSIE      0x008u
#define MIE_MTIE      0x080u
#define MIE_MEIE      0x800u
#define MSTATUS_MIE   0x008u

#define read_csr(name)        ({ uint32_t v_; __asm__ volatile("csrr %0, " #name : "=r"(v_)); v_; })
#define write_csr(name, v)    __asm__ volatile("csrw " #name ", %0" : : "r"((uint32_t)(v)))
#define set_csr(name, bits)   __asm__ volatile("csrs " #name ", %0" : : "r"((uint32_t)(bits)))
#define clear_csr(name, bits) __asm__ volatile("csrc " #name ", %0" : : "r"((uint32_t)(bits)))

int   putchar(int c);
int   puts(const char *s);
int   printf(const char *fmt, ...);
int   vprintf(const char *fmt, va_list ap);
void *memcpy(void *dst, const void *src, size_t n);
void *memset(void *dst, int c, size_t n);
size_t strlen(const char *s);
int   strcmp(const char *a, const char *b);
char *strcpy(char *dst, const char *src);
void  exit(int code) __attribute__((noreturn));

/* Called by crt0 for every trap; returns the pc to resume at. */
uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval);

#endif
