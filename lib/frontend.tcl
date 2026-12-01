# frontend.tcl -- Tcl bytecode loader (tcl::unsupported::getbytecode)
#
# The bytecode format is unsupported API and changes between Tcl versions,
# so everything version specific lives here.  The rest of the compiler sees
# normalised instructions:  {pc op argList}
#   op   : opcode name without its operand-width suffix (push1/push4 -> push,
#          incrScalar1Imm -> incrScalarImm, jumpTrue4 -> jumpTrue, ...)
#   args : literal / local indexes as integers, jump targets as absolute pcs

namespace eval ::jitc::tcl::frontend {
    # Opcodes understood by the analyser on Tcl 9.0.  Anything else is
    # reported as outside the subset.
    variable supported90 {
        push loadScalar storeScalar incrScalarImm incrScalar pop dup over reverse nop
        startCommand jump jumpTrue jumpFalse jumpTable done returnImm invokeStk
        add sub mult div mod expon uminus uplus not bitnot
        bitand bitor bitxor lshift rshift
        lt gt le ge eq neq tryCvtToNumeric
        streq strneq strcmp strlen strindex strrange strrangeImm strcat strclass
        strfind strrfind strmatch strcaseLower strcaseUpper strcaseTitle
        appendScalar lappendScalar lappendList
        list listLength listIndex listIndexImm listRangeImm listIn listNotIn
        foreach_start foreach_step foreach_end
    }
}

proc ::jitc::tcl::frontend::supported {} {
    variable supported90
    if {[package vsatisfies [info tclversion] 9.0-9.1]} { return $supported90 }
    return -code error -errorcode {JITC TCL UNSUPPORTED VERSION} \
        "jitc::tcl: Tcl [info patchlevel] is not supported yet (bytecode front-end exists for 9.0)"
}

# Load the bytecode of a body compiled as a lambda in namespace $ns (same
# compilation as a proc body, without defining any helper command).
proc ::jitc::tcl::frontend::load {arglist body ns} {
    supported
    set d [tcl::unsupported::getbytecode lambda [list $arglist $body $ns]]
    set ins {}
    dict for {pc i} [dict get $d instructions] {
        set op [lindex $i 0]
        regsub {^(.*[a-zA-Z_])(1|4)(Imm)?$} $op {\1\3} op
        set args {}
        foreach a [lrange $i 1 end] {
            switch -regexp -matchvar m -- $a {
                {^[@%?](\d+)$}  {lappend args [lindex $m 1]}
                {^pc (\d+)$}    {lappend args [lindex $m 1]}
                default         {lappend args $a}
            }
        }
        lappend ins $pc $op $args
    }
    set vars {}
    foreach v [dict get $d variables] {
        lassign $v flags name
        lappend vars [dict create name $name flags $flags]
    }
    # command map for error messages: innermost command wins
    set cmds {}
    foreach c [dict get $d commands] {
        lappend cmds [list [dict get $c codefrom] [dict get $c codeto] \
            [dict get $c scriptfrom] [dict get $c script]]
    }
    dict create ins $ins lits [dict get $d literals] vars $vars \
        exceptions [dict get $d exception] cmds $cmds body $body \
        aux [dict get $d auxiliary]
}

# Source context of a pc: {line script} (line is 1-based within the body)
proc ::jitc::tcl::frontend::where {bc pc {mode inner}} {
    # mode "enclosing": the command must start strictly before pc (used for
    # catch ranges, whose first pc is the first command of the caught script)
    set best ""; set bestLen inf
    foreach c [dict get $bc cmds] {
        lassign $c from to sfrom script
        if {$mode eq "enclosing" && $from >= $pc} continue
        if {$pc >= $from && $pc <= $to && ($to - $from) < $bestLen} {
            set best $c; set bestLen [expr {$to - $from}]
        }
    }
    if {$best eq ""} { return {} }
    lassign $best from to sfrom script
    set line [expr {[regexp -all \n [string range [dict get $bc body] 0 $sfrom-1]] + 1}]
    list $line [string trim $script]
}
