# regions_npu.tcl - the neural engine's floorplan regions (roadmap N2, make
# npu-chip-layout, docs/CHIP.md, "The neural engine"): sourced by
# asic/layout.tcl after the power grid, before placement, when REGIONS
# names it.
#
# The regions and their cells come from scripts/npu_regions.py
# (REGION_DATA, its regions_npu_data.tcl): one region for each of the 64
# multiply-accumulate units, in the grid's 8 x 8 arrangement, one each for
# the memories A, W and O, and the control's, which is the cells in no
# group (as the second chip's bus is, asic/regions2.tcl).
#
# Unlike the second chip's, the regions are not given to the global
# placer. Given them (as power domains, which is how the placer keeps a
# group in its region), it converged for the 64 units, in the middle of
# the core, but not for the memories and the control at its edges: their
# overflow stayed at 0.9999 (1.2 for the control) for 3,500 iterations,
# their cells drawn out of their regions towards the grid their nets go
# to; with the cells first scattered in their regions, the same after 500
# iterations (twentieth backup run). So the placer places the whole
# engine as one (as the first chip's), and then after_global_placement
# moves each group's cells into its region, keeping their order (below).
# Only then are the regions and groups made, inclusive
# as the second chip's are, for the detailed placer and the repairs; the
# procs after them are asic/regions2.tcl's, which the layout calls by
# these names.

source $::env(REGION_DATA)

set block [ord::get_db_block]
set core  [$block getCoreArea]
set cx0 [$core xMin]
set cy0 [$core yMin]
set cw  [expr {[$core xMax] - $cx0}]
set ch  [expr {[$core yMax] - $cy0}]
set row [lindex [$block getRows] 0]
set site_w [[$row getSite] getWidth]
set row_h  [[$row getSite] getHeight]

proc snap_x {f} {
    global cx0 cw site_w
    return [expr {$cx0 + int(round($f * $cw / double($site_w))) * $site_w}]
}
proc snap_y {f} {
    global cy0 ch row_h
    return [expr {$cy0 + int(round($f * $ch / double($row_h))) * $row_h}]
}

set ::netlist_cells [dict create]
foreach inst [$block getInsts] {
    dict set ::netlist_cells [$inst getName] 1
}

# Each region's box in database units, and its cells (control: the
# netlist's placeable cells in no other group).
set grouped [dict create]
foreach {name fx0 fy0 fx1 fy1} $regions {
    dict set ::npu_box $name [list [snap_x $fx0] [snap_y $fy0] [snap_x $fx1] [snap_y $fy1]]
    if {[info exists members($name)]} {
        set l {}
        foreach iname $members($name) {
            set inst [$block findInst $iname]
            if {$inst eq "NULL"} {
                error "regions_npu.tcl: no instance $iname (region $name)"
            }
            lappend l $inst
            dict set grouped $iname 1
        }
        if {[llength $l] == 0} {
            error "regions_npu.tcl: region $name has no cells"
        }
        dict set ::npu_cells $name $l
    }
}
foreach {name fx0 fy0 fx1 fy1} $regions {
    if {[info exists members($name)]} continue
    set l {}
    foreach inst [$block getInsts] {
        if {![dict exists $grouped [$inst getName]] && [[$inst getMaster] isCoreAutoPlaceable]
            && ![string match "TAP_*" [$inst getName]] && ![string match "PHY_*" [$inst getName]]} {
            lappend l $inst
        }
    }
    dict set ::npu_cells $name $l
    set ::npu_free $name
}
set rf [open regions.txt w]
foreach {name fx0 fy0 fx1 fy1} $regions {
    lassign [dict get $::npu_box $name] x0 y0 x1 y1
    set n [llength [dict get $::npu_cells $name]]
    puts "chip-layout: region $name ($x0 $y0) ($x1 $y1): $n cells"
    puts $rf "$name $x0 $y0 $x1 $y1 $n"
}
close $rf

# After global placement (asic/layout.tcl): each group's cells into its
# region, by rank: the cells sorted by x take the region's width in that
# order, evenly spaced, and the same in y. So each group keeps the order
# the placer gave its cells in both directions, and fills its region
# evenly. (Scaling the box around the group's cells onto the region's
# instead left the cells as unevenly spread as the placer had them, and a
# few far-off cells squeezed the rest into part of the region: the global
# route was still maze routing after 45 minutes; twentieth backup run.)
proc spread {insts lo hi axis} {
    set keyed {}
    foreach inst $insts {
        lappend keyed [list [lindex [$inst getLocation] $axis] $inst]
    }
    set n [llength $keyed]
    set out [dict create]
    set k 0
    foreach e [lsort -integer -index 0 $keyed] {
        dict set out [lindex $e 1] [expr {int($lo + ($hi - $lo) * ($k + 0.5) / $n)}]
        incr k
    }
    return $out
}
proc after_global_placement {} {
    set block [ord::get_db_block]
    dict for {name insts} $::npu_cells {
        lassign [dict get $::npu_box $name] x0 y0 x1 y1
        set nx [spread $insts $x0 $x1 0]
        set ny [spread $insts $y0 $y1 1]
        foreach inst $insts {
            set m [$inst getMaster]
            set x [expr {min([dict get $nx $inst], $x1 - [$m getWidth])}]
            set y [expr {min([dict get $ny $inst], $y1 - [$m getHeight])}]
            $inst setLocation $x $y
        }
        if {$name eq $::npu_free} continue
        set r [odb::dbRegion_create $block $name]
        $r setRegionType INCLUSIVE
        odb::dbBox_create $r $x0 $y0 $x1 $y1
        set g [odb::dbGroup_create $r $name]
        set pd [odb::dbPowerDomain_create $block $name]
        $pd setGroup $g
        foreach inst $insts {
            $g addInst $inst
        }
    }
    puts "chip-layout: the cells moved into their regions after global placement"
}

# --grid-only (scripts/npu_regions.py): regions for the 64 units only, in
# the middle of the core, given to the global placer as power domains, as
# the second chip's are (the units' converged that way); the memories, the
# readout and the control are placed freely around the grid. A trial
# (twentieth backup run): with every group in a region, the global route
# was still maze routing after 30 minutes, where the engine placed flat
# routed globally in a few.
if {![info exists ::npu_free]} {
    dict for {name insts} $::npu_cells {
        lassign [dict get $::npu_box $name] x0 y0 x1 y1
        set r [odb::dbRegion_create $block $name]
        $r setRegionType INCLUSIVE
        odb::dbBox_create $r $x0 $y0 $x1 $y1
        set g [odb::dbGroup_create $r $name]
        set pd [odb::dbPowerDomain_create $block $name]
        $pd setGroup $g
        foreach inst $insts {
            $g addInst $inst
        }
    }
    rename after_global_placement ""
}

# Before routing (asic/layout.tcl): every cell is placed by then, inside
# its region. The regions are recorded and released, because with them in
# place the antenna repair of global routing crashed in the detailed
# placer (DPL-0026, "legalPt called on fixed cell", OpenROAD 2.0). Cells
# placed after this (antenna diodes, fillers) and the small moves of the
# last detailed placement are free of them; report_regions counts from
# the record.
proc release_regions {} {
    set block [ord::get_db_block]
    set ::region_record {}
    foreach g [$block getGroups] {
        set b [lindex [[$g getRegion] getBoundaries] 0]
        set names {}
        foreach i [$g getInsts] {
            lappend names [$i getName]
        }
        lappend ::region_record [list [$g getName] [$b xMin] [$b yMin] [$b xMax] [$b yMax] $names]
    }
    foreach pd [$block getPowerDomains] {
        odb::dbPowerDomain_destroy $pd
    }
    foreach g [$block getGroups] {
        odb::dbGroup_destroy $g
    }
    foreach r [$block getRegions] {
        odb::dbRegion_destroy $r
    }
    puts "chip-layout: regions released before routing"
}

# At the end: how many of each region's cells (the netlist's and those the
# layout added before routing) lie outside it, by the cell's centre.
proc report_regions {} {
    set block [ord::get_db_block]
    foreach rec $::region_record {
        lassign $rec name x0 y0 x1 y1 names
        set out 0
        foreach nm $names {
            set i [$block findInst $nm]
            if {$i eq "NULL"} continue
            set bb [$i getBBox]
            set x [expr {([$bb xMin] + [$bb xMax]) / 2}]
            set y [expr {([$bb yMin] + [$bb yMax]) / 2}]
            if {$x < $x0 || $x > $x1 || $y < $y0 || $y > $y1} {
                incr out
            }
        }
        puts "chip-layout: placed $name: $out of [llength $names] cells outside its region"
    }
}

# Before each detailed placement (asic/layout.tcl): a cell the layout has
# added (a buffer of repair_design or repair_timing, the clock tree's, an
# antenna diode) joins the group of the region its global position lies
# in. Without this the detailed placer could not place the buffers that
# lie inside the blocks' regions (DPL-0036: they belonged to no group and
# the regions would not take them). Cells outside every region stay
# ungrouped, as the bus's cells are.
proc adopt_new_cells {} {
    set block [ord::get_db_block]
    set groups [$block getGroups]
    set n 0
    foreach inst [$block getInsts] {
        if {[dict exists $::netlist_cells [$inst getName]]} continue
        if {[$inst getGroup] ne "NULL"} continue
        if {![[$inst getMaster] isCoreAutoPlaceable]} continue
        if {[regexp {filltie|endcap|fill_|fillcap} [[$inst getMaster] getName]]} continue
        set bb [$inst getBBox]
        set x [expr {([$bb xMin] + [$bb xMax]) / 2}]
        set y [expr {([$bb yMin] + [$bb yMax]) / 2}]
        foreach g $groups {
            set b [lindex [[$g getRegion] getBoundaries] 0]
            if {$x >= [$b xMin] && $x < [$b xMax] && $y >= [$b yMin] && $y < [$b yMax]} {
                $g addInst $inst
                incr n
                break
            }
        }
    }
    puts "chip-layout: $n cells added by the layout joined the region they lie in"
}
