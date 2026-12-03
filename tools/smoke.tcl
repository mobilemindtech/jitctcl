# smoke.tcl -- check the MIR backend step by step on a new platform; each
# stage is printed before it runs, so a crash names the stage.
#   tclsh tools/smoke.tcl
set here [file dirname [file normalize [info script]]]
set lib [file join $here .. lib]
proc stage {name script} {
    puts -nonewline "$name ... "; flush stdout
    set r [uplevel 1 $script]
    puts "ok $r"; flush stdout
}
stage load { load [file join $::lib libjtmir[info sharedlibextension]] Jtmir }
proc slurp {f} { set h [open $f]; set s [read $h]; close $h; return $s }
set rt "#define JT_FN extern\n#define JT_MINI_HEADERS\n[slurp [file join $lib rt_tcl.h]]"
set rtfull "$rt\n[slurp [file join $lib rt.h]]"
stage "pure C" {
    set h [jtmir::compile "int JTC0(void *cd, void *interp, int objc, void *objv) { return 0; }" -lazy 0]
    jtmir::bind ::smoke0 $h JTC0
    smoke0
}
stage "Tcl call" {
    set h [jtmir::compile "$rt
int JTC0(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {
  Tcl_SetObjResult(interp, Tcl_NewWideIntObj(42)); return TCL_OK; }" -lazy 0]
    jtmir::bind ::smoke1 $h JTC0
    smoke1
}
stage "Tcl call, lazy (eager on Windows)" {
    set h [jtmir::compile "$rt
int JTC0(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {
  Tcl_SetObjResult(interp, Tcl_NewWideIntObj(43)); return TCL_OK; }"]
    jtmir::bind ::smoke2 $h JTC0
    smoke2
}
stage "runtime helper" {
    set h [jtmir::compile "$rtfull
int JTC0(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {
  Tcl_SetObjResult(interp, jt_box_num(1, 0, 2.5)); return TCL_OK; }" -lazy 0]
    jtmir::bind ::smoke3 $h JTC0
    smoke3
}
stage "package" {
    lappend ::auto_path $lib
    package require tjit
}
stage "tjit::proc int" {
    tjit::proc ::sq {x:int} { expr {$x * $x} }
    sq 7
}
stage "tjit::proc obj" {
    tjit::proc ::cat {a b} { return "$a-$b" }
    cat p q
}
stage "tjit::proc error" {
    tjit::proc ::bad {} { error boom }
    list [catch bad m] $m
}
puts "smoke: all stages passed"
