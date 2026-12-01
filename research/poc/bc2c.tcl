# bc2c.tcl -- proof-of-concept: Tcl 9 bytecode -> C translator ("baseline JIT" study)
#
# Reads [tcl::unsupported::getbytecode proc P] and emits a Tcl_ObjCmdProc in C.
# Two backends:
#   boxed   : keeps Tcl_Obj* semantics (stack + locals are Tcl_Obj*), removes
#             only the dispatch loop / operand decoding  (~ template/copy-and-patch JIT)
#   unboxed : speculates that every value is a Tcl_WideInt; guards at entry,
#             overflow checks; on guard failure falls back to the interpreted proc
#             (only valid for side-effect-free procs: a real JIT needs deopt/OSR)
#
# Limitations (deliberate, PoC): locals live in a C array, not in a CallFrame,
# so no upvar/uplevel/traces/info locals; only a handful of opcodes.

namespace eval bc2c {
    variable binops {add + sub - mult * lt < gt > le <= ge >= eq == neq !=}
}

proc bc2c::parse {proc} {
    set d [tcl::unsupported::getbytecode proc $proc]
    set ins {}
    dict for {pc i} [dict get $d instructions] {
        set op [lindex $i 0]
        regsub {(1|4)(Imm)?$} $op {\2} op   ;# push1->push, incrScalar1Imm->incrScalarImm
        set args {}
        foreach a [lrange $i 1 end] {
            switch -regexp -matchvar m -- $a {
                {^@(\d+)$}     {lappend args [lindex $m 1]}
                {^%(\d+)$}     {lappend args [lindex $m 1]}
                {^pc (\d+)$}   {lappend args [lindex $m 1]}
                default        {lappend args $a}
            }
        }
        lappend ins $pc $op $args
    }
    set nargs 0
    foreach v [dict get $d variables] {
        if {"arg" in [lindex $v 0]} {incr nargs}
    }
    dict create ins $ins lits [dict get $d literals] \
        nvars [llength [dict get $d variables]] nargs $nargs \
        stack [dict get $d stackdepth]
}

# Stack effect of each supported op: returns {pops pushes}
proc bc2c::effect {op args} {
    variable binops
    if {[dict exists $binops $op]} {return {2 1}}
    switch -- $op {
        push - loadScalar - incrScalarImm {return {0 1}}
        storeScalar - nop - startCommand - jump {return {0 0}}
        pop - jumpTrue - jumpFalse - done {return {1 0}}
        invokeStk {set n [lindex $args 0]; return [list $n 1]}
        strcat {set n [lindex $args 0]; return [list $n 1]}
        strlen - listLength - lappendScalar {return {1 1}}
        default {error "bc2c: unsupported opcode '$op'"}
    }
}

# Abstract interpretation of stack depth so each slot becomes a C variable index.
proc bc2c::depths {ins} {
    set next {}; set prev {}
    foreach {pc op a} $ins { if {$prev ne ""} {dict set next $prev $pc}; set prev $pc; dict set byPc $pc [list $op $a] }
    set depth [dict create 0 0]; set work {0}
    while {[llength $work]} {
        set work [lassign $work pc]
        lassign [dict get $byPc $pc] op a
        set d [dict get $depth $pc]
        lassign [effect $op {*}$a] po pu
        set nd [expr {$d - $po + $pu}]
        set succ {}
        switch -- $op {
            jump {set succ [list [lindex $a 0]]}
            jumpTrue - jumpFalse {set succ [list [lindex $a 0] [dict get $next $pc]]}
            done {}
            default {set succ [list [dict get $next $pc]]}
        }
        foreach s $succ {
            if {![dict exists $depth $s]} { dict set depth $s $nd; lappend work $s }
        }
    }
    return $depth
}

proc bc2c::cstr {s} { return "\"[string map {\\ \\\\ \" \\\" \n \\n} $s]\"" }

# ---------------------------------------------------------------- boxed backend
proc bc2c::boxed {proc cname} {
    variable binops
    set p [parse $proc]
    set dep [depths [dict get $p ins]]
    set nl [llength [dict get $p lits]]
    set c "static Tcl_Obj *${cname}_lit\[[expr {max($nl,1)}]\];\n"
    append c "static int ${cname}(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {\n"
    append c "  Tcl_Obj *S\[[expr {[dict get $p stack]+1}]\]; Tcl_Obj *L\[[dict get $p nvars]\] = {0}; Tcl_Obj *t; int b; (void)b; (void)t;\n"
    append c "  Tcl_Obj **lit = ${cname}_lit;\n"
    append c "  if (objc != [expr {[dict get $p nargs]+1}]) { Tcl_WrongNumArgs(interp,1,objv,\"args\"); return TCL_ERROR; }\n"
    for {set i 0} {$i < [dict get $p nargs]} {incr i} {
        append c "  L\[$i\] = objv\[[expr {$i+1}]\]; Tcl_IncrRefCount(L\[$i\]);\n"
    }
    foreach {pc op a} [dict get $p ins] {
        if {![dict exists $dep $pc]} continue   ;# unreachable
        set d [dict get $dep $pc]
        set t [expr {$d-1}]; set u [expr {$d-2}]
        append c "P$pc: /* $op $a */\n"
        if {[dict exists $binops $op]} {
            append c "  S\[$u\] = jp_binop(interp, [cstr [dict get $binops $op]], S\[$u\], S\[$t\]); if (!S\[$u\]) { sp_err = $u; goto err; }\n"
            continue
        }
        switch -- $op {
            push { append c "  S\[$d\] = lit\[[lindex $a 0]\]; Tcl_IncrRefCount(S\[$d\]);\n" }
            loadScalar {
                set v [lindex $a 0]
                append c "  if (!L\[$v\]) { Tcl_SetObjResult(interp, Tcl_NewStringObj(\"can't read variable: no such variable\",-1)); sp_err=$d; goto err; }\n"
                append c "  S\[$d\] = L\[$v\]; Tcl_IncrRefCount(S\[$d\]);\n"
            }
            storeScalar {
                set v [lindex $a 0]
                append c "  t = L\[$v\]; L\[$v\] = S\[$t\]; Tcl_IncrRefCount(L\[$v\]); if (t) Tcl_DecrRefCount(t);\n"
            }
            incrScalarImm {
                lassign $a v k
                append c "  if (!L\[$v\]) { L\[$v\] = Tcl_NewWideIntObj(0); Tcl_IncrRefCount(L\[$v\]); }\n"
                append c "  t = jp_binop(interp, \"+\", L\[$v\], jp_int($k)); if (!t) { L\[$v\]=NULL; sp_err=$d; goto err; } L\[$v\] = t;\n"
                append c "  S\[$d\] = t; Tcl_IncrRefCount(t);\n"
            }
            pop { append c "  Tcl_DecrRefCount(S\[$t\]);\n" }
            nop - startCommand {}
            jump { append c "  goto P[lindex $a 0];\n" }
            jumpTrue - jumpFalse {
                append c "  if (Tcl_GetBooleanFromObj(interp, S\[$t\], &b) != TCL_OK) { sp_err=$d; goto err; } Tcl_DecrRefCount(S\[$t\]);\n"
                append c "  if ([expr {$op eq "jumpTrue" ? "b" : "!b"}]) goto P[lindex $a 0];\n"
            }
            invokeStk {
                set n [lindex $a 0]; set base [expr {$d-$n}]
                append c "  b = Tcl_EvalObjv(interp, $n, &S\[$base\], 0);\n"
                append c "  for (int k = $base; k < $d; k++) Tcl_DecrRefCount(S\[k\]);\n"
                append c "  if (b != TCL_OK) { sp_err=$base; goto err; }\n"
                append c "  S\[$base\] = Tcl_GetObjResult(interp); Tcl_IncrRefCount(S\[$base\]);\n"
            }
            strcat {
                set n [lindex $a 0]; set base [expr {$d-$n}]
                append c "  t = Tcl_DuplicateObj(S\[$base\]); for (int k = $base+1; k < $d; k++) { Tcl_AppendObjToObj(t, S\[k\]); Tcl_DecrRefCount(S\[k\]); }\n"
                append c "  Tcl_DecrRefCount(S\[$base\]); S\[$base\] = t; Tcl_IncrRefCount(t);\n"
            }
            strlen {
                append c "  t = Tcl_NewWideIntObj(Tcl_GetCharLength(S\[$t\])); Tcl_DecrRefCount(S\[$t\]); S\[$t\] = t; Tcl_IncrRefCount(t);\n"
            }
            listLength {
                append c "  { Tcl_Size n; if (Tcl_ListObjLength(interp, S\[$t\], &n) != TCL_OK) { sp_err=$d; goto err; } t = Tcl_NewWideIntObj(n); Tcl_DecrRefCount(S\[$t\]); S\[$t\] = t; Tcl_IncrRefCount(t); }\n"
            }
            lappendScalar {
                set v [lindex $a 0]
                append c "  if (!L\[$v\]) { L\[$v\] = Tcl_NewObj(); Tcl_IncrRefCount(L\[$v\]); }\n"
                append c "  if (Tcl_IsShared(L\[$v\])) { t = Tcl_DuplicateObj(L\[$v\]); Tcl_DecrRefCount(L\[$v\]); L\[$v\] = t; Tcl_IncrRefCount(t); }\n"
                append c "  if (Tcl_ListObjAppendElement(interp, L\[$v\], S\[$t\]) != TCL_OK) { sp_err=$d; goto err; }\n"
                append c "  Tcl_DecrRefCount(S\[$t\]); S\[$t\] = L\[$v\]; Tcl_IncrRefCount(S\[$t\]);\n"
            }
            done {
                append c "  Tcl_SetObjResult(interp, S\[$t\]); Tcl_DecrRefCount(S\[$t\]);\n"
                append c "  for (int k = 0; k < [dict get $p nvars]; k++) if (L\[k\]) Tcl_DecrRefCount(L\[k\]);\n"
                append c "  return TCL_OK;\n"
            }
        }
    }
    append c "err:\n  for (int k = 0; k < sp_err; k++) Tcl_DecrRefCount(S\[k\]);\n"
    append c "  for (int k = 0; k < [dict get $p nvars]; k++) if (L\[k\]) Tcl_DecrRefCount(L\[k\]);\n  return TCL_ERROR;\n}\n"
    # sp_err must be declared before first use
    set c [string map [list "Tcl_Obj *t; int b;" "Tcl_Obj *t; int b; int sp_err = 0;"] $c]
    set init ""
    set i 0
    foreach l [dict get $p lits] {
        append init "  ${cname}_lit\[$i\] = Tcl_NewStringObj([cstr $l], -1); Tcl_IncrRefCount(${cname}_lit\[$i\]);\n"
        incr i
    }
    list $c $init
}

# -------------------------------------------------------------- unboxed backend
proc bc2c::unboxed {proc cname {fallback ""}} {
    variable binops
    set p [parse $proc]
    set dep [depths [dict get $p ins]]
    set na [dict get $p nargs]
    set cops {add + sub - mult *}
    set params [join [lmap i [lseq $na] {set _ "Tcl_WideInt a$i"}] ", "]
    # inner function: pure C, returns 0 = ok, 1 = deopt
    set c "static int ${cname}_u(Tcl_WideInt *res, $params) {\n"
    append c "  Tcl_WideInt S\[[expr {[dict get $p stack]+1}]\]; Tcl_WideInt L\[[dict get $p nvars]\] = {0};\n"
    for {set i 0} {$i < $na} {incr i} { append c "  L\[$i\] = a$i;\n" }
    set lits [dict get $p lits]
    foreach {pc op a} [dict get $p ins] {
        if {![dict exists $dep $pc]} continue
        set d [dict get $dep $pc]; set t [expr {$d-1}]; set u [expr {$d-2}]
        append c "P$pc: /* $op $a */\n"
        if {[dict exists $cops $op]} {
            set b [dict get {add add sub sub mult mul} $op]
            append c "  if (__builtin_${b}_overflow(S\[$u\], S\[$t\], &S\[$u\])) return 1;\n"; continue
        }
        if {[dict exists $binops $op]} {
            append c "  S\[$u\] = (S\[$u\] [dict get $binops $op] S\[$t\]);\n"; continue
        }
        switch -- $op {
            push {
                set l [lindex $lits [lindex $a 0]]
                if {![string is wideinteger -strict $l]} {
                    if {$l eq $proc} { append c "  /* self reference */\n"; continue }
                    set nx [lsearch -exact -index 0 [lmap {x y z} [dict get $p ins] {list $x $y}] [expr {$pc+2}]]
                    if {[lindex [dict get $p ins] [expr {$nx*3+1}]] eq "pop"} { append c "  S\[$d\] = 0; /* dead non-int literal */\n"; continue }
                    error "unboxed: non-integer literal '$l'"
                }
                append c "  S\[$d\] = $l;\n"
            }
            loadScalar { append c "  S\[$d\] = L\[[lindex $a 0]\];\n" }
            storeScalar { append c "  L\[[lindex $a 0]\] = S\[$t\];\n" }
            incrScalarImm { lassign $a v k; append c "  if (__builtin_add_overflow(L\[$v\], $k, &L\[$v\])) return 1; S\[$d\] = L\[$v\];\n" }
            pop - nop - startCommand {}
            jump { append c "  goto P[lindex $a 0];\n" }
            jumpTrue { append c "  if (S\[$t\]) goto P[lindex $a 0];\n" }
            jumpFalse { append c "  if (!S\[$t\]) goto P[lindex $a 0];\n" }
            invokeStk {
                # speculation: only direct self-recursion ({self} arg...), command
                # identity is guarded once at the Tcl entry point
                set n [lindex $a 0]; set base [expr {$d-$n}]
                if {$n-1 != $na} {error "unboxed: unsupported call"}
                set cargs [lmap k [lseq [expr {$base+1}] .. [expr {$d-1}]] {set _ "S\[$k\]"}]
                append c "  if (${cname}_u(&S\[$base\], [join $cargs ,])) return 1;\n"
            }
            done { append c "  *res = S\[$t\]; return 0;\n" }
            default { error "unboxed: unsupported op $op" }
        }
    }
    append c "}\n"
    # Tcl entry point: guards + fallback (deopt == rerun interpreted proc)
    append c "static Tcl_Command ${cname}_self;\n"
    append c "static int ${cname}(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {\n"
    append c "  Tcl_WideInt a\[[expr {max($na,1)}]\], r;\n"
    append c "  if (objc != [expr {$na+1}]) goto fallback;\n"
    append c "  if (Tcl_FindCommand(interp, [cstr $proc], NULL, 0) != ${cname}_self) goto fallback; /* identity guard */\n"
    for {set i 0} {$i < $na} {incr i} {
        append c "  if (Tcl_GetWideIntFromObj(NULL, objv\[[expr {$i+1}]\], &a\[$i\]) != TCL_OK) goto fallback; /* type guard */\n"
    }
    append c "  if (${cname}_u(&r[join [lmap i [lseq $na] {set _ ", a\[$i\]"}] {}])) goto fallback;\n"
    append c "  Tcl_SetObjResult(interp, Tcl_NewWideIntObj(r)); return TCL_OK;\n"
    append c "fallback:\n  { Tcl_Obj *v\[[expr {$na+1}]\]; v\[0\] = Tcl_NewStringObj([cstr $fallback], -1);\n"
    append c "    for (int k = 1; k < objc && k <= $na; k++) v\[k\] = objv\[k\];\n"
    append c "    Tcl_IncrRefCount(v\[0\]); int rc = Tcl_EvalObjv(interp, objc, v, 0); Tcl_DecrRefCount(v\[0\]); return rc; }\n}\n"
    list $c ""
}

proc bc2c::prelude {} {
    return {
#include <tcl.h>
#include <string.h>
static Tcl_Obj *jp_int(Tcl_WideInt w) { Tcl_Obj *o = Tcl_NewWideIntObj(w); Tcl_IncrRefCount(o); return o; }
/* takes ownership of a and b, returns owned result or NULL (error in interp) */
static Tcl_Obj *jp_binop(Tcl_Interp *interp, const char *op, Tcl_Obj *a, Tcl_Obj *b) {
    Tcl_WideInt x, y, r; int ok = 1;
    if (Tcl_GetWideIntFromObj(NULL, a, &x) == TCL_OK && Tcl_GetWideIntFromObj(NULL, b, &y) == TCL_OK) {
        switch (op[0]) {
        case '+': ok = !__builtin_add_overflow(x, y, &r); break;
        case '-': ok = !__builtin_sub_overflow(x, y, &r); break;
        case '*': ok = !__builtin_mul_overflow(x, y, &r); break;
        case '<': r = op[1] ? x <= y : x < y; break;
        case '>': r = op[1] ? x >= y : x > y; break;
        case '=': r = x == y; break;
        case '!': r = x != y; break;
        default: ok = 0;
        }
        if (ok) {
            Tcl_Obj *res;
            if (!Tcl_IsShared(a)) { Tcl_SetWideIntObj(a, r); res = a; Tcl_IncrRefCount(res); } /* reuse like TEBC */
            else { res = Tcl_NewWideIntObj(r); Tcl_IncrRefCount(res); }
            Tcl_DecrRefCount(a); Tcl_DecrRefCount(b);
            return res;
        }
    }
    /* slow path: doubles, bignums, errors -> exact Tcl semantics via mathop */
    Tcl_Obj *cmd[3]; int rc;
    cmd[0] = Tcl_ObjPrintf("::tcl::mathop::%s", op); Tcl_IncrRefCount(cmd[0]);
    cmd[1] = a; cmd[2] = b;
    rc = Tcl_EvalObjv(interp, 3, cmd, 0);
    Tcl_DecrRefCount(cmd[0]); Tcl_DecrRefCount(a); Tcl_DecrRefCount(b);
    if (rc != TCL_OK) return NULL;
    Tcl_Obj *res = Tcl_GetObjResult(interp); Tcl_IncrRefCount(res);
    return res;
}
}
}

# Build a loadable library containing jitted versions of procs.
# specs: list of {procName backend cmdName}
proc bc2c::build {specs sofile} {
    set code [prelude]; set init ""
    foreach s $specs {
        lassign $s proc backend cmd
        set cname "jit_[regsub -all {\W} $cmd _]"
        if {$backend eq "unboxed"} {
            lassign [unboxed $proc $cname "${proc}_interp"] c i
        } else {
            lassign [boxed $proc $cname] c i
        }
        append code $c; append init $i
        append init "  { Tcl_Command tok = Tcl_CreateObjCommand(interp, [cstr $cmd], $cname, NULL, NULL);"
        if {$backend eq "unboxed"} { append init " ${cname}_self = tok;" } else { append init " (void)tok;" }
        append init " }\n"
    }
    set mod [string totitle [file rootname [file tail $sofile]]]
    append code "int ${mod}_Init(Tcl_Interp *interp) {\n  if (!Tcl_InitStubs(interp, \"9.0\", 0)) return TCL_ERROR;\n$init  return TCL_OK;\n}\n"
    set cfile [file rootname $sofile].c
    set f [open $cfile w]; puts $f $code; close $f
    exec gcc -O2 -shared -fPIC -DUSE_TCL_STUBS -o $sofile $cfile -ltclstub 2>@stderr
    return $cfile
}
