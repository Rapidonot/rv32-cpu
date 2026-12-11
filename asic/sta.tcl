# sta.tcl - timing of a routed layout again, at another clock, without
# laying it out again (scripts/chip_layout.py sta; docs/CHIP.md). Reads what
# asic/layout.tcl left in OUT (chip.odb, and chip.spef: the wires extracted
# after routing) and applies the same constraints as layout.tcl, with the
# clock period PERIOD: the timing a layout built for one clock has at
# another. Nothing in the layout changes.
#
# Environment: PDK, OUT, PERIOD (ns).
#
# NOT YET TRUSTED (tenth backup run, docs/CHIP.md "The second chip's
# timing"): on the second chip's layout at 50 ns it gives a slow-corner
# slack of -19.07 ns where the flow's own report, made in the session that
# routed it with the same SPEF read the same way, gave -1.61 ns (and an
# extraction in memory instead of reading the SPEF, +6.65 ns). Until the
# difference is explained no figure from here goes into the README.

set pdk  $::env(PDK)
set out  $::env(OUT)
set period $::env(PERIOD)
set lib  gf180mcu_fd_sc_mcu7t5v0
set ref  $pdk/libs.ref/$lib

define_corners tt ss ff
read_liberty -corner tt $ref/lib/${lib}__tt_025C_5v00.lib
read_liberty -corner ss $ref/lib/${lib}__ss_125C_4v50.lib
read_liberty -corner ff $ref/lib/${lib}__ff_n40C_5v50.lib
read_db $out/chip.odb

# The constraints of asic/layout.tcl (keep the two the same).
create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]
set_input_delay  [expr {$period * 0.2}] -clock clk [delete_from_list [all_inputs] [get_ports clk]]
set_output_delay [expr {$period * 0.2}] -clock clk [all_outputs]
set_driving_cell -lib_cell ${lib}__inv_1 -pin ZN [delete_from_list [all_inputs] [get_ports clk]]
set_load 0.07291 [all_outputs]
set_propagated_clock [all_clocks]

foreach c {tt ss ff} {
    read_spef -corner $c $out/chip.spef
}
report_checks -path_delay max -corner ss -digits 3 > $out/sta_ss_$period.rpt
foreach c {tt ss ff} {
    puts "chip-sta: wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] max] 3]"
    puts "chip-sta: hold_wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] min] 3]"
}
