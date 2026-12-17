# The racer on the RTL

Written by `scripts/racer_bench.py --docs` (`make racer-bench`); what the columns mean, and what is
assumed, is at the top of that script. Nothing here has been on a board.

`racer3d --demo 201` on the RTL (Verilator), the 200 pictures after the first; the game ended with "racer3d: 1194 m in 200 steps, 1 lap of 3 done, place 1 of 4".

| GPU | clock cycles a picture | of them the GPU's | the processor's | pictures a second at 27 MHz |
|---|---|---|---|---|
| GPU v2 (`gpu2.v`) | 1,390,624 | 614,103 (44%) | 776,521 (56%) | 19.4 |
| `gpu_mc.v`, 1 core | 1,347,323 | 570,796 (42%) | 776,527 (58%) | 20.0 |
| `gpu_mc.v`, 2 cores | 1,098,278 | 321,745 (29%) | 776,534 (71%) | 24.6 |
| `gpu_mc.v`, 4 cores | 990,065 | 213,528 (22%) | 776,537 (78%) | 27.3 |
