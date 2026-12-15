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
# And the Gowin flow for the board from PyPI (fpga_tools below).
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

# For 'make synth' and 'make board-gate' (the Tang Nano 9K bitstream, part of
# the gate): yosys, nextpnr for Gowin and Apicula's gowin_pack, from PyPI
# into build/fpga-venv. The YoWASP packages are WebAssembly builds of the
# current releases and run anywhere Python does; about 30 seconds.
# What was tried on the scheduled cloud machines (2026-12-07) and why it is
# not used: apt's nextpnr-gowin 0.6 with python3-apycula 0.10 (too old: no
# block RAM, and yosys 0.33's 'synth_gowin -json' quietly turns the RAM into
# LUTs for it); the oss-cad-suite tarball (GitHub release downloads are
# refused there). Versions that worked: yowasp-yosys 0.71,
# yowasp-nextpnr-himbaechel-gowin 0.11.1, Apycula 0.32 (the one that nextpnr
# package asks for; the two must match).
fpga_tools() {
    local root venv
    root="$(cd "$(dirname "$0")/.." && pwd)"
    venv="$root/build/fpga-venv"
    if [ ! -x "$venv/bin/yowasp-yosys" ] || [ ! -x "$venv/bin/yowasp-nextpnr-himbaechel-gowin" ] ||
       [ ! -x "$venv/bin/gowin_pack" ]; then
        if ! python3 -m venv "$venv" >/dev/null 2>&1; then
            # Debian and Ubuntu keep venv in a package of its own.
            if have apt-get; then
                local sudo=""
                [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
                $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-venv >/dev/null 2>&1
            fi
            python3 -m venv "$venv" >/dev/null 2>&1
        fi
        "$venv/bin/pip" install -q yowasp-yosys yowasp-nextpnr-himbaechel-gowin apycula >/dev/null 2>&1
    fi
    { [ -x "$venv/bin/yowasp-yosys" ] && [ -x "$venv/bin/yowasp-nextpnr-himbaechel-gowin" ] &&
      [ -x "$venv/bin/gowin_pack" ]; } ||
        echo "setup: STILL MISSING: the Gowin tools in $venv; 'make synth' and 'make board-gate' will fail"
}

# For 'make web' and 'make web-test' (the reference model in a web page,
# ROADMAP S6; web-test is part of the gate): Emscripten's emcc, and for the
# test Node.js with Playwright and its Chromium. Ubuntu 24.04 apt: Emscripten
# 3.1.6, about a minute (2026-12-09, backup run). Node and Playwright come
# with the scheduled cloud machines (require('playwright') works there from
# any directory); elsewhere: npm install -g playwright && npx playwright
# install chromium.
web_tools() {
    if ! have emcc; then
        if have apt-get; then
            local sudo=""
            [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
            $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq emscripten >/dev/null 2>&1
        elif have brew; then
            brew install emscripten >/dev/null 2>&1
        fi
    fi
    have emcc || echo "setup: STILL MISSING: emcc (Emscripten); 'make web' and 'make web-test' will fail"
    { have node && node -e "require('playwright')" >/dev/null 2>&1; } ||
        echo "setup: STILL MISSING: node with playwright; 'make web-test' will fail"
}

# For 'make linux' and 'make linux-boot' (ROADMAP L1): LLVM 15 (clang, lld;
# OpenSBI wants a position-independent link that Ubuntu's riscv64 elf binutils
# cannot do), flex, bison and bc for the kernel's build, dtc. Ubuntu 24.04
# apt (2026-12-09, backup run). Not part of the gate.
linux_tools() {
    if ! { [ -x /usr/lib/llvm-15/bin/clang ] && [ -x /usr/lib/llvm-15/bin/ld.lld ] && have flex && have bison &&
           have bc && have dtc; }; then
        if have apt-get; then
            local sudo=""
            [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
            $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq clang-15 lld-15 llvm-15 flex bison bc \
                device-tree-compiler >/dev/null 2>&1
        fi
    fi
    { [ -x /usr/lib/llvm-15/bin/clang ] && have flex && have bison && have bc && have dtc; } ||
        echo "setup: note: LLVM 15, flex, bison, bc or dtc missing; 'make linux' will not work"
}

# For the chip's layout (ROADMAP X3, make chip-layout and, in the gate, make
# chip-layout-selftest): KLayout from apt (Ubuntu 24.04: 0.28.16) for the GDS,
# the design-rule check and LVS with the PDK's decks. OpenROAD itself comes
# from conda into build/eda (scripts/chip_tools.py), as approved by the owner
# on 2026-12-10. Magic from apt (8.3.105) was tried and is not used: it is
# too old for the PDK's technology file. Netgen from apt (netgen-lvs,
# 1.5.133) is the second LVS comparer (scripts/chip_lvs.py --comparer
# netgen; the second chip's top level is too slow for KLayout's), tried in
# the gate by make chip-layout-selftest.
chip_tools() {
    if ! have klayout; then
        if have apt-get; then
            local sudo=""
            [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
            $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq klayout >/dev/null 2>&1
        elif have brew; then
            brew install --cask klayout >/dev/null 2>&1
        fi
    fi
    have klayout || echo "setup: note: klayout missing; 'make chip-layout' will not work"
    if ! have netgen-lvs && have apt-get; then
        local sudo=""
        [ "$(id -u)" -ne 0 ] && have sudo && sudo="sudo"
        $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq netgen-lvs >/dev/null 2>&1
    fi
    have netgen-lvs || echo "setup: note: netgen-lvs missing; 'make chip-layout-selftest' will not work"
}

if [ -z "$(missing)" ]; then
    optional
    formal_tools
    fpga_tools
    web_tools
    linux_tools
    chip_tools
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
fpga_tools
web_tools
linux_tools
chip_tools
# The January kit's check (scripts/january.py verify, in make check) asks git
# whether the commit its files were built from is an ancestor of HEAD; in a
# shallow clone (the cloud machines make one) it cannot know and says no.
if [ "$(git -C "$(dirname "$0")/.." rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    git -C "$(dirname "$0")/.." fetch -q --unshallow origin || echo "setup: could not unshallow the clone; january-test will fail"
fi
echo "setup: all tools present"
