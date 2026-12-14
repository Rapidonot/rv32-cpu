# SPDX-License-Identifier: BSD-2-Clause
# Built with PLATFORM_DIR pointing here (scripts/linux_build.py); OpenSBI's
# own tree is not changed. Built with LLVM (clang 15 implies Zicsr and
# Zifencei; the elf binutils of Ubuntu cannot link the PIE OpenSBI wants).
platform-objs-y += platform.o
# The number of harts (1, or what `scripts/linux_build.py --harts` gives).
SOC_HARTS ?= 1
platform-cflags-y += -DSOC_HARTS=$(SOC_HARTS)
PLATFORM_RISCV_XLEN = 32
PLATFORM_RISCV_ABI = ilp32
PLATFORM_RISCV_ISA = rv32imac
PLATFORM_RISCV_CODE_MODEL = medany
FW_TEXT_START = 0x80000000
FW_JUMP = n
FW_DYNAMIC = n
FW_PAYLOAD = y
FW_PAYLOAD_OFFSET = 0x400000
FW_PAYLOAD_FDT_OFFSET = 0x1f00000
