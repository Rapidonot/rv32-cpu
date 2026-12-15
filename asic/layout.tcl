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
# (A resumed session, ANT_RESUME below, has the LEF in its database.)
if {![info exists ::env(ANT_RESUME)]} {
read_lef $ref/techlef/${lib}__nom.tlef
read_lef $ref/lef/${lib}.lef
}
define_corners tt ss ff
read_liberty -corner tt $ref/lib/${lib}__tt_025C_5v00.lib
read_liberty -corner ss $ref/lib/${lib}__ss_125C_4v50.lib
read_liberty -corner ff $ref/lib/${lib}__ff_n40C_5v50.lib
# With PADRING (roadmap X7, scripts/chip_padring.py): the pad cells too.
set io   gf180mcu_fd_io
set ioref $pdk/libs.ref/$io
if {[info exists ::env(PADRING)]} {
    # The pads' LEF as scripts/chip_padring.py cut it (IO_LEF: its io_lef).
    if {![info exists ::env(ANT_RESUME)]} {
        foreach f [glob $::env(IO_LEF)/${io}__*.lef] { read_lef $f }
    }
    read_liberty -corner tt $ioref/lib/${io}__tt_025C_5v00.lib
    read_liberty -corner ss $ioref/lib/${io}__ss_125C_4v50.lib
    read_liberty -corner ff $ioref/lib/${io}__ff_n40C_5v50.lib
}
# ANT_RESUME (roadmap X7): a fresh session that takes up a routed design at
# its antenna repair (below), since this OpenROAD's detailed router fails
# when run twice in one session.
if {[info exists ::env(ANT_RESUME)]} {
    read_db $out/pre_ant.odb
} else {
read_verilog $::env(NETLIST)
link_design [expr {[info exists ::env(TOP)] ? $::env(TOP) : "chip_top"}]
}

create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.25 [get_clocks clk]
# The pins: inputs from the board arrive a fifth of a period after the
# clock, outputs are taken a fifth before; the button and UART are
# synchronised inside, the LEDs are slow.
set_input_delay  [expr {$period * 0.2}] -clock clk [delete_from_list [all_inputs] [get_ports clk]]
set_output_delay [expr {$period * 0.2}] -clock clk [all_outputs]
set_driving_cell -lib_cell ${lib}__inv_1 -pin ZN [delete_from_list [all_inputs] [get_ports clk]]
set_load 0.07291 [all_outputs]
set_max_transition 3 [current_design]
set_max_fanout 10 [current_design]

# Wire resistance and capacitance for estimates before extraction (layers as
# in the PDK's configuration: data on Metal2, the clock on Metal4).
set_wire_rc -signal -layer Metal2
set_wire_rc -clock -layer Metal4

set_dont_use [list ${lib}__*sdff* ${lib}__icgt* ${lib}__antenna ${lib}__fill* ${lib}__endcap]

# ---- floorplan -----------------------------------------------------------
if {![info exists ::env(ANT_RESUME)]} {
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
if {[info exists ::env(PADRING)]} { place_pad_buffers }
estimate_parasitics -placement
repair_design
if {[info exists ::env(REGIONS)]} { adopt_new_cells }
detailed_placement
check_placement -verbose

# ---- clock tree ----------------------------------------------------------
stage cts
clock_tree_synthesis -root_buf ${lib}__clkbuf_16 \
    -buf_list "${lib}__clkbuf_2 ${lib}__clkbuf_4 ${lib}__clkbuf_8" -sink_clustering_enable
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -setup -hold -hold_margin 0.1
if {[info exists ::env(REGIONS)]} { adopt_new_cells }
detailed_placement
check_placement -verbose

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
global_route -congestion_report_file $out/congestion.rpt
estimate_parasitics -global_routing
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
}
# (End of the part a resumed session skips.)

if {[info exists ::env(ANT_DIODES)] && ![info exists ::env(ANT_RESUME)]} {
    # Roadmap X7: the global route's antenna repair misses nets that the
    # detailed route makes long on Metal2, and OpenROAD's repair after
    # detailed routing fails in this build (GRT-0221 on nets that end on a
    # pad's pin; docs/CHIP.md). If the check finds any, the design is kept
    # for a fresh session (ANT_RESUME), which adds the diodes and routes
    # again: this OpenROAD's detailed router fails when run twice in one.
    if {[check_antennas -report_file $out/antenna_pre.rpt] > 0} {
        write_db $out/pre_ant.odb
        stage antenna_resume
        exit
    }
}
if {[info exists ::env(ANT_RESUME)]} {
    stage "antenna round $::env(ANT_RESUME)"
    set block [ord::get_db_block]
    check_antennas -report_file $out/antenna_round$::env(ANT_RESUME).rpt
    # A diode cell at each violated gate's cell, connected to its net.
    set master [[ord::get_db] findMaster ${lib}__antenna]
    set f [open $out/antenna_round$::env(ANT_RESUME).rpt]
    set net ""
    set pin ""
    set done [dict create]
    set n 0
    while {[gets $f line] >= 0} {
        if {[regexp {^Net: (\S+)} $line -> net]} continue
        if {[regexp {^\s+Pin: (\S+)/(\S+) } $line -> iname pname]} {
            set pin "$iname/$pname"
            continue
        }
        if {[string match "*VIOLATED*" $line] && $pin ne "" && ![dict exists $done $pin]} {
            dict set done $pin 1
            set inst [$block findInst $iname]
            set dbnet [$block findNet $net]
            if {$inst eq "NULL" || $dbnet eq "NULL"} {
                error "antenna: no instance $iname or net $net"
            }
            # Round r adds 2^(r-1) diodes: a gate still violated after one
            # round needs more diode area than one cell gives.
            for {set k 0} {$k < (1 << ($::env(ANT_RESUME) - 1))} {incr k} {
                set d [odb::dbInst_create $block $master "ANTDIODE_$::env(ANT_RESUME)_$n"]
                set loc [$inst getLocation]
                $d setLocation [lindex $loc 0] [lindex $loc 1]
                $d setPlacementStatus PLACED
                [$d findITerm I] connect $dbnet
                incr n
            }
        }
    }
    close $f
    puts "chip-layout: antenna round $::env(ANT_RESUME): $n diodes added"
    global_connect
    detailed_placement
    check_placement -verbose
    # Routed again from the start: the global router makes no guides for
    # nets that already have wires.
    foreach dbn [$block getNets] {
        if {![$dbn isSpecial] && [$dbn getWire] ne "NULL"} {
            odb::dbWire_destroy [$dbn getWire]
        }
    }
    set_routing_layers -signal Metal2-Metal5 -clock Metal2-Metal5
    set_global_routing_layer_adjustment Metal2 $::env(GRT_ADJ_M2)
    set_global_routing_layer_adjustment Metal3-Metal5 $::env(GRT_ADJ)
    global_route -congestion_report_file $out/congestion_ant.rpt
    set_thread_count $::env(THREADS)
    detailed_route -output_drc $out/route_drc_ant.rpt \
        -bottom_routing_layer Metal2 -top_routing_layer Metal5 -verbose 1 \
        -droute_end_iter $::env(DRT_ITERS)
    if {[check_antennas -report_file $out/antenna_after$::env(ANT_RESUME).rpt] > 0
        && $::env(ANT_RESUME) < 3} {
        write_db $out/pre_ant.odb
        stage antenna_resume
        exit
    }
}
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
check_antennas -report_file $out/antenna.rpt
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
