# regions2.tcl - the second chip's floorplan regions (roadmap X6, make
# chip2-layout, docs/CHIP.md): sourced by asic/layout.tcl after the power
# grid, before placement, when REGIONS names it.
#
# Each of the blocks that asic/synth2.ys keeps whole gets a region, found
# by the instance names' hierarchical prefix, and the rest of the netlist's
# cells (the top level) one more. The regions are inclusive: a block's
# cells are placed inside its region, but the cells the layout adds
# (buffers, the clock tree, antenna diodes, taps, fillers) may be placed
# anywhere; with fences (exclusive regions) a buffer on a net inside a
# block would have had to sit outside every block. Sizes follow the
# blocks' cell areas (build/chip2/stat.txt): the CPU's side, left, holds
# the RAM and the core; the GPU's side, right, the GPU and the video device
# with the framebuffer; between them a strip for the rest (bus, ROM, UART,
# timer, GPIO, reset).
# The die picture's labels are drawn from these same boxes, read back from
# the layout (scripts/chip_layout.py, regions.txt).
#
#                 0          0.49   0.53          1.0
#            1.0  +-----------+------+------------+
#                 |   core    |      |            |
#           0.72  +-----------+ bus  |    GPU     |
#                 |           |      |            |
#                 |    RAM    |      +------------+ 0.22
#                 |           |      |   video    |
#            0.0  +-----------+------+------------+

set block [ord::get_db_block]
set core  [$block getCoreArea]
set cx0 [$core xMin]
set cy0 [$core yMin]
set cw  [expr {[$core xMax] - $cx0}]
set ch  [expr {[$core yMax] - $cy0}]
set row [lindex [$block getRows] 0]
set site_w [[$row getSite] getWidth]
set row_h  [[$row getSite] getHeight]

# Fractions of the core to database units, on the site grid.
proc snap_x {f} {
    global cx0 cw site_w
    return [expr {$cx0 + int(round($f * $cw / double($site_w))) * $site_w}]
}
proc snap_y {f} {
    global cy0 ch row_h
    return [expr {$cy0 + int(round($f * $ch / double($row_h))) * $row_h}]
}

set regions {
    cpu   0.00 0.72 0.49 1.00 soc.core/
    ram   0.00 0.00 0.49 0.72 soc.genblk1.g_ram.ram/
    gpu   0.53 0.22 1.00 1.00 soc.gpu/
    video 0.53 0.00 1.00 0.22 soc.g_video.video/
    bus   0.49 0.00 0.53 1.00 {}
}

set insts [$block getInsts]
set taken [dict create]
# The netlist's cells, so that cells the layout adds later can be told
# apart from them (adopt_new_cells).
set ::netlist_cells [dict create]
foreach inst $insts {
    dict set ::netlist_cells [$inst getName] 1
}
# With a pad ring (roadmap X7) the chip is inside chip_pads as u_core and
# its cells' names begin with REGION_PREFIX ("u_core/").
set pfx [expr {[info exists ::env(REGION_PREFIX)] ? $::env(REGION_PREFIX) : ""}]
set rf [open regions.txt w]
foreach {name fx0 fy0 fx1 fy1 prefix} $regions {
    set x0 [snap_x $fx0]
    set y0 [snap_y $fy0]
    set x1 [snap_x $fx1]
    set y1 [snap_y $fy1]
    if {$prefix eq ""} {
        # The bus: its cells are the ones in no group. The global placer
        # keeps them out of the blocks' regions (it fails with no cells
        # outside a group), so they land in this strip.
        set n 0
        foreach inst $insts {
            if {![dict exists $taken [$inst getName]] && [[$inst getMaster] isCoreAutoPlaceable]
                && ![string match "TAP_*" [$inst getName]] && ![string match "PHY_*" [$inst getName]]} {
                incr n
            }
        }
        puts "chip-layout: region $name ($x0 $y0) ($x1 $y1): $n cells"
        puts $rf "$name $x0 $y0 $x1 $y1 $n"
        continue
    }
    set r [odb::dbRegion_create $block $name]
    $r setRegionType INCLUSIVE
    odb::dbBox_create $r $x0 $y0 $x1 $y1
    # The global placer keeps a group's cells in its region only when the
    # group belongs to a power domain (all of them on the one supply here).
    set g [odb::dbGroup_create $r $name]
    set pd [odb::dbPowerDomain_create $block $name]
    $pd setGroup $g
    set n 0
    foreach inst $insts {
        set iname [$inst getName]
        if {[dict exists $taken $iname]} continue
        if {[string first $pfx$prefix $iname] != 0} continue
        $g addInst $inst
        dict set taken $iname 1
        incr n
    }
    if {$n == 0} {
        error "regions2.tcl: region $name has no cells"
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
