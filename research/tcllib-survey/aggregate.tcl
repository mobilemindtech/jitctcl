# aggregate.tcl -- summarize survey output files: tclsh9.0 aggregate.tcl out/*.txt
set rows {}
foreach f $argv { set fh [open $f]; foreach l [split [read $fh] \n] { if {$l ne ""} { lappend rows $l } }; close $fh }
set st {}; set reasons {}; set esc {}; set perpkg {}; set cerr {}; set loadfail {}
foreach r $rows {
    lassign $r pkg fq status detail escs
    if {$status eq "loadfail"} { lappend loadfail "$pkg: [string range $detail 0 80]"; continue }
    dict incr st $status
    dict incr perpkg $pkg,$status
    dict incr perpkg $pkg,total
    if {$status eq "refused"} {
        # normalise: drop quoted specifics after the category
        set k $detail
        regsub {^(variable|parameter|operator|expr operand|argument of) \S+:?} $k {\1 X:} k
        regsub -all {"[^"]*" (used as a number)} $k {X \1} k
        regsub -all {\$\S+} $k {$X} k
        regsub {(call to tjit::proc) \S+} $k {\1 X} k
        dict incr reasons $k
    }
    if {$status in {cerror crash-guard}} { lappend cerr "$fq: [string range $detail 0 200]" }
    if {$status eq "ok"} {
        dict incr st ok_noescape [expr {[llength $escs] == 0}]
        foreach e [lsort -unique $escs] { dict incr esc $e }
    }
}
puts "== status"; dict for {k v} $st { puts [format "  %-14s %5d" $k $v] }
puts "== load failures"; foreach l $loadfail { puts "  $l" }
puts "== refusal reasons (top 45)"
foreach {k v} [lrange [lsort -stride 2 -index 1 -integer -decreasing $reasons] 0 89] { puts [format "  %5d  %s" $v [string range $k 0 150]] }
puts "== commands escaped by compiled procs (top 40, # procs)"
foreach {k v} [lrange [lsort -stride 2 -index 1 -integer -decreasing $esc] 0 79] { puts [format "  %5d  %s" $v $k] }
puts "== compiler bugs / crash-guard ([llength $cerr])"; foreach l [lrange $cerr 0 30] { puts "  $l" }
