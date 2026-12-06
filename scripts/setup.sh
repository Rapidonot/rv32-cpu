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
# Also installs yosys if it can ('make synth-stat' needs it, and 'make
# formal' its yosys-abc). Ubuntu 24.04 apt: Yosys 0.33.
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
    have yosys || echo "setup: note: yosys could not be installed; 'make synth-stat' and 'make formal' will not work"
}

# For 'make formal' (scripts/formal.py), which is part of the gate: yosys and
# its yosys-abc (above), and a checkout of YosysHQ/riscv-formal at the commit
# scripts/formal.py names, in build/formal/riscv-formal (nothing in it is
# changed). No SymbiYosys and no SMT solver are needed.
# What was tried on the scheduled cloud machines (2026-12-06) and why it is
# not used: the oss-cad-suite tarball (downloads from GitHub releases are
# refused there, 403); sby and Yices built from source (not permitted
# there); conda-forge (no Yices or Boolector for linux-64); z3 from apt
# with sby from PyPI's yowasp-yosys (works, but one instruction check did
# not finish in ten minutes); the same sby with ABC (fails in sby itself).
# docs/FORMAL.md has more.
formal_tools() {
    local root commit dir
    root="$(cd "$(dirname "$0")/.." && pwd)"
    commit="$(sed -n 's/^COMMIT = "\([0-9a-f]*\)".*/\1/p' "$root/scripts/formal.py")"
    dir="$root/build/formal/riscv-formal"
    if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
        mkdir -p "$root/build/formal"
        [ -d "$dir/.git" ] || git clone -q https://github.com/YosysHQ/riscv-formal "$dir"
        git -C "$dir" fetch -q origin 2>/dev/null
        git -C "$dir" checkout -q "$commit"
    fi
    have yosys-abc    || echo "setup: STILL MISSING: yosys-abc (part of yosys); 'make formal' will fail"
    [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] ||
        echo "setup: STILL MISSING: riscv-formal at $commit in $dir; 'make formal' will fail"
}

if [ -z "$(missing)" ]; then
    optional
    formal_tools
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
formal_tools
echo "setup: all tools present"
