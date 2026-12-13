/* Linker script for the machine-mode firmware: the first 16 KiB of RAM.
 * The kernel is a separate program that starts right after it. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS
{
  . = 0x80000000;
  .text   : { *(.text.init) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) }
  .data   : { *(.data .data.* .sdata .sdata.*) }
  . = ALIGN(4);
  _fw_bss_start = .;
  .bss    : { *(.bss .bss.* .sbss .sbss.* COMMON) }
  . = ALIGN(16);
  _fw_bss_end = .;
  . += 1024 * 8;                /* a stack of 1 KiB for each of up to 8 harts */
  _fw_stack_top = .;
  _fw_end = 0x80004000;
  _kernel_entry = 0x80004000;
  ASSERT(_fw_stack_top <= _fw_end, "the firmware does not fit in 16 KiB")
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
