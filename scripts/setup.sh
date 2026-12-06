#!/usr/bin/env bash
# Install the tools this project needs. Safe to run repeatedly.
# Needs: verilator, iverilog, a RISC-V bare-metal gcc, make, python3.
#
# What has worked:
#   Ubuntu 24.04 (the scheduled cloud runs), plain apt: Verilator 5.020,
#     Icarus Verilog 12.0, riscv64-unknown-elf-gcc 13.2.0. About 10 seconds.
#     No fallback from CLAUDE.md was needed.
#   macOS with Homebrew (the owner's machine): Verilator 5.054, Icarus 13.0.
#
# Also installs yosys if it can ('make synth-stat' needs it; the gate does
# not, so a failure there is only reported). Ubuntu 24.04 apt: Yosys 0.33.
set -u

have() { command -v "$1" >/dev/null 2>&1; }
have_rvgcc() {
    for p in riscv64-unknown-elf- riscv64-elf- riscv32-unknown-elf- riscv32-elf- riscv-none-elf-; do
        have "${p}gcc" && return 0
    done
    [ -n "${RISCV_PREFIX:-}" ] && have "${RISCV_PREFIX}gcc"
}
missing() {
    local m=""
    have verilator || m="$m verilator"
    have iverilog  || m="$m iverilog"
    have make      || m="$m make"
    have python3   || m="$m python3"
    have_rvgcc     || m="$m riscv-gcc"
    echo "$m"
}

optional() {
    have yosys && return 0
    if have apt-get; then
        local sudo=""
        [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
        $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq yosys >/dev/null 2>&1
    elif have brew; then
        brew install yosys >/dev/null 2>&1
    fi
    have yosys || echo "setup: note: yosys could not be installed; 'make synth-stat' will not work"
}

if [ -z "$(missing)" ]; then
    optional
    echo "setup: all tools present"
    exit 0
fi
echo "setup: missing:$(missing)"

if have apt-get; then
    SUDO=""
    [ "$(id -u)" -ne 0 ] && have sudo && SUDO="sudo"
    $SUDO apt-get update -qq
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
        verilator iverilog make python3 g++ \
        gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
elif have brew; then
    brew install verilator icarus-verilog riscv64-elf-binutils riscv64-elf-gcc
fi

if [ -n "$(missing)" ]; then
    echo "setup: STILL MISSING:$(missing)"
    echo "setup: see 'Tooling fallbacks' in CLAUDE.md"
    exit 1
fi
optional
echo "setup: all tools present"
