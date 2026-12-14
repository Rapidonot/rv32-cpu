# The gate's targets, timed

For the owner's split of the gate (ROADMAP.md, "The gate made shorter").
`scripts/gate.sh` writes, for every target, the seconds of wall-clock time
(with the other pieces beside it), of processor time in user mode and in
the system, and the command, to `<directory>/gN.times`.

**This table is not complete.** It is the first 30 minutes of one run of
the five pieces (forty-fourth run, 2026-12-14, commit `8644555`, four
processors), stopped when the run had to end, and a Linux build and a boot
of the reference model ran beside it: the processor times stand, the
wall-clock times are longer than they would be alone. Targets that had not
ended are missing: `mp`, `smode` (out-of-order core), `os-check` and all
that follow them in their pieces. The whole gate, on the commit before,
took 1 h 59 min (pieces 1 to 5 ended after 119, 117, 90, 117 and 110 minutes).

| piece | wall s | user s | system s | command |
|---|---|---|---|---|
| 1 | 27 | 14 | 0 | `make --no-print-directory lint` |
| 1 | 0 | 0 | 0 | `make --no-print-directory mutants-apply` |
| 3 | 186 | 120 | 16 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-rob64` |
| 3 | 211 | 118 | 16 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-small` |
| 3 | 214 | 125 | 15 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-late` |
| 3 | 279 | 151 | 27 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-mulp` |
| 3 | 132 | 73 | 13 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-nomdp` |
| 3 | 130 | 69 | 13 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-noload2` |
| 3 | 137 | 74 | 13 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-nost2` |
| 3 | 223 | 133 | 15 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-memlat` |
| 3 | 269 | 158 | 23 | `make --no-print-directory OOO=1 BUILD=build/ooo ooo-smode-memlat` |
| 4 | 7 | 3 | 1 | `make --no-print-directory isa-ref` |
| 4 | 18 | 5 | 2 | `make --no-print-directory mp-ref` |
| 4 | 16 | 9 | 1 | `make --no-print-directory isa` |
| 4 | 23 | 17 | 1 | `make --no-print-directory isa-iverilog` |
| 4 | 58 | 31 | 3 | `make --no-print-directory directed` |
| 4 | 233 | 172 | 8 | `make --no-print-directory random` |
| 4 | 23 | 12 | 3 | `make --no-print-directory coverage` |
| 4 | 457 | 307 | 15 | `make --no-print-directory stall` |
| 4 | 48 | 23 | 6 | `make --no-print-directory mulslow` |
| 4 | 49 | 23 | 6 | `make --no-print-directory norvc` |
