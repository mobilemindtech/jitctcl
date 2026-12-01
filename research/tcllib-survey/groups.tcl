# groups.tcl -- refusals of the survey grouped by root cause: tclsh9.0 groups.tcl out/*.txt
set groups {
    {Tcl-resident variables (variable/global/upvar/arrays)} {^variable is not|"variable" works|upvar|"uplevel"|arrays|array|loadArray|existStk|"global"}
    {dynamic numbers (string used as number / ambiguous compare)} {used as a number|Tcl decides between numeric}
    {"args"} {"args"}
    {catch/try} {catch/try}
    {commands writing variables (binary scan, regexp/regsub/scan/gets vars)} {binary scan|"regexp"|"regsub"|"scan"|"gets"|operation "regexp"}
    {possibly unset variable} {may be unset}
    {eval / computed variable names / namespace current} {"eval"|computed name|currentNamespace|"info }
}
set tot 0; set ok 0; set c {}; set other {}
foreach f $argv {
    set fh [open $f]
    foreach l [split [read $fh] \n] {
        if {$l eq ""} continue
        lassign $l pkg fq st d
        if {$st eq "loadfail"} continue
        incr tot
        if {$st eq "ok"} { incr ok; continue }
        set hit 0
        foreach {name re} $groups { if {[regexp $re $d]} { dict incr c $name; set hit 1; break } }
        if {!$hit} { dict incr other [string range $d 0 60] }
    }
    close $fh
}
puts "procs $tot  compiled $ok ([format %.1f [expr {100.0*$ok/$tot}]]%)  refused [expr {$tot-$ok}]"
dict for {k v} $c { puts [format "%5d  %4.1f%%  %s" $v [expr {100.0*$v/($tot-$ok)}] $k] }
set o 0; dict for {k v} $other { incr o $v }
puts [format "%5d  %4.1f%%  other" $o [expr {100.0*$o/($tot-$ok)}]]
foreach {k v} [lrange [lsort -stride 2 -index 1 -integer -decreasing $other] 0 15] { puts "        $v $k" }
