#!/bin/sh
# The two gates of docs/GATE.md, each as pieces side by side, each piece
# in its own git worktree of one commit, every command's output kept.
#
#   scripts/gate.sh [commit] [directory]         the quick gate (make check):
#                                                four pieces, detached
#   scripts/gate.sh --long [commit] [directory]  the long gate (make
#                                                check-long): five pieces
#   scripts/gate.sh --status [directory]         what has finished, and how
#   scripts/gate.sh --times [directory]          its targets' times as a table
#
# The directory is /home/user/gate-quick, with --long /home/user/gate, if
# none is given (--status: the quick one). The long gate as one job takes
# most of a day on four processors; as five pieces about two hours.
# Worktrees, not copies: the January kit's check asks git whether its
# commits are ancestors of HEAD.
#
# Each piece writes <directory>/gN.log and, when it ends, <directory>/gN.rc
# with its exit status, and after every target a line in <directory>/gN.times:
# seconds of wall-clock time, of processor time (user and system, the
# target's children included), and the command (docs/GATE.md is made from
# those; the wall-clock time is with the other pieces beside it, the
# processor time is what the target costs). The gate has passed when all
# its .rc hold 0. The
# pieces must stay in step with CHECK_QUICK, CHECK_LONG and the `ooo`
# target of the Makefile: --status compares the lists and says so if they differ.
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

# The long gate's five pieces (make check-long).
P1="lint mutants-apply mp"
P1O="isa isa-iverilog directed random coverage stall|mulslow norvc|ooo-mp"
P2O="smode"
P3O="ooo-rob64|ooo-small|ooo-late|ooo-mulp|ooo-nomdp|ooo-noload2|ooo-nost2|ooo-memlat|ooo-smode-memlat|ooo-l2|ooo-l2s|soc-test|ooo-bench|ooo-os|npu-soc-test"
P4="isa-ref mp-ref isa isa-iverilog directed random coverage stall mulslow norvc smode soc-test video-test demo-quick bench board-test formal board-gate january-test gpu-test gpu-soc-test pe"
P5="os-check web-test linux-boot web-linux-test linux-smp board-demo chip chip-layout-selftest chip-padring-check cc-test cc-rtl npu-test npu-soc-test racer-bench"
# The quick gate's four (make check).
Q1="lint mutants-apply isa-ref mp-ref q-core q-smode q-soc q-board q-formal q-gpu npu-test q-npu-soc"
Q2="q-os q-web q-cc q-mp q-pe"
Q3="q-ooo q-ooo-builds q-ooo-soc"
Q4="q-ooo-smode q-ooo-mp"

MODE=quick
[ "${1:-}" = "--long" ] && { MODE=long; shift; }

in_step() {
    if [ "$MODE" = quick ]; then
        want=$(sed -n 's/^CHECK_QUICK := //p' Makefile | tr ' ' '\n' | sort | tr '\n' ' ')
        have=$(echo "$Q1 $Q2 $Q3 $Q4" | tr ' ' '\n' | sort | tr '\n' ' ')
        [ "$want" = "$have" ] || { echo "gate.sh: its pieces are not the Makefile's CHECK_QUICK"; return 1; }
        return 0
    fi
    want=$(sed -n 's/^CHECK_LONG := //p' Makefile | tr ' ' '\n' | sort | tr '\n' ' ')
    have=$(echo "$P1 ooo $P4 $P5" | tr ' ' '\n' | sort | tr '\n' ' ')
    [ "$want" = "$have" ] || { echo "gate.sh: its pieces are not the Makefile's CHECK_LONG"; return 1; }
    want=$(sed -n '/^ooo:/,/^$/s/^\t\$(OOO_MAKE) //p' Makefile | tr '\n' '|')
    have="$P1O|$P2O|$P3O|"
    [ "$want" = "$have" ] || { echo "gate.sh: its pieces are not the Makefile's ooo target"; return 1; }
}

if [ "${1:-}" = "--times" ]; then
    # The table of docs/GATE.md from a finished (or running) gate's files.
    DIR=${2:-/home/user/gate-quick}
    echo "| piece | wall s | processor s | command |"
    echo "|---|---|---|---|"
    for f in "$DIR"/g?.times; do
        [ -f "$f" ] || continue
        n=$(basename "$f" .times | tr -d g)
        awk -v n="$n" '{ c=$4; for (i=5; i<=NF; i++) c=c" "$i; sub(/^make --no-print-directory /, "", c);
                         printf "| %s | %d | %d | `%s` |\n", n, $1, $2+$3, c; w+=$1; p+=$2+$3 }
                       END { printf "| %s | **%d** | **%d** | the piece |\n", n, w, p }' "$f"
    done
    exit 0
fi

if [ "${1:-}" = "--status" ]; then
    DIR=${2:-/home/user/gate-quick}
    [ -f "$DIR/mode" ] && MODE=$(cat "$DIR/mode")
    PIECES="1 2 3 4"; [ "$MODE" = long ] && PIECES="1 2 3 4 5"
    in_step || exit 2
    bad=0
    for n in $PIECES; do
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
    [ -f "$DIR/started" ] && echo "started: $(cat "$DIR/started")"
    [ $bad = 0 ] && echo "GATE PASSED ($MODE: $(echo $PIECES | wc -w) pieces)"
    exit $bad
fi

COMMIT=$(git rev-parse "${1:-HEAD}") || exit 2
DIR=${2:-/home/user/gate-quick}
[ "$MODE" = long ] && DIR=${2:-/home/user/gate}
in_step || exit 2
mkdir -p "$DIR"
echo "$COMMIT" > "$DIR/commit"
echo "$MODE" > "$DIR/mode"
date -u +%Y-%m-%dT%H:%M:%SZ > "$DIR/started"
[ "$MODE" = quick ] && rm -f "$DIR/g5.rc" "$DIR/g5.log" "$DIR/g5.times"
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

if [ "$MODE" = quick ]; then
    piece 1 "$(make_cmds "$Q1")"
    piece 2 "$(make_cmds "$Q2")"
    piece 3 "$(make_cmds "$Q3")"
    piece 4 "$(make_cmds "$Q4")"
else
    piece 1 "$(make_cmds "$P1") && $(ooo_cmds "$P1O")"
    piece 2 "$(ooo_cmds "$P2O")"
    piece 3 "$(ooo_cmds "$P3O")"
    piece 4 "$(make_cmds "$(from "$P4" "${GATE_FROM4:-}")")"
    piece 5 "$(make_cmds "$(from "$P5" "${GATE_FROM5:-}")")"
fi
echo "$MODE gate started on $COMMIT in $DIR; scripts/gate.sh --status $DIR"
