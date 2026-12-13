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
# with its exit status. The gate has passed when all five .rc hold 0. The
# pieces must stay in step with the `check` and `ooo` targets of the
# Makefile: --status compares the lists and says so if they differ.
#
# GATE_PIECES="2 3" starts only those pieces (after a restart of the
# machine, say; the others' .rc files are left as they are).
#
# Run nothing else beside it above the lowest priority (PROGRESS.md,
# thirty-seventh and thirty-eighth runs: a loaded machine made the smode
# piece fail on a time limit).
set -u
cd "$(dirname "$0")/.."
REPO=$(pwd)

P1="lint mutants-apply"
P1O="isa isa-iverilog directed random coverage stall|mulslow norvc"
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
    setsid nohup sh -c "cd '$wt' && { $2 ; } ; echo \$? > '$DIR/g$n.rc'" > "$DIR/g$n.log" 2>&1 < /dev/null &
}

ooo_cmds() {
    out=""
    oldifs=$IFS; IFS='|'
    for c in $1; do out="${out:+$out && }$OOO $c"; done
    IFS=$oldifs
    echo "$out"
}

piece 1 "make $P1 && $(ooo_cmds "$P1O")"
piece 2 "$(ooo_cmds "$P2O")"
piece 3 "$(ooo_cmds "$P3O")"
piece 4 "make $P4"
piece 5 "make $P5"
echo "gate started on $COMMIT in $DIR; scripts/gate.sh --status $DIR"
