# codegen.tcl -- C generation for a module (phase 1)
#
# Each jit::proc gets two entry points:
#   static int JT<i>(Tcl_Interp*, RT *rv, PT p0, ...)   typed, used by other jit::procs
#   int JTC<i>(void*, Tcl_Interp*, int, Tcl_Obj *const[]) Tcl_ObjCmdProc, bound with jitc::bind
#
# Operand stack slots become scalar C variables named by depth and type
# (s0i, s1d, ...).  The analyser guarantees that a given depth has the same
# type on every path into a merge point, so no copies are needed at joins and
# MIR can keep everything in registers.

namespace eval ::jitc::tcl::codegen {
    variable float1C {sqrt sqrt exp exp log log log10 log10 sin sin cos cos tan tan
        asin asin acos acos atan atan sinh sinh cosh cosh tanh tanh floor floor ceil ceil}
    variable float2C {pow pow atan2 atan2 fmod fmod hypot hypot}
}

proc ::jitc::tcl::codegen::ctype {t} {
    switch -- $t { int - bool { return Tcl_WideInt } double { return double } }
    error "no C type for $t"
}

proc ::jitc::tcl::codegen::clit {t v} {
    if {$t eq "int"} {
        set v [expr {$v + 0}]
        if {$v == -9223372036854775808} { return JT_WMIN }
        return "${v}LL"
    }
    set v [expr {double($v)}]
    if {$v == Inf}  { return INFINITY }
    if {$v == -Inf} { return (-INFINITY) }
    set s [format %.17g $v]
    if {![regexp {[.eEn]} $s]} { append s .0 }
    return "($s)"
}

# convert C expression $e of value type $from to $to
proc ::jitc::tcl::codegen::coerce {e from to} {
    if {$from eq $to} { return $e }
    switch -- $from/$to {
        int/double    { return "((double)($e))" }
        int/bool      { return "(($e) != 0)" }
        double/bool   { return "(($e) != 0.0)" }
    }
    error "cannot coerce $from to $to"
}

proc ::jitc::tcl::codegen::slot {d t} {
    variable used
    set n "s$d[string index $t 0]"
    dict set used $n $t
    return $n
}

proc ::jitc::tcl::codegen::label {name} {
    variable labels
    dict set labels $name 1
    return $name
}

proc ::jitc::tcl::codegen::typedProto {i P ret} {
    set ps [list "Tcl_Interp *interp"]
    if {$ret ne "void"} { lappend ps "[ctype $ret] *rv" }
    set k 0
    foreach p [dict get $P sig params] {
        lappend ps "[ctype [dict get $p type]] p$k"; incr k
    }
    return "static int JT$i\([::join $ps {, }])"
}

# Generate one typed function
proc ::jitc::tcl::codegen::proc1 {i P info infos procs} {
    variable used {}; variable labels {}
    variable float1C; variable float2C
    set bc [dict get $P bc]
    set lits [dict get $bc lits]
    set ret [dict get $info ret]
    set localT [dict get $info localT]
    set states [dict get $info states]
    set targets [dict get $info targets]
    set calls [dict get $info calls]
    set body ""

    set lastConst {}    ;# {depth value} of an int literal pushed by the previous instruction
    foreach {pc op a} [dict get $bc ins] {
        if {![dict exists $states $pc]} continue      ;# unreachable
        set konst $lastConst; set lastConst {}
        if {[dict exists $targets $pc]} { set konst {} } ;# operand may come from another path
        set stack [lindex [dict get $states $pc] 0]
        set n [llength $stack]
        set T [lmap v $stack {lindex $v 0}]
        if {[dict exists $targets $pc]} { append body "L$pc:\n" }
        append body "  /* $pc: $op $a */\n"
        set t1 [lindex $T end]; set t2 [lindex $T end-1]
        set s1 [expr {$n >= 1 && $t1 in {int double} ? [slot [expr {$n-1}] $t1] : ""}]
        set s2 [expr {$n >= 2 && $t2 in {int double} ? [slot [expr {$n-2}] $t2] : ""}]
        switch -- $op {
            push {
                set l [lindex $lits [lindex $a 0]]
                set c [::jitc::tcl::analyze::classify $l]
                if {[lindex $c 0] in {int double}} {
                    append body "  [slot $n [lindex $c 0]] = [clit [lindex $c 0] $l];\n"
                }
                if {[lindex $c 0] eq "int"} { set lastConst [list $n [expr {$l + 0}]] }
            }
            loadScalar {
                set v [lindex $a 0]
                append body "  [slot $n [dict get $localT $v]] = v$v;\n"
            }
            storeScalar { append body "  v[lindex $a 0] = $s1;\n" }
            incrScalarImm {
                lassign $a v k
                if {[dict exists $info incrInit $pc]} { append body "  v$v = 0;\n" }
                append body "  JT_ADD(v$v, v$v, [clit int $k], [label E_ovf]);\n  [slot $n int] = v$v;\n"
            }
            incrScalar {
                set v [lindex $a 0]
                if {[dict exists $info incrInit $pc]} { append body "  v$v = 0;\n" }
                append body "  JT_ADD(v$v, v$v, $s1, [label E_ovf]);\n  $s1 = v$v;\n"
            }
            pop - nop - startCommand - tryCvtToNumeric - uplus { }
            dup { append body "  [slot $n $t1] = $s1;\n" }
            jump { append body "  goto L[lindex $a 0];\n" }
            jumpTrue - jumpFalse {
                set c [expr {$t1 eq "int" ? "$s1 != 0" : "$s1 != 0.0"}]
                if {$op eq "jumpFalse"} { set c "!($c)" }
                append body "  if ($c) goto L[lindex $a 0];\n"
            }
            done {
                if {$ret eq "void" || $t1 ni {int double}} {
                    append body "  return TCL_OK;\n"
                } else {
                    append body "  *rv = [coerce $s1 $t1 $ret];\n  return TCL_OK;\n"
                }
            }
            uminus {
                if {$t1 eq "int"} { append body "  JT_NEG($s1, $s1, [label E_ovf]);\n" } \
                else { append body "  $s1 = -$s1;\n" }
            }
            not {
                set d [slot [expr {$n-1}] int]
                append body [expr {$t1 eq "int" ? "  $d = !$s1;\n" : "  $d = ($s1 == 0.0);\n"}]
            }
            bitnot { append body "  $s1 = ~$s1;\n" }
            invokeStk {
                set cnt [lindex $a 0]
                set base [expr {$n - $cnt}]
                set argv {}
                for {set k [expr {$base+1}]} {$k < $n} {incr k} {
                    lappend argv [list [slot $k [lindex $T $k]] [lindex $T $k]]
                }
                set res [dict get $calls $pc]
                if {[lindex $res 0] eq "mathfunc"} {
                    append body [Mathfunc [lindex $res 1] $argv $base]
                } else {
                    append body [Call [lindex $res 1] $argv $base $infos $procs]
                }
            }
            default {
                set bconst [expr {[llength $konst] && [lindex $konst 0] == $n-1 ? [lindex $konst 1] : ""}]
                append body [Binary $op $s2 $t2 $s1 $t1 [expr {$n-2}] $bconst]
            }
        }
    }

    # assemble
    set c "[typedProto $i $P $ret] {\n"
    set np [llength [dict get $P sig params]]
    dict for {v t} $localT {
        if {$t eq "none"} continue
        append c "  [ctype $t] v$v;\n"
    }
    for {set k 0} {$k < $np} {incr k} { append c "  v$k = p$k;\n" }
    dict for {name t} $used { append c "  [ctype $t] $name;\n" }
    append c $body
    foreach {lab fn} {E_ovf jt_err_overflow E_div0 jt_err_divzero E_dom jt_err_domain
                      E_nshift jt_err_negshift E_zpow jt_err_zeropow} {
        if {[dict exists $labels $lab]} { append c "$lab: return $fn\(interp);\n" }
    }
    append c "}\n\n"
    return $c
}

# k > 0 and a power of two -> log2(k), else -1
proc ::jitc::tcl::codegen::Log2 {k} {
    if {$k eq "" || $k <= 0 || ($k & ($k - 1)) != 0} { return -1 }
    set n 0; while {$k > 1} { set k [expr {$k >> 1}]; incr n }
    return $n
}

# bconst: value of b when it is an int literal pushed just before, else ""
proc ::jitc::tcl::codegen::Binary {op a ta b tb d {bconst ""}} {
    set rint [expr {$ta eq "int" && $tb eq "int"}]
    if {$rint && $op in {div mod} && [set lg [Log2 $bconst]] >= 0} {
        # floor division / modulo by 2^k: exact with arithmetic shift / mask
        set dst [slot $d int]
        if {$op eq "div"} { return "  $dst = $a >> $lg;\n" }
        return "  $dst = $a & [expr {$bconst - 1}]LL;\n"
    }
    set cmpop [dict getdef {lt < gt > le <= ge >= eq == neq !=} $op ""]
    if {$cmpop ne ""} {
        set dst [slot $d int]
        if {$ta eq $tb}      { return "  $dst = ($a $cmpop $b);\n" }
        if {$ta eq "int"}    { return "  $dst = (jt_cmp_id($a, $b) $cmpop 0);\n" }
        return "  $dst = (0 $cmpop jt_cmp_id($b, $a));\n"
    }
    if {$rint} {
        set dst [slot $d int]
        switch -- $op {
            add    { return "  JT_ADD($dst, $a, $b, [label E_ovf]);\n" }
            sub    { return "  JT_SUB($dst, $a, $b, [label E_ovf]);\n" }
            mult   { return "  JT_MUL($dst, $a, $b, [label E_ovf]);\n" }
            div    { return "  JT_IDIV($dst, $a, $b, [label E_div0], [label E_ovf]);\n" }
            mod    { return "  JT_IMOD($dst, $a, $b, [label E_div0]);\n" }
            expon  { return "  { int _st; Tcl_WideInt _r = jt_ipow($a, $b, &_st); if (_st == 1) goto [label E_ovf]; if (_st == 2) goto [label E_zpow]; $dst = _r; }\n" }
            bitand { return "  $dst = $a & $b;\n" }
            bitor  { return "  $dst = $a | $b;\n" }
            bitxor { return "  $dst = $a ^ $b;\n" }
            lshift { return "  JT_LSHIFT($dst, $a, $b, [label E_nshift], [label E_ovf]);\n" }
            rshift { return "  JT_RSHIFT($dst, $a, $b, [label E_nshift]);\n" }
        }
    }
    set dst [slot $d double]
    set A [coerce $a $ta double]; set B [coerce $b $tb double]
    switch -- $op {
        add   { return "  JT_DCHK($dst, $A + $B, [label E_dom]);\n" }
        sub   { return "  JT_DCHK($dst, $A - $B, [label E_dom]);\n" }
        mult  { return "  JT_DCHK($dst, $A * $B, [label E_dom]);\n" }
        div   { return "  JT_DCHK($dst, $A / $B, [label E_dom]);\n" }
        expon { return "  if ($A == 0.0 && $B < 0.0) goto [label E_zpow];\n  JT_DCHK($dst, pow($A, $B), [label E_dom]);\n" }
    }
    error "codegen: unhandled binary op $op ($ta, $tb)"
}

proc ::jitc::tcl::codegen::Mathfunc {fn argv base} {
    variable float1C; variable float2C
    lassign [lindex $argv 0] x tx
    switch -- $fn {
        double { return "  [slot $base double] = [coerce $x $tx double];\n" }
        int - entier {
            set d [slot $base int]
            if {$tx eq "int"} { return "  $d = $x;\n" }
            return "  if (!jt_d2w_ok($x)) goto [label E_ovf];\n  $d = (Tcl_WideInt)trunc($x);\n"
        }
        wide {
            set d [slot $base int]
            if {$tx eq "int"} { return "  $d = $x;\n" }
            return "  $d = jt_wide_of($x);\n"
        }
        round {
            set d [slot $base int]
            if {$tx eq "int"} { return "  $d = $x;\n" }
            return "  { double _r = round($x); if (!jt_d2w_ok(_r)) goto [label E_ovf]; $d = (Tcl_WideInt)_r; }\n"
        }
        bool { return "  [slot $base int] = [coerce $x $tx bool];\n" }
        abs {
            set d [slot $base $tx]
            if {$tx eq "int"} { return "  if ($x == JT_WMIN) goto [label E_ovf];\n  $d = $x < 0 ? -$x : $x;\n" }
            return "  $d = fabs($x);\n"
        }
        min - max {
            set t [lindex $argv 0 1]
            set d [slot $base $t]
            set op [expr {$fn eq "min" ? "<" : ">"}]
            # evaluate into a temporary: dst slot may alias an argument
            set c "  { [ctype $t] _m = $x;"
            foreach av [lrange $argv 1 end] {
                lassign $av y
                append c " if ($y $op _m) _m = $y;"
            }
            return "$c $d = _m; }\n"
        }
    }
    if {[dict exists $float1C $fn]} {
        return "  JT_DCHK([slot $base double], [dict get $float1C $fn]([coerce $x $tx double]), [label E_dom]);\n"
    }
    if {[dict exists $float2C $fn]} {
        lassign [lindex $argv 1] y ty
        return "  JT_DCHK([slot $base double], [dict get $float2C $fn]([coerce $x $tx double], [coerce $y $ty double]), [label E_dom]);\n"
    }
    error "codegen: math function $fn"
}

proc ::jitc::tcl::codegen::Call {target argv base infos procs} {
    set TP [dict get $procs $target]
    set ti [dict get $TP idx]
    set ret [dict get $infos $target ret]
    set cargs [list interp]
    if {$ret ne "void"} { lappend cargs &_r }
    set k 0
    foreach p [dict get $TP sig params] {
        set pt [dict get $p type]
        if {$k < [llength $argv]} {
            lassign [lindex $argv $k] e t
            lappend cargs [coerce $e $t [expr {$pt eq "bool" ? "bool" : $pt}]]
        } else {
            lappend cargs [DefaultC $p]
        }
        incr k
    }
    set c "  { int _rc;"
    if {$ret ne "void"} { append c " [ctype $ret] _r;" }
    append c "\n    if (++jt_depth > JT_MAX_DEPTH) { jt_depth--; return jt_err_depth(interp); }\n"
    append c "    _rc = JT$ti\([::join $cargs {, }]); jt_depth--;\n"
    append c "    if (_rc != TCL_OK) return TCL_ERROR;\n"
    if {$ret ne "void"} {
        set vt [expr {$ret eq "bool" ? "int" : $ret}]
        append c "    [slot $base $vt] = _r;\n"
    }
    append c "  }\n"
    return $c
}

proc ::jitc::tcl::codegen::DefaultC {p} {
    set d [dict get $p default]
    switch -- [dict get $p type] {
        int    { return [clit int $d] }
        double { return [clit double $d] }
        bool   { return [expr {$d ? "1LL" : "0LL"}] }
    }
}

# Tcl_ObjCmdProc wrapper
proc ::jitc::tcl::codegen::entry {i P ret} {
    set params [dict get $P sig params]
    set np [llength $params]
    set req 0; set usage {}
    foreach p $params {
        if {[dict get $p hasDefault]} { lappend usage "?[dict get $p name]?" } else { incr req; lappend usage [dict get $p name] }
    }
    set c "int JTC$i\(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv\[\]) {\n  (void)cd;\n"
    append c "  if (objc < [expr {$req+1}] || objc > [expr {$np+1}]) { Tcl_WrongNumArgs(interp, 1, objv, \"[::join $usage { }]\"); return TCL_ERROR; }\n"
    set k 0; set cargs [list interp]
    if {$ret ne "void"} { append c "  [ctype $ret] r;\n"; lappend cargs &r }
    foreach p $params {
        set t [dict get $p type]
        set o "objv\[[expr {$k+1}]\]"
        append c "  [ctype $t] a$k;\n"
        set conv [switch -- $t {
            int    { format {if (Tcl_GetWideIntFromObj(interp, %s, &a%d) != TCL_OK) return TCL_ERROR;} $o $k }
            double { format {if (Tcl_GetDoubleFromObj(interp, %s, &a%d) != TCL_OK) return TCL_ERROR;} $o $k }
            bool   { format {{ int _b; if (Tcl_GetBooleanFromObj(interp, %s, &_b) != TCL_OK) return TCL_ERROR; a%d = _b; }} $o $k }
        }]
        if {[dict get $p hasDefault]} {
            append c "  if (objc > [expr {$k+1}]) { $conv } else { a$k = [DefaultC $p]; }\n"
        } else {
            append c "  $conv\n"
        }
        lappend cargs a$k
        incr k
    }
    append c "  if (JT$i\([::join $cargs {, }]) != TCL_OK) return TCL_ERROR;\n"
    switch -- $ret {
        void   { append c "  Tcl_ResetResult(interp);\n" }
        double { append c "  Tcl_SetObjResult(interp, Tcl_NewDoubleObj(r));\n" }
        bool   { append c "  Tcl_SetObjResult(interp, Tcl_NewWideIntObj(r != 0));\n" }
        default { append c "  Tcl_SetObjResult(interp, Tcl_NewWideIntObj(r));\n" }
    }
    append c "  return TCL_OK;\n}\n\n"
    return $c
}

# procs: fq -> P (with idx); infos: fq -> analysis
proc ::jitc::tcl::codegen::module {procs infos} {
    set c "/* generated by jitc::tcl */\n"
    dict for {fq P} $procs {
        append c "/* $fq */\n[typedProto [dict get $P idx] $P [dict get $infos $fq ret]];\n"
    }
    append c "\n"
    dict for {fq P} $procs {
        set i [dict get $P idx]
        append c "/* ---- $fq ---- */\n"
        append c [proc1 $i $P [dict get $infos $fq] $infos $procs]
        append c [entry $i $P [dict get $infos $fq ret]]
    }
    return $c
}
