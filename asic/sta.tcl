# sta.tcl - timing of a routed layout again, at another clock, without
# laying it out again (scripts/chip_layout.py sta; docs/CHIP.md). Reads what
# asic/layout.tcl left in OUT (chip.odb, and chip.spef: the wires extracted
# after routing) and applies the same constraints as layout.tcl, with the
# clock period PERIOD: the timing a layout built for one clock has at
# another. Nothing in the layout changes.
#
# Environment: PDK, OUT, PERIOD (ns).
#
# These are the layout's timing figures (since the eleventh backup run,
# docs/CHIP.md "Timing after routing: the flow's own figures were wrong").
# In the session that routed the design, asic/layout.tcl's figures mixed in
# the estimates from before routing: once estimate_parasitics has run, this
# OpenROAD's read_spef -corner changes only the last corner read (shown on
# the first chip: tt and ss stayed exactly at the estimate's values). In a
# fresh session every driver is annotated from the SPEF at every corner
# (report_parasitic_annotation: 0 unannotated), so scripts/chip_layout.py
# takes its figures from here. A driver whose net has no load has no wire
# and so nothing in the SPEF (the second chip's layout of 2026-12-14 has
# 306, the core's unused trace outputs); chip_layout.py lets those pass and
# no other.

set pdk  $::env(PDK)
set out  $::env(OUT)
set period $::env(PERIOD)
set lib  gf180mcu_fd_sc_mcu7t5v0
set ref  $pdk/libs.ref/$lib

define_corners tt ss ff
read_liberty -corner tt $ref/lib/${lib}__tt_025C_5v00.lib
read_liberty -corner ss $ref/lib/${lib}__ss_125C_4v50.lib
read_liberty -corner ff $ref/lib/${lib}__ff_n40C_5v50.lib
# With a pad ring (roadmap X7, IO=1): the pad cells' timing too.
if {[info exists ::env(IO)]} {
    set io gf180mcu_fd_io
    set ioref $pdk/libs.ref/$io
    read_liberty -corner tt $ioref/lib/${io}__tt_025C_5v00.lib
    read_liberty -corner ss $ioref/lib/${io}__ss_125C_4v50.lib
    read_liberty -corner ff $ioref/lib/${io}__ff_n40C_5v50.lib
}
read_db $out/chip.odb

# The constraints of asic/layout.tcl (keep the two the same).
create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]
set_input_delay  [expr {$period * 0.2}] -clock clk [delete_from_list [all_inputs] [get_ports clk]]
set_output_delay [expr {$period * 0.2}] -clock clk [all_outputs]
if {[info exists ::env(IO)]} {
    # With pads (roadmap X7) the pins are the pads' PAD terminals, driven
    # and loaded by the board, not by a standard cell: an inverter of the
    # smallest size driving an input pad's 3 pF gave edges of 87 ns (the
    # pad library's limit at PAD is 1 ns). Edges of 0.5 ns arriving at the
    # input pads, and 5 pF on each output pad (a board trace and one CMOS
    # input), are assumed instead (docs/CHIP.md, "Load and fan-out").
    set_input_transition 0.5 [delete_from_list [all_inputs] [get_ports clk]]
    set_load 5.0 [all_outputs]
} else {
set_driving_cell -lib_cell ${lib}__inv_1 -pin ZN [delete_from_list [all_inputs] [get_ports clk]]
set_load 0.07291 [all_outputs]
}
set_propagated_clock [all_clocks]

foreach c {tt ss ff} {
    read_spef -corner $c $out/chip.spef
}
report_parasitic_annotation -report_unannotated
report_checks -path_delay max -corner ss -digits 3 > $out/sta_ss_$period.rpt
foreach c {tt ss ff} {
    puts "chip-sta: wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] max] 3]"
    puts "chip-sta: hold_wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] min] 3]"
}
# THROUGH_NETS (scripts/chip_layout.py sta --partial-net): the worst setup
# and hold slack of the paths through each named net, at each corner; for
# a net whose wires the extraction left in pieces (docs/CHIP.md, the
# neural engine's layout of 2026-12-17).
if {[info exists ::env(THROUGH_NETS)]} {
    foreach n $::env(THROUGH_NETS) {
        foreach c {tt ss ff} {
            foreach d {max min} {
                set s none
                foreach x [find_timing_paths -through [get_nets $n] -path_delay $d -corner $c -group_count 1] {
                    set s [sta::format_time [$x slack] 3]
                }
                puts "chip-sta: through $n $c $d $s"
            }
        }
    }
}
