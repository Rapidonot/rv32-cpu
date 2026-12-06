/* Linker script for programs on the SoC. RAM starts at 0x80000000, where the
 * core starts executing; its size comes from the command line
 * (--defsym=__ram_size=<bytes>) so that it always matches the hardware the
 * program is built for. The stack grows down from the end of RAM. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

SECTIONS
{
  . = 0x80000000;
  .text   : { *(.text.init) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) }
  .data   : { *(.data .data.* .sdata .sdata.*) }
  . = ALIGN(4);
  _bss_start = .;
  .bss    : { *(.bss .bss.* .sbss .sbss.* COMMON) }
  . = ALIGN(4);
  _bss_end = .;
  _end = .;
  _stack_top = 0x80000000 + __ram_size;
  ASSERT(_end + 1024 <= _stack_top, "program does not leave 1 KiB of RAM for the stack")
}
