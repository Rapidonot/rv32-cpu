/* Linker script for the kernel: it follows the firmware's 16 KiB and runs
 * at its physical addresses. __ram_size comes from the command line. */
OUTPUT_ARCH("riscv")
ENTRY(_kernel_entry)
SECTIONS
{
  . = 0x80004000;
  .text   : { *(.text.entry) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) }
  .data   : { *(.data .data.* .sdata .sdata.*) }
  . = ALIGN(4);
  _bss_start = .;
  .bss    : { *(.bss .bss.* .sbss .sbss.* COMMON) }
  . = ALIGN(16);
  _bss_end = .;
  . += 4096;                    /* the stack of kmain and the scheduler */
  _boot_stack_top = .;
  . = ALIGN(4096);
  _kernel_end = .;
  ASSERT(_kernel_end + 0x40000 <= 0x80000000 + __ram_size, "RAM is too small for the kernel")
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
