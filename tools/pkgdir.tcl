# pkgdir.tcl VERSION -- where `make install` puts the package: a directory
# jitc-tcl<VERSION> in the first auto_path entry under Tcl's libdir (a
# binary package; package require finds it there), else in the first entry.
set v [lindex $argv 0]
set lib [file normalize [tcl::pkgconfig get libdir,runtime]]
set dir ""
foreach d $auto_path {
    set n [file normalize $d]
    if {$n eq $lib || [string match $lib/* $n]} { set dir $n; break }
}
if {$dir eq ""} { set dir [file normalize [lindex $auto_path 0]] }
puts [file join $dir jitc-tcl$v]
