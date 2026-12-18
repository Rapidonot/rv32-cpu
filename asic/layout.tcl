# layout.tcl - the chip's layout with OpenROAD (make chip-layout, docs/CHIP.md):
# floorplan, power grid, placement, clock tree, routing, parasitics and timing.
# Reads the netlist of `make chip` (build/chip/chip_synth.v), or with TOP,
# NETLIST and REGIONS the second chip's (make chip2-layout). Settings follow
# the PDK's own OpenLane configuration for these cells
# (libs.tech/openlane/config.tcl and gf180mcu_fd_sc_mcu7t5v0/config.tcl).
#
# Environment: PDK (the gf180mcuC directory), OUT (output directory),
# UTIL (core utilisation in percent), PERIOD (clock period in ns).

set pdk  $::env(PDK)
set out  $::env(OUT)
set util $::env(UTIL)
set period $::env(PERIOD)
set lib  gf180mcu_fd_sc_mcu7t5v0
set ref  $pdk/libs.ref/$lib

proc stage {name} {
    puts "chip-layout: == $name [clock format [clock seconds] -format %H:%M:%S -gmt 1] =="
}

# ---- technology, cells, netlist --------------------------------------------
read_lef $ref/techlef/${lib}__nom.tlef
read_lef $ref/lef/${lib}.lef
define_corners tt ss ff
read_liberty -corner tt $ref/lib/${lib}__tt_025C_5v00.lib
read_liberty -corner ss $ref/lib/${lib}__ss_125C_4v50.lib
read_liberty -corner ff $ref/lib/${lib}__ff_n40C_5v50.lib
# With PADRING (roadmap X7, scripts/chip_padring.py): the pad cells too.
set io   gf180mcu_fd_io
set ioref $pdk/libs.ref/$io
if {[info exists ::env(PADRING)]} {
    # The pads' LEF as scripts/chip_padring.py cut it (IO_LEF: its io_lef).
    foreach f [glob $::env(IO_LEF)/${io}__*.lef] { read_lef $f }
    read_liberty -corner tt $ioref/lib/${io}__tt_025C_5v00.lib
    read_liberty -corner ss $ioref/lib/${io}__ss_125C_4v50.lib
    read_liberty -corner ff $ioref/lib/${io}__ff_n40C_5v50.lib
}
read_verilog $::env(NETLIST)
link_design [expr {[info exists ::env(TOP)] ? $::env(TOP) : "chip_top"}]

create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]
# The pins: inputs from the board arrive a fifth of a period after the
# clock, outputs are taken a fifth before; the button and UART are
# synchronised inside, the LEDs are slow.
set_input_delay  [expr {$period * 0.2}] -clock clk [delete_from_list [all_inputs] [get_ports clk]]
set_output_delay [expr {$period * 0.2}] -clock clk [all_outputs]
if {[info exists ::env(PADRING)]} {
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
set_max_transition 3 [current_design]
set_max_fanout 10 [current_design]

# Wire resistance and capacitance for estimates before extraction (layers as
# in the PDK's configuration: data on Metal2, the clock on Metal4).
set_wire_rc -signal -layer Metal2
set_wire_rc -clock -layer Metal4

set_dont_use [list ${lib}__*sdff* ${lib}__icgt* ${lib}__antenna ${lib}__fill* ${lib}__endcap]

# ---- floorplan -----------------------------------------------------------
stage floorplan
if {[info exists ::env(PADRING)]} {
    # The die's side is DIE um; the core starts CORE_MARGIN um inside it
    # (the pads are 350 um deep, the corners 355).
    set d $::env(DIE)
    set m $::env(CORE_MARGIN)
    initialize_floorplan -die_area [list 0 0 $d $d] \
        -core_area [list $m $m [expr {$d - $m}] [expr {$d - $m}]] -site GF018hv5v_mcu_sc7
} else {
initialize_floorplan -utilization $util -aspect_ratio 1 -core_space 12 \
    -site GF018hv5v_mcu_sc7
}
# Routing tracks (the PDK's tracks.info: offset and pitch in um).
foreach l {Metal1 Metal2 Metal3 Metal4} {
    make_tracks $l -x_offset 0.28 -x_pitch 0.56 -y_offset 0.28 -y_pitch 0.56
}
make_tracks Metal5 -x_offset 0.45 -x_pitch 0.90 -y_offset 0.45 -y_pitch 0.90
tapcell -distance 20 -tapcell_master ${lib}__filltie -endcap_master ${lib}__endcap
if {[info exists ::env(PADRING)]} {
    source $::env(PADRING)
} else {
place_pins -hor_layers Metal3 -ver_layers Metal2 -random
}

# Power: rails on Metal1 along the rows, straps on Metal4 and Metal5, a ring
# round the core (pitches and widths from the PDK's configuration).
add_global_connection -net VDD -pin_pattern {^VDD$} -power
add_global_connection -net VDD -pin_pattern {^VNW$} -power
add_global_connection -net VSS -pin_pattern {^VSS$} -ground
add_global_connection -net VSS -pin_pattern {^VPW$} -ground
# The pads' supply rings: one 5 V supply (scripts/chip_padring.py).
add_global_connection -net VDD -pin_pattern {^DVDD$} -power
add_global_connection -net VSS -pin_pattern {^DVSS$} -ground
global_connect
set_voltage_domain -name CORE -power VDD -ground VSS
# The top-level straps are the chip's power pins (named VDD and VSS in
# the layout, as layout versus schematic needs).
define_pdn_grid -name grid -voltage_domains CORE -pins {Metal5}
if {[info exists ::env(PADRING)]} {
    # Wider, and joined to the supply pads' pins on the core side.
    add_pdn_ring -grid grid -layers {Metal5 Metal4} -widths {10 10} \
        -spacings {2 2} -core_offsets {6 6} -connect_to_pads
} else {
add_pdn_ring -grid grid -layers {Metal5 Metal4} -widths {1.6 1.6} \
    -spacings {1.7 1.7} -core_offsets {6 6}
}
add_pdn_stripe -grid grid -layer Metal1 -width 0.6 -followpins
add_pdn_stripe -grid grid -layer Metal4 -width 1.6 -pitch 153.6 -offset 16.32 -extend_to_core_ring
add_pdn_stripe -grid grid -layer Metal5 -width 1.6 -pitch 153.18 -offset 16.65 -extend_to_core_ring
add_pdn_connect -grid grid -layers {Metal1 Metal4}
add_pdn_connect -grid grid -layers {Metal4 Metal5}
pdngen
if {[info exists ::env(PADRING)] && [info procs connect_supply_pads] ne ""} { connect_supply_pads }

# Regions for the blocks, if the chip has them (asic/regions2.tcl).
if {[info exists ::env(REGIONS)]} {
    source $::env(REGIONS)
}

# ---- placement -----------------------------------------------------------
stage placement
# Target density just above the utilisation: the cells spread over the whole
# core. With utilisation + 0.1 they filled about half of it and the chip's
# global route failed there (congestion).
# (A small block, where the well taps take a larger share, needs more:
# PL_DENSITY overrides it; the self-test uses 0.5.)
set density [expr {[info exists ::env(PL_DENSITY)] ? $::env(PL_DENSITY) : $util / 100.0 + 0.02}]
global_placement -density $density -pad_left 0 -pad_right 0
# A floorplan script may move the cells into its regions after global
# placement instead of giving the placer regions (the neural engine's,
# asic/regions_npu.tcl, which says why).
if {[info procs after_global_placement] ne ""} { after_global_placement }
# (Not with regions: on the second chip the core's edge lies inside the
# blocks' regions, where the wrapper's buffers may not go, and detailed
# placement failed, DPL-0036; seventeenth backup run.)
if {[info exists ::env(PADRING)] && [info procs place_pad_buffers] ne ""
    && ![info exists ::env(REGIONS)]} { place_pad_buffers }
estimate_parasitics -placement
repair_design
if {[info exists ::env(REGIONS)]} { adopt_new_cells }
detailed_placement
check_placement -verbose
# ---- clock tree ----------------------------------------------------------
stage cts
# Sink clusters of at most 10 flip-flops: the design's fan-out limit
# (set_max_fanout above) holds for the clock's nets too. With the default
# clusters each leaf buffer drove up to about 25 sinks: chip3 had 2,174
# fan-out violations, all on the clock tree (seventeenth backup run).
clock_tree_synthesis -root_buf ${lib}__clkbuf_16 \
    -buf_list "${lib}__clkbuf_2 ${lib}__clkbuf_4 ${lib}__clkbuf_8" -sink_clustering_enable \
    -sink_clustering_size 10
set_propagated_clock [all_clocks]
estimate_parasitics -placement
# The clock tree's buffers and the wires to them are new loads: the edges
# and capacitances repaired before CTS are repaired again (as OpenROAD's
# own flow scripts do after CTS).
repair_clock_nets
repair_design
# HOLD_MARGIN (ns, default 0.1): the hold slack the repair aims for, above
# what it estimates from the placement. The neural engine's routed wires
# left the fast corner's hold at -0.136 ns with 0.1 (ROADMAP, "N2's
# timing"); scripts/chip_layout.py --hold-margin sets it for a trial.
set hold_margin [expr {[info exists ::env(HOLD_MARGIN)] ? $::env(HOLD_MARGIN) : 0.1}]
repair_timing -setup -hold -hold_margin $hold_margin
if {[info exists ::env(REGIONS)]} { adopt_new_cells }
detailed_placement
check_placement -verbose
# The antenna diodes are placed here, after the clock tree and its repairs,
# not right after placement: repair_design after CTS adds buffers
# (fanout*) that the check after routing may list, and a diode placed
# before they exist misses them (eighteenth backup run: the padded
# self-test block's c_rst into fanout1 stayed over the ratio after three
# rounds, its gate "not found at this stage" each time).
if {[info exists ::env(ANT_LIST)] && [file exists $::env(ANT_LIST)]} {
    # The diodes the previous runs' antenna checks asked for (above): one
    # for each time a gate was listed, beside its cell, on its pin's net.
    set block [ord::get_db_block]
    set master [[ord::get_db] findMaster ${lib}__antenna]
    # The rows' extent (the core), for diodes of gates outside it.
    set rx0 1e12; set ry0 1e12; set rx1 -1e12; set ry1 -1e12
    foreach row [$block getRows] {
        set bb [$row getBBox]
        set rx0 [expr {min($rx0, [$bb xMin])}]
        set ry0 [expr {min($ry0, [$bb yMin])}]
        set rx1 [expr {max($rx1, [$bb xMax])}]
        set ry1 [expr {max($ry1, [$bb yMax])}]
    }
    set rx0 [expr {int($rx0)}]; set ry0 [expr {int($ry0)}]
    set rx1 [expr {int($rx1)}]; set ry1 [expr {int($ry1)}]
    set f [open $::env(ANT_LIST)]
    set n 0
    set missed 0
    while {[gets $f line] >= 0} {
        lassign $line iname pname
        set inst [$block findInst $iname]
        if {$inst eq "NULL" || [$inst findITerm $pname] eq "NULL"
            || [[$inst findITerm $pname] getNet] eq "NULL"} {
            incr missed
            continue
        }
        set d [odb::dbInst_create $block $master "ANTDIODE_$n"]
        set loc [$inst getLocation]
        set x [lindex $loc 0]
        set y [lindex $loc 1]
        if {![[$inst getMaster] isCoreAutoPlaceable]} {
            # A pad's control pin (CS, SL, IE: chip3 lists such): the pad
            # is in the ring, outside the rows, where a diode cannot be
            # placed (DPL-0036, eighteenth backup run). The diode goes to
            # the nearest point of the rows instead, on the same net.
            set x [expr {max($rx0, min($x, $rx1 - [$master getWidth]))}]
            set y [expr {max($ry0, min($y, $ry1 - [$master getHeight]))}]
        }
        $d setLocation $x $y
        $d setPlacementStatus PLACED
        [$d findITerm I] connect [[$inst findITerm $pname] getNet]
        incr n
    }
    close $f
    puts "chip-layout: antenna diodes from the list: $n placed, $missed gates not found at this stage"
    global_connect
    # On a chip with regions the diodes join the region they were put in,
    # as the repairs' new cells do; without, detailed placement could not
    # place 170 of chip3's 378 (DPL-0036, eighteenth backup run).
    if {[info exists ::env(REGIONS)]} { adopt_new_cells }
    detailed_placement
    check_placement -verbose
}


# ---- routing -------------------------------------------------------------
stage global_route
if {[info exists ::env(REGIONS)]} { release_regions }
set_routing_layers -signal Metal2-Metal5 -clock Metal2-Metal5
# The global router may count on only part of each layer's tracks, so that
# the detailed router has room to reach the cells' pins (Metal2 most of all:
# every pin is reached through it). GRT_ADJ_M2 and GRT_ADJ are the shares
# held back (scripts/chip_layout.py: 0.3 and 0.2). With 0.1 everywhere the
# global route had no overflow but the detailed route kept some 64,000
# shorts, mostly on Metal2; with 0.5 and 0.3 the global route failed.
set_global_routing_layer_adjustment Metal2 $::env(GRT_ADJ_M2)
set_global_routing_layer_adjustment Metal3-Metal5 $::env(GRT_ADJ)
# GRT_OPTS: more options for the first global route, for a trial (e.g.
# "-verbose -allow_congestion -overflow_iterations 5", to see where a
# layout is congested without waiting for the router to give up).
set grt_opts [expr {[info exists ::env(GRT_OPTS)] ? $::env(GRT_OPTS) : ""}]
global_route -congestion_report_file $out/congestion.rpt {*}$grt_opts
estimate_parasitics -global_routing
# HOLD_GRT_MARGIN (ns; unset: no such repair): hold repaired once more,
# now with the global route's wires in the delays. The repair after the
# clock tree sees only the placement's estimates, and the neural engine's
# routed wires were 0.24 ns worse than those at the fast corner (-0.136
# against +0.1); a larger margin there (0.4) added 8,324 hold buffers that
# the router could not finish in 45 minutes (twenty-seventh backup run).
# The buffers added here are placed by the detailed placement below and
# routed by the second global route.
if {[info exists ::env(HOLD_GRT_MARGIN)]} {
    repair_timing -hold -hold_margin $::env(HOLD_GRT_MARGIN)
    puts "chip-layout: hold repaired after the global route, margin $::env(HOLD_GRT_MARGIN)"
}
repair_antennas ${lib}__antenna
if {[info exists ::env(REGIONS)]} { adopt_new_cells }
detailed_placement
check_placement -verbose
global_route -congestion_report_file $out/congestion2.rpt

stage detailed_route
# No wires on Metal1 (the cells' own layer; pins are reached by vias): with
# Metal1 allowed, KLayout's check found Metal1 spacing violations (M1.2a)
# next to the cells that the router, which sees only their abstracts, did not.
set_thread_count $::env(THREADS)
detailed_route -output_drc $out/route_drc.rpt -output_maze $out/maze.log \
    -bottom_routing_layer Metal2 -top_routing_layer Metal5 -verbose 1 \
    -droute_end_iter $::env(DRT_ITERS)

write_def $out/routed_nofill.def

stage fill
filler_placement [list ${lib}__fillcap_64 ${lib}__fillcap_32 ${lib}__fillcap_16 \
    ${lib}__fillcap_8 ${lib}__fillcap_4 ${lib}__fill_2 ${lib}__fill_1]
check_placement
write_def $out/chip.def
if {[info exists ::env(REGIONS)]} {
    report_regions
}
write_verilog $out/chip_layout.v
write_verilog -include_pwr_gnd $out/chip_layout_pwr.v
write_db $out/chip.odb

# ---- after routing: antenna, parasitics, timing ---------------------------
stage signoff
# check_antennas reorders the routed wires and loses the router's patches
# for Metal2's minimum area (the RECTs in the DEF's nets): run before
# write_def, it left 187 bare via landings (M2.3) in the self-test block's
# GDS (seventeenth backup run). So it runs only here, after everything is
# written.
set n_ant [check_antennas -report_file $out/antenna.rpt]
if {[info exists ::env(ANT_DIODES)] && $n_ant > 0} {
    # Roadmap X7: the global route's antenna repair misses gates that the
    # detailed route leaves over the ratios, and OpenROAD's repair after
    # detailed routing fails in this build (GRT-0221 on nets ending on a
    # pad's pin; docs/CHIP.md). So the violated gates (instance and pin)
    # are added to ANT_LIST; scripts/chip_layout.py runs the whole flow
    # again, which puts a diode beside each listed gate right after
    # placement (above), at most three times.
    set f [open $out/antenna.rpt]
    set lf [open $::env(ANT_LIST) a]
    set pin ""
    while {[gets $f line] >= 0} {
        if {[regexp {^\s+Pin: (\S+)/(\S+) } $line -> iname pname]} {
            set pin "$iname $pname"
        } elseif {[string match "*VIOLATED*" $line] && $pin ne ""} {
            puts $lf $pin
            set pin ""
        }
    }
    close $f
    close $lf
    stage antenna_again
}
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $::env(RCX_RULES) -lef_res
write_spef $out/chip.spef
foreach c {tt ss ff} {
    read_spef -corner $c $out/chip.spef
}
report_design_area
report_checks -path_delay max -corner tt -format full_clock_expanded -digits 3 > $out/timing_tt.rpt
report_checks -path_delay max -corner ss -digits 3 > $out/timing_ss.rpt
report_checks -path_delay max -corner ff -digits 3 > $out/timing_ff.rpt
report_checks -path_delay min -corner ff -digits 3 > $out/hold_ff.rpt
# NOT the layout's timing figures: in this session the estimates made
# before routing are still in force for all but the last corner whose SPEF
# was read (asic/sta.tcl says how this was found), so these are kept only
# for comparison, under another name; scripts/chip_layout.py times the
# routed design again in a fresh session (asic/sta.tcl) for its figures.
foreach c {tt ss ff} {
    puts "chip-layout: insession_wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] max] 3]"
    puts "chip-layout: insession_hold_wns $c [sta::format_time [sta::worst_slack_corner [sta::find_corner $c] min] 3]"
}
report_check_types -max_slew -max_capacitance -max_fanout -violators > $out/drv.rpt
report_clock_skew > $out/skew.rpt
stage done
