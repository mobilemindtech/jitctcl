# survey.tcl -- how much of a tcllib package compiles as jit::proc
#
#   tclsh9.0 survey.tcl TCLLIB_MODULES_DIR package ?package ...?
#
# For every proc the packages define, defines an untyped copy as jit::proc
# (own module, same namespace so command resolution is unchanged), compiles
# it and prints one Tcl list per proc:
#   {package fq status detail escapes}
#   status: ok | refused | cerror (generated C did not compile: a bug)
#           | crash-guard (Tcl error outside the compiler)
#   detail: refusal message (first line, proc name stripped) or ""
#   escapes: commands called out to Tcl (incl. opcode fallbacks)

set here [file dirname [file normalize [info script]]]
lassign $argv tcllib
set pkgs [lrange $argv 1 end]
set jitc [expr {[info exists ::env(JITC_PATH)] ? $::env(JITC_PATH)
                : [file normalize [file join $here .. .. .. jitc build09]]}]
set auto_path [linsert $auto_path 0 $jitc [file join $here .. .. lib] $tcllib]
package require jitc::tcl

proc allProcs {{ns ::}} {
    set r [lmap p [info procs ${ns}::*] { string trimleft $p : }]
    set r [lmap p $r { return -level 0 ::$p }]
    foreach c [namespace children $ns] {
        if {$c in {::jitc ::jit ::tcl ::oo}} continue
        lappend r {*}[allProcs $c]
    }
    return $r
}

set seq 0
foreach pkg $pkgs {
    set before [allProcs]
    if {[catch {package require $pkg} err]} {
        puts [list $pkg - loadfail $err {}]
        continue
    }
    foreach fq [allProcs] {
        if {$fq in $before} continue
        set arglist {}
        foreach a [info args $fq] {
            if {[info default $fq $a d]} { lappend arglist [list $a $d] } else { lappend arglist $a }
        }
        set ns [namespace qualifiers $fq]
        if {$ns eq ""} { set ns :: }
        set name ${ns}::__jt_[namespace tail $fq]
        set mod ::survey::m[incr seq]
        set status ok; set detail ""; set esc {}
        if {[catch {
            namespace eval $ns [list jit::proc $name $arglist [info body $fq] -module $mod]
            jit::compile $mod
        } msg opts]} {
            set code [dict get $opts -errorcode]
            set first [lindex [split $msg \n] 0]
            regsub {^jit::proc \S+: } $first {} first
            switch -glob -- $code {
                {JITC TCL COMPILE} { set status refused }
                {JITC COMPILE*}    { set status cerror; set first [string range $msg 0 300] }
                default            { set status crash-guard }
            }
            set detail $first
        } else {
            foreach c [dict get [jit::report $name] calls] {
                if {[dict get $c kind] eq "tcl"} { lappend esc [dict get $c command] }
            }
        }
        catch {rename $name {}}
        puts [list $pkg $fq $status $detail $esc]
        flush stdout
    }
}
