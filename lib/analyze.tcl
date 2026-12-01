# analyze.tcl -- type inference and subset checking (phase 1)
#
# Abstract interpretation of the bytecode.  Abstract values on the operand
# stack are:
#   {int} {double}   typed numeric values
#   {none}           not known yet (bottom; used while return types of
#                    recursive / mutually recursive procs are being inferred)
#   {lit S}          a non-numeric literal (only usable as a command name,
#                    as the "" result of an if/else that is popped, or "" at done)
#
# Every local variable has exactly ONE type for the whole proc.  Mixing int
# and double in the same variable is a compile error (write 0.0 instead of
# 0): this keeps the C code free of representation changes and avoids silent
# divergence from Tcl (int vs float division, string forms).
#
# Phase 1 subset: int/double/bool values, local scalars, expr operators,
# if/while/for (break/continue compiled to jumps), return, math functions,
# calls to jit::procs of the same module.

namespace eval ::jitc::tcl::analyze {
    variable intOnly  {mod bitand bitor bitxor lshift rshift}
    variable arith    {add sub mult div expon}
    variable compare  {lt gt le ge eq neq}
    variable float1   {sqrt exp log log10 sin cos tan asin acos atan sinh cosh tanh floor ceil}
    variable float2   {pow atan2 fmod hypot}
    variable friendly {
        foreach_start "foreach (planned for phase 2: lists/strings)"
        streq "string comparison eq/ne (phase 2: strings)"
        strneq "string comparison eq/ne (phase 2: strings)"
        listIn "in/ni operators (phase 2: lists)"
        listNotIn "in/ni operators (phase 2: lists)"
        strcat "string concatenation (phase 2: strings)"
        strlen "string length (phase 2: strings)"
        strindex "string index (phase 2: strings)"
        lappendScalar "lappend (phase 2: lists)"
        listLength "llength (phase 2: lists)"
        returnImm "return with options"
        returnStk "return with options"
        beginCatch "catch/try"
        break "break outside a loop"
        continue "continue outside a loop"
        loadStk "variable access by computed name"
        storeStk "variable access by computed name"
        loadArray "arrays"
        storeArray "arrays"
        upvar "upvar"
        nsupvar "namespace upvar"
        variable "variable"
        yield "yield"
    }
}

proc ::jitc::tcl::analyze::Err {P pc msg} {
    set where [expr {$pc < 0 ? {} : [::jitc::tcl::frontend::where [dict get $P bc] {*}$pc]}]
    set text "jit::proc [dict get $P fq]: $msg"
    if {[llength $where]} {
        lassign $where line script
        if {[string length $script] > 70} { set script "[string range $script 0 66]..." }
        append text "\n    at line $line: $script"
    }
    return -code error -level 2 -errorcode {JITC TCL COMPILE} $text
}

# literal -> abstract value
proc ::jitc::tcl::analyze::classify {s} {
    if {[string is wideinteger -strict $s]} { return {int} }
    if {[string is entier -strict $s]}      { return [list big $s] }
    if {[string is double -strict $s] && ![string match -nocase *nan* $s]} { return {double} }
    return [list lit $s]
}

proc ::jitc::tcl::analyze::join {P pc a b what} {
    if {$a eq $b} { return $a }
    if {[lindex $a 0] eq "none"} { return $b }
    if {[lindex $b 0] eq "none"} { return $a }
    set ta [lindex $a 0]; set tb [lindex $b 0]
    # values of different kinds meeting at a merge (e.g. the result of an if
    # without else: "" on one path, a number on the other) can only be popped
    if {"lit" in [list $ta $tb] || "junk" in [list $ta $tb]} { return {junk} }
    Err $P $pc "$what mixes int and double (use a double literal such as 0.0 to make it double everywhere)"
}

proc ::jitc::tcl::analyze::Show {v} {
    if {[lindex $v 0] eq "lit"} { return "\"[lindex $v 1]\"" }
    return [lindex $v 0]
}

proc ::jitc::tcl::analyze::needNum {P pc v what} {
    switch -- [lindex $v 0] {
        int - double - none { return [lindex $v 0] }
        big { Err $P $pc "integer literal [lindex $v 1] does not fit in 64 bits" }
        junk { Err $P $pc "$what: value has different kinds on different paths (e.g. if without else)" }
        default { Err $P $pc "$what: non-numeric value [Show $v] (phase 1 supports int, double and bool only)" }
    }
}

proc ::jitc::tcl::analyze::needInt {P pc v what} {
    set t [needNum $P $pc $v $what]
    if {$t eq "double"} { Err $P $pc "$what requires integer operands (got double)" }
    return $t
}

# map a declared signature type to the internal value type
proc ::jitc::tcl::analyze::vtype {t} {
    switch -- $t { bool { return int } default { return $t } }
}

# Resolve a command name used in an invokeStk
#   -> {mathfunc NAME} | {call FQ} | error
proc ::jitc::tcl::analyze::resolve {P pc name registry} {
    if {[regexp {^(?:::)?tcl::mathfunc::(\w+)$} $name -> fn]} { return [list mathfunc $fn] }
    set ns [dict get $P ns]
    if {[string match ::* $name]} {
        set cands [list $name]
    } else {
        set cands [list [expr {$ns eq "::" ? "::$name" : "${ns}::$name"}] "::$name"]
    }
    if {[lindex $cands 0] eq [lindex $cands end]} { set cands [lrange $cands 0 0] }
    foreach c $cands {
        if {[dict exists $registry $c]} {
            if {[dict get $registry $c module] ne [dict get $P module]} {
                Err $P $pc "call to jit::proc $c of another module ([dict get $registry $c module]); cross-module calls arrive in phase 3"
            }
            return [list call $c]
        }
        if {[llength [info commands $c]]} {
            Err $P $pc "call to \"$name\", which is not a jit::proc; calls out to Tcl arrive in phase 3"
        }
    }
    Err $P $pc "call to unknown command \"$name\""
}

proc ::jitc::tcl::analyze::mathfunc {P pc fn argv} {
    variable float1; variable float2
    set types [lmap a $argv {needNum $P $pc $a "argument of ${fn}()"}]
    set n [llength $types]
    set arity [expr {
        $fn in {min max} ? "1+" :
        $fn in $float2 ? 2 : 1}]
    if {($arity eq "1+" && $n < 1) || ($arity ne "1+" && $n != $arity)} {
        Err $P $pc "wrong # args to math function ${fn}() (expected $arity, got $n)"
    }
    set t [lindex $types 0]
    switch -- $fn {
        double { return {double} }
        int - entier - wide - round - bool { return {int} }
        abs { return [list $t] }
        min - max {
            set r none
            foreach a $types {
                if {$a eq "none"} continue
                if {$r ne "none" && $a ne $r} { Err $P $pc "${fn}() with mixed int and double arguments (convert explicitly with double())" }
                set r $a
            }
            return [list $r]
        }
        default {
            if {$fn in $float1 || $fn in $float2} { return {double} }
            Err $P $pc "math function ${fn}() is not supported in phase 1"
        }
    }
}

# Analyse one proc once.  Returns dict:
#   localT  idx -> int|double|none
#   states  pc -> {stack assigned}   (reachable pcs only)
#   calls   pc -> {mathfunc fn} | {call fq}
#   incrInit pcs where an incr creates the variable
#   rets    list of returned types (int|double|void|none)
#   targets jump target pcs
proc ::jitc::tcl::analyze::once {P localT registry retTypes} {
    variable intOnly; variable arith; variable compare; variable friendly
    set bc [dict get $P bc]
    set ops [::jitc::tcl::frontend::supported]
    set lits [dict get $bc lits]

    set byPc {}; set next {}; set prev ""
    foreach {pc op a} [dict get $bc ins] {
        dict set byPc $pc [list $op $a]
        if {$prev ne ""} { dict set next $prev $pc }
        set prev $pc
    }
    set nparams [llength [dict get $P sig params]]
    set assigned0 {}
    for {set i 0} {$i < $nparams} {incr i} { dict set assigned0 $i 1 }

    set states [dict create 0 [list {} $assigned0]]
    set work {0}
    set calls {}; set incrInit {}; set rets {}; set targets {}
    set changed 0

    while {[llength $work]} {
        set work [lassign $work pc]
        lassign [dict get $states $pc] stack assigned
        lassign [dict get $byPc $pc] op a
        if {$op ni $ops} {
            if {[dict exists $friendly $op]} {
                Err $P $pc "[dict get $friendly $op] is not supported yet"
            }
            Err $P $pc "bytecode operation \"$op\" is outside the phase 1 subset"
        }
        set succ [expr {[dict exists $next $pc] ? [list [dict get $next $pc]] : {}}]
        set top [lindex $stack end]
        switch -- $op {
            push {
                lappend stack [classify [lindex $lits [lindex $a 0]]]
            }
            loadScalar {
                set v [lindex $a 0]
                if {![dict exists $assigned $v]} {
                    Err $P $pc "can't read \"[VarName $P $v]\": variable may be unset here (jit::proc variables must be set before use)"
                }
                lappend stack [list [dict get $localT $v]]
            }
            storeScalar {
                set v [lindex $a 0]
                set t [needNum $P $pc $top "assignment to \"[VarName $P $v]\""]
                set old [dict get $localT $v]
                set new [lindex [join $P $pc [list $old] [list $t] "variable \"[VarName $P $v]\""] 0]
                if {$new ne $old} { dict set localT $v $new; set changed 1 }
                dict set assigned $v 1
            }
            incrScalarImm - incrScalar {
                set v [lindex $a 0]
                if {$op eq "incrScalar"} {
                    needInt $P $pc $top "incr amount"
                    set stack [lrange $stack 0 end-1]
                }
                if {[dict get $localT $v] eq "double"} {
                    Err $P $pc "incr requires an integer variable, \"[VarName $P $v]\" is double"
                }
                if {![dict exists $assigned $v]} { dict set incrInit $pc 1 }
                if {[dict get $localT $v] ne "int"} { dict set localT $v int; set changed 1 }
                dict set assigned $v 1
                lappend stack {int}
            }
            pop { set stack [lrange $stack 0 end-1] }
            dup { lappend stack $top }
            nop - startCommand { }
            tryCvtToNumeric - uplus { needNum $P $pc $top "numeric conversion" }
            jump { set succ [list [lindex $a 0]]; dict set targets [lindex $a 0] 1 }
            jumpTrue - jumpFalse {
                needNum $P $pc $top "condition"
                set stack [lrange $stack 0 end-1]
                lappend succ [lindex $a 0]; dict set targets [lindex $a 0] 1
            }
            done {
                set succ {}
                switch -- [lindex $top 0] {
                    int - double - none { lappend rets [lindex $top 0] }
                    lit {
                        if {[lindex $top 1] ne ""} { Err $P $pc "returns non-numeric value [Show $top]" }
                        lappend rets void
                    }
                    junk { Err $P $pc "returns a number on some paths and nothing on others" }
                    default { needNum $P $pc $top "return value" }
                }
            }
            uminus { set stack [lreplace $stack end end [list [needNum $P $pc $top "unary minus"]]] }
            not    { needNum $P $pc $top "!"; set stack [lreplace $stack end end {int}] }
            bitnot { set stack [lreplace $stack end end [list [needInt $P $pc $top "~"]]] }
            invokeStk {
                set n [lindex $a 0]
                set words [lrange $stack end-[expr {$n-1}] end]
                set stack [lrange $stack 0 end-$n]
                set cmd [lindex $words 0]
                if {[lindex $cmd 0] ne "lit"} { Err $P $pc "command name must be a literal" }
                set res [resolve $P $pc [lindex $cmd 1] $registry]
                dict set calls $pc $res
                if {[lindex $res 0] eq "mathfunc"} {
                    lappend stack [mathfunc $P $pc [lindex $res 1] [lrange $words 1 end]]
                } else {
                    lappend stack [CallType $P $pc [lindex $res 1] [lrange $words 1 end] $registry $retTypes]
                }
            }
            default {
                # binary operators
                set b $top; set x [lindex $stack end-1]
                set stack [lrange $stack 0 end-2]
                if {$op in $intOnly} {
                    set ta [needInt $P $pc $x "operator [OpName $op]"]
                    set tb [needInt $P $pc $b "operator [OpName $op]"]
                    lappend stack [expr {"none" in [list $ta $tb] ? {none} : {int}}]
                } elseif {$op in $arith} {
                    set ta [needNum $P $pc $x "operator [OpName $op]"]
                    set tb [needNum $P $pc $b "operator [OpName $op]"]
                    if {"none" in [list $ta $tb]} { lappend stack {none} } \
                    elseif {$ta eq "int" && $tb eq "int"} { lappend stack {int} } \
                    else { lappend stack {double} }
                } elseif {$op in $compare} {
                    needNum $P $pc $x "operator [OpName $op]"; needNum $P $pc $b "operator [OpName $op]"
                    lappend stack {int}
                } else {
                    Err $P $pc "bytecode operation \"$op\" is not handled"
                }
            }
        }
        foreach s $succ {
            if {![dict exists $states $s]} {
                dict set states $s [list $stack $assigned]; lappend work $s; continue
            }
            lassign [dict get $states $s] ostack oassigned
            if {[llength $ostack] != [llength $stack]} { Err $P $s "inconsistent stack depth at merge" }
            set nstack [lmap p $ostack q $stack {join $P $s $p $q "value"}]
            set nassigned [dict filter $oassigned script {k v} {dict exists $assigned $k}]
            if {$nstack ne $ostack || [dict size $nassigned] != [dict size $oassigned]} {
                dict set states $s [list $nstack $nassigned]
                if {$s ni $work} { lappend work $s }
            }
        }
    }
    dict create localT $localT states $states calls $calls incrInit $incrInit \
        rets $rets targets $targets changed $changed
}

proc ::jitc::tcl::analyze::CallType {P pc target argv registry retTypes} {
    set T [dict get $registry $target]
    set params [dict get $T sig params]
    set n [llength $argv]
    set req [llength [lmap p $params {if {[dict get $p hasDefault]} continue; set p}]]
    if {$n < $req || $n > [llength $params]} {
        Err $P $pc "wrong # args in call to $target (expected [expr {$req == [llength $params] ? $req : "$req..[llength $params]"}], got $n)"
    }
    foreach v $argv p $params {
        if {$v eq ""} break
        set t [needNum $P $pc $v "argument \"[dict get $p name]\" of $target"]
        if {[dict get $p type] eq "int" && $t eq "double"} {
            Err $P $pc "argument \"[dict get $p name]\" of $target is int, got double"
        }
    }
    set rt [dict get $retTypes $target]
    switch -- $rt { void { return [list lit ""] } bool { return {int} } default { return [list $rt] } }
}

proc ::jitc::tcl::analyze::VarName {P idx} {
    dict get [lindex [dict get $P bc vars] $idx] name
}

proc ::jitc::tcl::analyze::OpName {op} {
    dict getdef {add + sub - mult * div / mod % expon ** bitand & bitor | bitxor ^
        lshift << rshift >> lt < gt > le <= ge >= eq == neq !=} $op $op
}

# Check what only needs to be checked once per proc
proc ::jitc::tcl::analyze::precheck {P} {
    set bc [dict get $P bc]
    foreach e [dict get $bc exceptions] {
        if {[dict get $e type] ne "loop"} {
            Err $P [list [dict get $e from] enclosing] "catch/try is not supported yet"
        }
    }
    set i 0
    foreach v [dict get $bc vars] {
        if {"scalar" ni [dict get $v flags]} {
            Err $P -1 "variable \"[dict get $v name]\" is not a scalar (arrays are not supported)"
        }
        incr i
    }
    if {[dict get $P sig variadic]} { Err $P -1 "\"args\" is not supported in phase 1" }
    foreach p [dict get $P sig params] {
        if {[dict get $p type] ni {int double bool}} {
            Err $P -1 "parameter \"[dict get $p name]\" needs a type: int, double or bool (got [dict get $p type])"
        }
    }
    if {[dict get $P sig ret] ni {int double bool void obj}} {
        Err $P -1 "return type [dict get $P sig ret] is not supported in phase 1 (int, double, bool, void)"
    }
}

# Analyse all procs of a module.
#   procs: fq -> P (dict with fq sig bc ns module)
# Returns fq -> info (once's dict plus localT final, ret)
proc ::jitc::tcl::analyze::module {procs registry} {
    set retTypes {}
    dict for {fq P} $procs {
        precheck $P
        set r [dict get $P sig ret]
        dict set retTypes $fq [expr {$r eq "obj" ? "none" : $r}]
    }
    set localTs {}
    dict for {fq P} $procs {
        set lt {}
        set i 0
        foreach v [dict get $P bc vars] {
            if {$i < [llength [dict get $P sig params]]} {
                dict set lt $i [vtype [dict get [lindex [dict get $P sig params] $i] type]]
            } else { dict set lt $i none }
            incr i
        }
        dict set localTs $fq $lt
    }
    # fixpoint over local types (per proc) and inferred return types (module)
    for {set iter 0} {$iter < 50} {incr iter} {
        set moduleChanged 0
        set infos {}
        dict for {fq P} $procs {
            set lt [dict get $localTs $fq]
            for {set k 0} {$k < 50} {incr k} {
                set info [once $P $lt $registry $retTypes]
                if {![dict get $info changed]} break
                set lt [dict get $info localT]
            }
            dict set localTs $fq $lt
            dict set infos $fq $info
            if {[dict get $P sig ret] eq "obj"} {
                set r none
                foreach t [dict get $info rets] {
                    if {$t eq "none"} continue
                    if {$r eq "none"} { set r $t; continue }
                    if {$r ne $t} {
                        if {"void" in [list $r $t]} {
                            Err $P -1 "returns a value on some paths and nothing on others; declare the return type"
                        }
                        Err $P -1 "returns both int and double; declare the return type as double (-> double)"
                    }
                }
                if {$r ne [dict get $retTypes $fq]} { dict set retTypes $fq $r; set moduleChanged 1 }
            }
        }
        if {!$moduleChanged} break
    }
    # final validation
    dict for {fq P} $procs {
        set info [dict get $infos $fq]
        set ret [dict get $retTypes $fq]
        if {$ret eq "none"} { Err $P -1 "cannot infer the return type; declare it" }
        dict for {v t} [dict get $info localT] {
            if {$t eq "none" && [Used $info $v]} {
                Err $P -1 "cannot infer the type of variable \"[VarName $P $v]\""
            }
        }
        foreach t [dict get $info rets] {
            if {$t eq "none"} continue
            switch -- $ret {
                int { if {$t ne "int"} { Err $P -1 "declared to return int but returns $t" } }
                double - bool { if {$t eq "void"} { Err $P -1 "declared to return $ret but returns nothing on some path" } }
            }
        }
        dict set info ret $ret
        dict set infos $fq $info
    }
    return $infos
}

proc ::jitc::tcl::analyze::Used {info v} {
    dict for {pc st} [dict get $info states] {
        if {[dict exists [lindex $st 1] $v]} { return 1 }
    }
    return 0
}
