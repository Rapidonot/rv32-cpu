# regions_npu.tcl - the neural engine's floorplan regions (roadmap N2, make
# npu-chip-layout, docs/CHIP.md, "The neural engine"): sourced by
# asic/layout.tcl after the power grid, before placement, when REGIONS
# names it.
#
# The regions and their cells come from scripts/npu_regions.py
# (REGION_DATA, its regions_npu_data.tcl): one region for each of the 64
# multiply-accumulate units, in the grid's 8 x 8 arrangement, one each for
# the memories A, W and O, and the control's, which is the cells in no
# group (as the second chip's bus is, asic/regions2.tcl). The regions are
# inclusive, as the second chip's are, and for the same reasons; the procs
# below are asic/regions2.tcl's, which the layout calls by these names.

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

set insts [$block getInsts]
set ::netlist_cells [dict create]
foreach inst $insts {
    dict set ::netlist_cells [$inst getName] 1
}
set grouped [dict create]
set rf [open regions.txt w]
foreach {name fx0 fy0 fx1 fy1} $regions {
    set x0 [snap_x $fx0]
    set y0 [snap_y $fy0]
    set x1 [snap_x $fx1]
    set y1 [snap_y $fy1]
    if {![info exists members($name)]} {
        lappend later [list $name $x0 $y0 $x1 $y1]
        continue
    }
    set r [odb::dbRegion_create $block $name]
    $r setRegionType INCLUSIVE
    odb::dbBox_create $r $x0 $y0 $x1 $y1
    set g [odb::dbGroup_create $r $name]
    set pd [odb::dbPowerDomain_create $block $name]
    $pd setGroup $g
    set n 0
    foreach iname $members($name) {
        set inst [$block findInst $iname]
        if {$inst eq "NULL"} {
            error "regions_npu.tcl: no instance $iname (region $name)"
        }
        $g addInst $inst
        dict set grouped $iname 1
        incr n
    }
    if {$n == 0} {
        error "regions_npu.tcl: region $name has no cells"
    }
    puts "chip-layout: region $name ($x0 $y0) ($x1 $y1): $n cells"
    puts $rf "$name $x0 $y0 $x1 $y1 $n"
}
# Each cell starts at a random point of its region (control's in its box),
# and the placer's own first placement is skipped (asic/layout.tcl,
# gpl_skip_initial). With that first placement, which gathers every cell
# near the middle of the core, the 64 units' regions (in the middle)
# converged, but the memories' and control's, at the edges, kept an
# overflow of 0.9999 (1.2 for control) for 3,500 iterations: their cells
# stayed outside their regions, where the density's pull does not reach
# (twentieth backup run).
expr {srand(20261216)}
proc scatter {inst x0 y0 x1 y1} {
    set m [$inst getMaster]
    set w [$m getWidth]
    set h [$m getHeight]
    set x [expr {$x0 + int(rand() * max(1, $x1 - $x0 - $w))}]
    set y [expr {$y0 + int(rand() * max(1, $y1 - $y0 - $h))}]
    $inst setLocation $x $y
    $inst setPlacementStatus PLACED
}
foreach g [$block getGroups] {
    set b [lindex [[$g getRegion] getBoundaries] 0]
    foreach inst [$g getInsts] {
        scatter $inst [$b xMin] [$b yMin] [$b xMax] [$b yMax]
    }
}
set ::gpl_skip_initial 1

# Control: the netlist's cells in no group.
foreach rec $later {
    lassign $rec name x0 y0 x1 y1
    set n 0
    foreach inst $insts {
        if {![dict exists $grouped [$inst getName]] && [[$inst getMaster] isCoreAutoPlaceable]
            && ![string match "TAP_*" [$inst getName]] && ![string match "PHY_*" [$inst getName]]} {
            scatter $inst $x0 $y0 $x1 $y1
            incr n
        }
    }
    puts "chip-layout: region $name ($x0 $y0) ($x1 $y1): $n cells"
    puts $rf "$name $x0 $y0 $x1 $y1 $n"
}
close $rf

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
