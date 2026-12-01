source [file join [file dirname [info script]] bc2c.tcl]
proc f {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + $i*$i}] }; return $s }
proc fib {n} { if {$n < 2} { return $n }; expr {[fib [expr {$n-1}]] + [fib [expr {$n-2}]]} }
proc g {n} { set l {}; for {set i 0} {$i < $n} {incr i} { lappend l [string length "x$i"] }; llength $l }
foreach p {f fib g} { proc ${p}_interp [info args $p] [info body $p] }

set here [file dirname [file normalize [info script]]]
set t0 [clock microseconds]
bc2c::build {
  {f boxed f_boxed} {f unboxed f_unboxed}
  {fib boxed fib_boxed} {fib unboxed fib_unboxed}
  {g boxed g_boxed}
} $here/jitpoc.so
puts "gcc -O2 build: [expr {([clock microseconds]-$t0)/1000}] ms"
load $here/jitpoc.so Jitpoc

proc bench {name call variants} {
    set base ""
    foreach v $variants {
        rename $name ${name}_orig
        if {$v eq "interp"} { proc $name [info args ${name}_interp] [info body ${name}_interp] } else { rename ${name}_$v $name }
        set r [{*}$call]
        set t [lindex [timerate $call 1500] 0]
        if {$base eq ""} {set base $t}
        puts [format "  %-8s %-8s %12.2f us  x%-6.1f result=%s" $name $v $t [expr {$base/$t}] $r]
        if {$v eq "interp"} { rename $name {} } else { rename $name ${name}_$v }
        rename ${name}_orig $name
    }
}
puts "Tcl [info patchlevel]"
bench f   {f 1000000}  {interp boxed unboxed}
bench fib {fib 25}     {interp boxed unboxed}
bench g   {g 200000}   {interp boxed}
# guard / deopt checks
rename f f_orig; rename f_unboxed f
puts "deopt (double arg): [f 10.0] == [f_interp 10.0] ; overflow: [f 4000000] == [f_interp 4000000]"
