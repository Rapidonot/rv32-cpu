/* Linker script for user programs. Three segments, each on pages of its
 * own, so that the kernel can give them different permissions: code
 * (read, execute), constants (read), data (read, write). */
OUTPUT_ARCH("riscv")
ENTRY(_start)
PHDRS
{
  text   PT_LOAD FLAGS(5);
  rodata PT_LOAD FLAGS(4);
  data   PT_LOAD FLAGS(6);
}
SECTIONS
{
  . = 0x00010000;
  .text   : { *(.text.start) *(.text .text.*) } :text
  . = ALIGN(4096);
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) } :rodata
  . = ALIGN(4096);
  .data   : { *(.data .data.* .sdata .sdata.*) } :data
  .bss    : { *(.bss .bss.* .sbss .sbss.* COMMON) } :data
  _end = .;
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
