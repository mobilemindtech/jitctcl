# jitc 0.9: $JITC_PATH, else ../../../jitc/build09 relative to this script
set here [file dirname [file normalize [info script]]]
set jitc [expr {[info exists env(JITC_PATH)] ? $env(JITC_PATH) : [file normalize [file join $here .. .. .. jitc build09]]}]
set auto_path [linsert $auto_path 0 $jitc]
package require jitc
source [file join $here bc2c.tcl]
proc f {n} { set s 0; for {set i 0} {$i < $n} {incr i} { set s [expr {$s + $i*$i}] }; return $s }
proc fib {n} { if {$n < 2} { return $n }; expr {[fib [expr {$n-1}]] + [fib [expr {$n-2}]]} }
# pure interpreted baselines (fibI recurses into itself, not into the jitted fib)
proc fI {n} [info body f]
proc fibI {n} [string map {fib fibI} [info body fib]]
foreach p {f fib} { proc ${p}_interp [info args $p] [info body $p] }
set helpers {
#include <stdint.h>
static inline int jp_add(Tcl_WideInt a, Tcl_WideInt b, Tcl_WideInt *r) {
    Tcl_WideInt u = (Tcl_WideInt)((Tcl_WideUInt)a + (Tcl_WideUInt)b); *r = u; return ((a ^ u) & (b ^ u)) < 0; }
static inline int jp_sub(Tcl_WideInt a, Tcl_WideInt b, Tcl_WideInt *r) {
    Tcl_WideInt u = (Tcl_WideInt)((Tcl_WideUInt)a - (Tcl_WideUInt)b); *r = u; return ((a ^ b) & (a ^ u)) < 0; }
static int jp_mul_slow(Tcl_WideInt a, Tcl_WideInt b, Tcl_WideInt *r) { return __builtin_mul_overflow(a, b, r); }
static inline int jp_mul(Tcl_WideInt a, Tcl_WideInt b, Tcl_WideInt *r) {
    if ((Tcl_WideUInt)(a + 0x80000000LL) < 0x100000000ULL && (Tcl_WideUInt)(b + 0x80000000LL) < 0x100000000ULL) { *r = a * b; return 0; }
    return jp_mul_slow(a, b, r); }
}
set c $helpers
foreach s {{f f_mir} {fib fib_mir}} {
    lassign $s proc cmd
    lassign [bc2c::unboxed $proc jit_$cmd ${proc}_interp] code
    set code [string map {__builtin_add_overflow jp_add __builtin_sub_overflow jp_sub __builtin_mul_overflow jp_mul} $code]
    # scalarise stack/local arrays: S[3] -> S_3 (MIR keeps arrays in memory)
    regexp {Tcl_WideInt S\[(\d+)\]; Tcl_WideInt L\[(\d+)\] = \{0\};} $code -> ns nl
    set decl "Tcl_WideInt [join [lmap i [lseq $ns] {set _ S_$i}] {, }]; Tcl_WideInt [join [lmap i [lseq $nl] {set _ "L_$i = 0"}] {, }];"
    regsub {Tcl_WideInt S\[\d+\]; Tcl_WideInt L\[\d+\] = \{0\};} $code $decl code
    regsub -all {\m([SL])\[(\d+)\]} $code {\1_\2} code
    append c $code
}
append c {
OBJCMD(setup) {
    jit_f_mir_self   = Tcl_CreateObjCommand(interp, "f_mir",   jit_f_mir,   NULL, NULL);
    jit_fib_mir_self = Tcl_CreateObjCommand(interp, "fib_mir", jit_fib_mir, NULL, NULL);
    return TCL_OK;
}
}
set cdef [list options -O2 code $c]
puts "jitc -O2: compile [expr {[lindex [time {jitc::capply $cdef setup}] 0]/1000.0}] ms"
foreach {name base n} {f fI 1000000 fib fibI 25} {
    rename $name ${name}_orig; rename ${name}_mir $name
    set ti [lindex [timerate [list $base $n] 1500] 0]
    set tj [lindex [timerate [list $name $n] 1500] 0]
    puts [format "  %-4s interp %10.1f us   MIR %8.1f us   x%.0f   (%s == %s)" $name $ti $tj [expr {$ti/$tj}] [$name $n] [$base $n]]
    rename $name ${name}_mir; rename ${name}_orig $name
}
rename f f_orig; rename f_mir f
puts "fallback: double arg [f 10.0] == [fI 10.0]; overflow [f 4000000] == [fI 4000000]"
