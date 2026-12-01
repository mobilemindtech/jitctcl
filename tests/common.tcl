# common.tcl -- shared test setup
package require tcltest
namespace import ::tcltest::*

set ::jt_here [file dirname [file normalize [info script]]]
# jitc: $JITC_PATH, else the in-tree meson build next to this repo
set ::jt_jitc [expr {[info exists ::env(JITC_PATH)] ? $::env(JITC_PATH)
                     : [file normalize [file join $::jt_here .. .. jitc build09]]}]
set auto_path [linsert $auto_path 0 $::jt_jitc [file join $::jt_here .. lib]]
package require jitc::tcl

# Differential testing: compile body as a jit::proc in its own module and as a
# plain proc, run both on every case, return the list of mismatches.
#   cases: list of argument lists
proc difftest {name arglist ret body cases args} {
    set ns ::dt::$name
    namespace eval $ns {}
    if {$ret eq "-"} {
        namespace eval $ns [list jit::proc $name $arglist $body {*}$args]
    } else {
        namespace eval $ns [list jit::proc $name $arglist $ret $body {*}$args]
    }
    set sig [::jitc::tcl::sig::parse $name $arglist {*}[expr {$ret eq "-" ? [list $body] : [list $ret $body]}] {*}$args]
    namespace eval ${ns}::ref {}
    proc ${ns}::ref::$name [dict get $sig procArgs] $body
    set bad {}
    foreach c $cases {
        set rc1 [catch {${ns}::$name {*}$c} r1 o1]
        set rc2 [catch {${ns}::ref::$name {*}$c} r2 o2]
        set e1 [expr {$rc1 == 1 ? [dict get $o1 -errorcode] : ""}]
        set e2 [expr {$rc2 == 1 ? [dict get $o2 -errorcode] : ""}]
        # documented divergence: 64-bit overflow is an error where Tcl
        # would produce a bignum
        if {$rc1 == 1 && $e1 eq {JITC TCL OVERFLOW} && $rc2 == 0
                && [string is entier -strict $r2] && ![string is wideinteger -strict $r2]} continue
        if {$rc1 != $rc2 || $r1 ne $r2 || $e1 ne $e2} {
            lappend bad [list $c jit [list $rc1 $r1 $e1] tcl [list $rc2 $r2 $e2]]
        }
    }
    return $bad
}

# compile error message of a jit::proc (forces compilation)
proc compileError {name arglist args} {
    set ns ::ce::$name
    namespace eval $ns {}
    namespace eval $ns [list jit::proc $name $arglist {*}$args]
    if {[catch {jit::compile $ns} msg opts]} {
        return [list [dict get $opts -errorcode] $msg]
    }
    return "compiled OK"
}
