# ffi.tcl -- calling C functions of other libraries (design.md §44)
#
#   tjit::clib NAME PATHS            load a shared library (the first of
#                                    PATHS that loads) under NAME
#   tjit::cfunc LIB CNAME PARAMS ?RET?
#   tjit::cfunc LIB {CNAME TCLNAME} PARAMS ?RET?
#                                    declare a C function of LIB: a command
#                                    TCLNAME (default CNAME) in the current
#                                    namespace, and a direct C call from
#                                    tjit::procs
#
# PARAMS: {name:type ...}, a parameter name:type:out is an output: the
# caller passes a variable name, the C function gets a pointer to a
# temporary, whose value is put in the variable after the call.
#
# Types: int uint long ulong int8 uint8 int16 uint16 int32 uint32 int64
# uint64 size_t intptr (integers, range-checked), float double, string
# (const char *, in), bytes (const unsigned char *, a byte array, in),
# pointer and pointer.TAG (void *, as "0xADDR^TAG"); RET may also be void.

namespace eval ::tjit::ffi {
    variable libs {}      ;# name -> handle
    variable funcs {}     ;# id -> dict {lib cname addr params ret}
    variable byName {}    ;# fq command (and ::tjit::ffi::f<id>) -> id
    variable seq 0
    # type -> {C type, kind: int double string bytes pointer void}
    variable types {
        int     {int int}               uint    {{unsigned int} int}
        long    {long int}              ulong   {{unsigned long} int}
        int8    {{signed char} int}     uint8   {{unsigned char} int}
        int16   {short int}             uint16  {{unsigned short} int}
        int32   {int int}               uint32  {{unsigned int} int}
        int64   {{long long} int}       uint64  {{unsigned long long} int}
        size_t  {size_t int}            intptr  {ptrdiff_t int}
        float   {float double}          double  {double double}
        string  {{const char *} string} bytes   {{const unsigned char *} bytes}
        pointer {{void *} pointer}      void    {void void}
    }
}

# type -> dict {ctype kind tag}
proc ::tjit::ffi::Type {t what} {
    variable types
    set tag ""
    if {[regexp {^pointer\.(\w+)$} $t -> tag]} { set t pointer }
    if {![dict exists $types $t]} {
        return -code error -errorcode {TJIT FFI TYPE} "unknown C type \"$t\" for $what"
    }
    lassign [dict get $types $t] ctype kind
    dict create ctype $ctype kind $kind tag $tag
}

proc ::tjit::clib {name paths} {
    variable ::tjit::ffi::libs
    if {[info commands ::jtmir::dlopen] eq ""} {
        return -code error -errorcode {TJIT FFI BACKEND} "tjit::clib needs libjtmir (the mir backend)"
    }
    set errs {}
    foreach p $paths {
        if {![catch {::jtmir::dlopen $p} h]} {
            dict set libs $name $h
            return $p
        }
        lappend errs $h
    }
    return -code error -errorcode {TJIT FFI LOAD} "tjit::clib $name: [join $errs {; }]"
}

proc ::tjit::cfunc {lib names params {ret void}} {
    variable ::tjit::ffi::libs; variable ::tjit::ffi::funcs
    variable ::tjit::ffi::byName; variable ::tjit::ffi::seq
    if {![dict exists $libs $lib]} {
        return -code error -errorcode {TJIT FFI LIB} "unknown C library \"$lib\" (tjit::clib)"
    }
    lassign $names cname tclname
    if {$tclname eq ""} { set tclname $cname }
    set addr [::jtmir::dlsym [dict get $libs $lib] $cname]
    set ps {}
    foreach p $params {
        set parts [split $p :]
        lassign $parts pn pt dir
        if {[llength $parts] < 2 || [llength $parts] > 3 || $pn eq "" || ($dir ne "" && $dir ne "out")} {
            return -code error -errorcode {TJIT FFI PARAM} "bad parameter \"$p\" of $cname: name:type or name:type:out"
        }
        set d [::tjit::ffi::Type $pt "parameter $pn of $cname"]
        if {[dict get $d kind] eq "void"} {
            return -code error -errorcode {TJIT FFI TYPE} "parameter $pn of $cname cannot be void"
        }
        if {$dir eq "out" && [dict get $d kind] ni {int double pointer}} {
            return -code error -errorcode {TJIT FFI TYPE} "output parameter $pn of $cname must be a number or a pointer"
        }
        lappend ps [dict merge $d [dict create name $pn out [expr {$dir eq "out"}]]]
    }
    set rd [::tjit::ffi::Type $ret "the result of $cname"]
    if {[dict get $rd kind] eq "bytes"} {
        return -code error -errorcode {TJIT FFI TYPE} "the result of $cname cannot be bytes"
    }
    set id [incr seq]
    dict set funcs $id [dict create lib $lib cname $cname addr $addr params $ps ret $rd]
    # the command, in the caller's namespace: a tjit::proc whose body is the
    # direct call (its entry converts the arguments)
    set ns [uplevel 1 {namespace current}]
    set fq [expr {[string match ::* $tclname] ? $tclname : ($ns eq "::" ? "::$tclname" : "${ns}::$tclname")}]
    dict set byName $fq $id
    dict set byName ::tjit::ffi::f$id $id
    set wparams {}; set call [list ::tjit::ffi::f$id]; set pre ""; set postset ""
    foreach p $ps {
        set pn [dict get $p name]
        if {[dict get $p out]} {
            lappend wparams $pn
            append pre "upvar 1 \$$pn __out_$pn\n"
            lappend call __tmp_$pn
            append postset "set __out_$pn \$__tmp_$pn\n"
        } else {
            set tt [dict get {int int double double string string bytes bytes pointer ""} [dict get $p kind]]
            lappend wparams [expr {$tt eq "" ? $pn : "$pn:$tt"}]
            lappend call "\$$pn"
        }
    }
    set body "$pre"
    if {$postset eq ""} {
        append body [join $call " "]
    } else {
        append body "set __r \[[join $call " "]\]\n$postset" "return \$__r"
    }
    set wret [dict get {int int double double string {} pointer {} void {}} [dict get $rd kind]]
    ::tjit::Define $ns $fq $wparams {*}[expr {$wret eq "" ? "" : [list $wret]}] $body
    return $fq
}

# C symbol of a declared function in generated code
proc ::tjit::ffi::Sym {id} { return jtf_$id }

# -externs for jtmir::compile: every declared function's address
proc ::tjit::ffi::Externs {} {
    variable funcs
    set e {}
    dict for {id f} $funcs { dict set e jtf_$id [dict get $f addr] }
    return $e
}

# what the compile cache must see change: the declarations, without the
# addresses (they change with every process)
proc ::tjit::ffi::Signature {} {
    variable funcs; variable byName
    set s {}
    dict for {id f} $funcs { dict set s $id [dict remove $f addr] }
    list $s $byName
}

# the C prototype of a declared function, for the generated code
proc ::tjit::ffi::Proto {id} {
    variable funcs
    set f [dict get $funcs $id]
    set args [lmap p [dict get $f params] {
        expr {[dict get $p out] ? "[dict get $p ctype] *" : [dict get $p ctype]}
    }]
    if {![llength $args]} { set args void }
    return "extern [dict get $f ret ctype] jtf_$id\([join $args {, }]);"
}
