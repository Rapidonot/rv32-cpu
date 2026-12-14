#!/bin/sh
# The gate (`make check`) in five pieces side by side, each in its own
# git worktree of one commit, every command's output kept.
#
# `make check` as one job takes most of a day on four processors; the
# pieces below are the same targets, all of them, split so that they take
# two to three hours together. Worktrees, not copies: the January kit's
# check asks git whether its commits are ancestors of HEAD.
#
#   scripts/gate.sh [commit] [directory]     start the five pieces, detached
#   scripts/gate.sh --status [directory]     what has finished, and how
#
# Each piece writes <directory>/gN.log and, when it ends, <directory>/gN.rc
# with its exit status, and after every target a line in <directory>/gN.times:
# seconds of wall-clock time, of processor time (user and system, the
# target's children included), and the command (docs/GATE.md is made from
# those; the wall-clock time is with the other pieces beside it, the
# processor time is what the target costs). The gate has passed when all
# five .rc hold 0. The
# pieces must stay in step with the `check` and `ooo` targets of the
# Makefile: --status compares the lists and says so if they differ.
#
# GATE_PIECES="2 3" starts only those pieces (after a restart of the
# machine, say; the others' .rc files are left as they are), and
# GATE_FROM4=<target> or GATE_FROM5=<target> starts piece 4 or 5 at that
# target of its list instead of the first (what came before it must have
# passed in the same worktree: the log is overwritten, so keep it).
#
# Run nothing else beside it above the lowest priority (PROGRESS.md,
# thirty-seventh and thirty-eighth runs: a loaded machine made the smode
# piece fail on a time limit).
set -u
cd "$(dirname "$0")/.."
REPO=$(pwd)

P1="lint mutants-apply mp"
P1O="isa isa-iverilog directed random coverage stall|mulslow norvc|ooo-mp"
P2O="smode"
P3O="ooo-rob64|ooo-small|ooo-late|ooo-mulp|ooo-nomdp|ooo-noload2|ooo-nost2|ooo-memlat|ooo-smode-memlat|ooo-l2|soc-test|ooo-bench|ooo-os"
P4="isa-ref mp-ref isa isa-iverilog directed random coverage stall mulslow norvc smode soc-test video-test demo-quick bench board-test formal board-gate january-test gpu-test gpu-soc-test"
P5="os-check web-test linux-boot board-demo chip chip-layout-selftest cc-test cc-rtl"

in_step() {
    want=$(sed -n 's/^check: //p' Makefile | tr ' ' '\n' | sort | tr '\n' ' ')
    have=$(echo "$P1 ooo $P4 $P5" | tr ' ' '\n' | sort | tr '\n' ' ')
    [ "$want" = "$have" ] || { echo "gate.sh: its pieces are not the Makefile's check target"; return 1; }
    want=$(sed -n '/^ooo:/,/^$/s/^\t\$(OOO_MAKE) //p' Makefile | tr '\n' '|')
    have="$P1O|$P2O|$P3O|"
    [ "$want" = "$have" ] || { echo "gate.sh: its pieces are not the Makefile's ooo target"; return 1; }
}

if [ "${1:-}" = "--status" ]; then
    DIR=${2:-/home/user/gate}
    in_step || exit 2
    bad=0
    for n in 1 2 3 4 5; do
        if [ -f "$DIR/g$n.rc" ]; then
            rc=$(cat "$DIR/g$n.rc")
            echo "piece $n: ended $(date -u -r "$DIR/g$n.rc" +%H:%M:%SZ) with $rc"
            [ "$rc" = 0 ] || bad=1
        else
            echo "piece $n: running: $(tail -c 300 "$DIR/g$n.log" 2>/dev/null | tr '\r' '\n' | tail -1)"
            bad=2
        fi
    done
    [ -f "$DIR/commit" ] && echo "commit: $(cat "$DIR/commit")"
    [ $bad = 0 ] && echo "GATE PASSED (five pieces)"
    exit $bad
fi

COMMIT=$(git rev-parse "${1:-HEAD}") || exit 2
DIR=${2:-/home/user/gate}
in_step || exit 2
mkdir -p "$DIR"
echo "$COMMIT" > "$DIR/commit"
OOO="make --no-print-directory OOO=1 BUILD=build/ooo"
grep -q '^OOO_MAKE *= *\$(MAKE) --no-print-directory OOO=1 BUILD=\$(BUILD)/ooo *$' Makefile || {
    echo "gate.sh: OOO_MAKE in the Makefile is not what this script runs"; exit 2; }

piece() {  # number, then the commands as one string
    n=$1
    case " ${GATE_PIECES:-1 2 3 4 5} " in *" $n "*) ;; *) return 0;; esac
    wt="$DIR/g$n"
    rm -f "$DIR/g$n.rc"
    if [ ! -d "$wt" ]; then
        git worktree add -f --detach "$wt" "$COMMIT" >/dev/null 2>&1 || { echo "no worktree $wt"; exit 2; }
    else
        git -C "$wt" checkout -q --detach "$COMMIT" || exit 2
    fi
    # What scripts/setup.sh installed under build/ of the main checkout
    # (riscv-formal, the FPGA tools' environment, the chip tools) is
    # found there by the checks; a worktree has its own build/.
    mkdir -p "$wt/build/formal"
    for d in formal/riscv-formal fpga-venv eda; do
        [ -e "$REPO/build/$d" ] && [ ! -e "$wt/build/$d" ] && ln -s "$REPO/build/$d" "$wt/build/$d"
    done
    rm -f "$DIR/g$n.times"
    # t <command>: run it, then write its times (bash's TIMEFORMAT; the
    # status is the command's).
    tdef="t() { TIMEFORMAT=\"%0R %0U %0S \$*\"; { time \"\$@\" 2>&3 ; } 3>&2 2>> '$DIR/g$n.times'; }"
    setsid nohup bash -c "$tdef; cd '$wt' && { $2 ; } ; echo \$? > '$DIR/g$n.rc'" > "$DIR/g$n.log" 2>&1 < /dev/null &
}

# The targets of a list from one of them on (all of them if none is named).
from() {
    out=""; seen=1; [ -n "$2" ] && seen=0
    for t in $1; do
        [ "$t" = "$2" ] && seen=1
        [ $seen = 1 ] && out="$out $t"
    done
    echo "$out"
}

ooo_cmds() {
    out=""
    oldifs=$IFS; IFS='|'
    for g in $1; do
        IFS=' '
        # One make for each target of a group, so that each is timed.
        for c in $g; do out="${out:+$out && }t $OOO $c"; done
        IFS='|'
    done
    IFS=$oldifs
    echo "$out"
}

# One make for each target of a list, so that each is timed.
make_cmds() {
    out=""
    for c in $1; do out="${out:+$out && }t make --no-print-directory $c"; done
    echo "$out"
}

piece 1 "$(make_cmds "$P1") && $(ooo_cmds "$P1O")"
piece 2 "$(ooo_cmds "$P2O")"
piece 3 "$(ooo_cmds "$P3O")"
piece 4 "$(make_cmds "$(from "$P4" "${GATE_FROM4:-}")")"
piece 5 "$(make_cmds "$(from "$P5" "${GATE_FROM5:-}")")"
echo "gate started on $COMMIT in $DIR; scripts/gate.sh --status $DIR"
