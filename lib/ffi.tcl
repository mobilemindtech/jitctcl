# ffi.tcl -- calling C functions of other libraries (design.md §44-45)
#
#   tjit::clib NAME PATHS            load a shared library (the first of
#                                    PATHS that loads) under NAME
#   tjit::cfunc LIB CNAME PARAMS ?RET?
#   tjit::cfunc LIB {CNAME TCLNAME} PARAMS ?RET?
#                                    declare a C function of LIB: a command
#                                    TCLNAME (default CNAME) in the current
#                                    namespace, and a direct C call from
#                                    tjit::procs
#   tjit::cstruct NAME FIELDS        declare a C struct: a command NAME
#                                    (new, free, get, set, size)
#   tjit::ccallback NAME PARAMS ?RET? ?DEFAULT?
#                                    declare a callback type: a parameter
#                                    callback.NAME takes a command prefix
#   tjit::pointer register|unregister|registered PTR ?TAG?
#
# A parameter is name:type with annotations name:type:ann...:
#   out     the caller passes a variable name; the variable gets the value
#   inout   the same, and the variable's value goes in
#   dispose (pointer) the pointer is unregistered after the call
#   nullok  (pointer.TAG) NULL is accepted
# The last parameter may be "...": a variadic function; the extra arguments
# are pairs TYPE VALUE.
#
# Types: int uint long ulong int8 uint8 int16 uint16 int32 uint32 int64
# uint64 size_t intptr (integers, range-checked), float double, string
# (const char *), bytes (a byte array, in), bytes[LEN] (a byte buffer,
# out/inout), T[] T[LEN] (arrays of numbers, strings or pointers, as lists),
# pointer, pointer.TAG ("0xADDR^TAG"), struct.NAME (a pointer to a struct,
# as a dict; a struct by value as a result), callback.NAME, void (result).
# LEN: a number or the name of another (integer) parameter.

namespace eval ::tjit::ffi {
    variable libs {}      ;# name -> handle
    variable funcs {}     ;# id -> dict {lib cname addr params ret variadic}
    variable byName {}    ;# fq command (and ::tjit::ffi::f<id>) -> id
    variable structs {}   ;# name -> dict {size align fields cdecl}
    variable callbacks {} ;# name -> dict {params ret default}
    variable cbcache {}   ;# {type cmd} -> address
    variable vcache {}    ;# {id types} -> tjit::proc
    variable seq 0
    variable codes {I8 1 U8 2 I16 3 U16 4 I32 5 U32 6 I64 7 U64 8 F32 9 F64 10 STR 11 PTR 12 STRUCT 13 CHARS 14}
}

# scalar type -> {C type, kind, element code}
proc ::tjit::ffi::Scalars {} {
    set long [expr {$::tcl_platform(wordSize) == 8 ? "I64" : "I32"}]
    set ulong [expr {$::tcl_platform(wordSize) == 8 ? "U64" : "U32"}]
    dict create \
        int {int int I32} uint {{unsigned int} int U32} \
        long [list long int $long] ulong [list {unsigned long} int $ulong] \
        int8 {{signed char} int I8} uint8 {{unsigned char} int U8} \
        int16 {short int I16} uint16 {{unsigned short} int U16} \
        int32 {int int I32} uint32 {{unsigned int} int U32} \
        int64 {{long long} int I64} uint64 {{unsigned long long} int U64} \
        size_t {size_t int U64} intptr {ptrdiff_t int I64} \
        float {float double F32} double {double double F64} \
        string {{const char *} string STR} bytes {{const unsigned char *} bytes ""} \
        pointer {{void *} pointer PTR} void {void void ""}
}

# type -> dict {kind ctype code tag len elem sname cbname}
proc ::tjit::ffi::Type {t what} {
    variable codes; variable structs; variable callbacks
    set d [dict create kind "" ctype "" code 0 tag "" len "" elem {} sname "" cbname ""]
    if {[regexp {^(.+)\[(\w*)\]$} $t -> et len]} {
        if {$et eq "bytes"} {
            if {$len eq ""} { Fail TYPE "bytes\[\] for $what: a buffer needs a length, bytes\[LEN\]" }
            return [dict merge $d [dict create kind buf ctype {unsigned char *} len $len]]
        }
        set e [Type $et "an element of $what"]
        if {[dict get $e kind] ni {int double string pointer}} { Fail TYPE "arrays of $et are not supported ($what)" }
        return [dict merge $d [dict create kind array ctype "[dict get $e ctype] *" len $len elem $e]]
    }
    if {[regexp {^pointer\.(\w+)$} $t -> tag]} {
        return [dict merge $d [dict create kind pointer ctype {void *} code [dict get $codes PTR] tag $tag]]
    }
    if {[regexp {^struct\.(\w+)$} $t -> sn]} {
        if {![dict exists $structs $sn]} { Fail TYPE "unknown struct \"$sn\" for $what (tjit::cstruct)" }
        return [dict merge $d [dict create kind struct ctype "jts_$sn" sname $sn]]
    }
    if {[regexp {^callback\.(\w+)$} $t -> cn]} {
        if {![dict exists $callbacks $cn]} { Fail TYPE "unknown callback type \"$cn\" for $what (tjit::ccallback)" }
        return [dict merge $d [dict create kind callback ctype {void *} cbname $cn]]
    }
    set sc [Scalars]
    if {![dict exists $sc $t]} { Fail TYPE "unknown C type \"$t\" for $what" }
    lassign [dict get $sc $t] ctype kind code
    dict merge $d [dict create kind $kind ctype $ctype code [expr {$code eq "" ? 0 : [dict get $codes $code]}]]
}

proc ::tjit::ffi::Fail {code msg} {
    return -code error -level 2 -errorcode [list TJIT FFI $code] $msg
}

# PARAMS -> {list of param dicts, variadic}
proc ::tjit::ffi::Params {params what {callback 0}} {
    set ps {}; set variadic 0
    set i 0
    foreach p $params {
        incr i
        if {$p eq "..."} {
            if {$i != [llength $params] || $callback} { Fail PARAM "\"...\" must be the last parameter of $what" }
            set variadic 1
            break
        }
        set parts [split $p :]
        set pn [lindex $parts 0]; set pt [lindex $parts 1]
        set anns [lrange $parts 2 end]
        if {[llength $parts] < 2 || $pn eq "" || $pt eq ""} {
            Fail PARAM "bad parameter \"$p\" of $what: name:type, name:type:out ..."
        }
        set d [Type $pt "parameter $pn of $what"]
        set dir in
        dict set d dispose 0; dict set d nullok 0
        foreach a $anns {
            switch -- $a {
                out - inout { set dir $a }
                dispose { dict set d dispose 1 }
                nullok { dict set d nullok 1 }
                default { Fail PARAM "unknown annotation \"$a\" of parameter $pn of $what" }
            }
        }
        set k [dict get $d kind]
        if {$k eq "void"} { Fail TYPE "parameter $pn of $what cannot be void" }
        if {$dir ne "in" && $k ni {int double pointer array buf struct}} {
            Fail TYPE "$dir parameter $pn of $what must be a number, pointer, array, buffer or struct"
        }
        if {$dir ne "in" && $callback} { Fail TYPE "callback parameters cannot be $dir ($pn of $what)" }
        if {$k eq "buf" && $dir eq "in"} { Fail TYPE "buffer $pn of $what is an output: bytes\[LEN\]:out or :inout (bytes is the input)" }
        if {$k eq "array" && $dir ne "in" && [dict get $d len] eq ""} { Fail TYPE "$dir array $pn of $what needs a length, T\[LEN\]" }
        if {([dict get $d dispose] || [dict get $d nullok]) && $k ne "pointer"} { Fail PARAM "dispose and nullok are for pointers ($pn of $what)" }
        if {$k eq "callback" && $callback} { Fail TYPE "callbacks cannot take callbacks ($pn of $what)" }
        if {$k eq "struct" && $callback} { Fail TYPE "callbacks cannot take structs ($pn of $what)" }
        dict set d name $pn
        dict set d dir $dir
        dict set d out [expr {$dir ne "in"}]
        lappend ps $d
    }
    # lengths: a number, or an integer parameter (an input, for outputs)
    set names [lmap p $ps {dict get $p name}]
    set ps [lmap p $ps {
        set len [dict get $p len]
        if {$len ne "" && ![string is integer -strict $len]} {
            set j [lsearch -exact $names $len]
            if {$j < 0 || [dict get [lindex $ps $j] kind] ne "int"} {
                Fail PARAM "the length $len of [dict get $p name] ($what) must be a number or an integer parameter"
            }
            if {[dict get $p dir] ne "in" && [dict get [lindex $ps $j] dir] eq "out"} {
                Fail PARAM "the length $len of [dict get $p name] ($what) must be an input (in or inout)"
            }
            dict set p lenidx $j
        } else {
            dict set p lenidx -1
        }
        set p
    }]
    list $ps $variadic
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
    lassign [::tjit::ffi::Params $params $cname] ps variadic
    set rd [::tjit::ffi::Type $ret "the result of $cname"]
    if {[dict get $rd kind] in {bytes buf array callback}} {
        return -code error -errorcode {TJIT FFI TYPE} "the result of $cname cannot be [dict get $rd kind]"
    }
    set addr [::jtmir::dlsym [dict get $libs $lib] $cname]
    set id [incr seq]
    dict set funcs $id [dict create lib $lib cname $cname addr $addr params $ps ret $rd variadic $variadic]
    set ns [uplevel 1 {namespace current}]
    set fq [expr {[string match ::* $tclname] ? $tclname : ($ns eq "::" ? "::$tclname" : "${ns}::$tclname")}]
    dict set byName $fq $id
    dict set byName ::tjit::ffi::f$id $id
    if {$variadic} {
        # the extra arguments' types are known only at the call: a compiled
        # wrapper per combination of types (VCall)
        ::proc $fq args "tailcall ::tjit::ffi::VCall $id [list $fq] {*}\$args"
        return $fq
    }
    # the command, in the caller's namespace: a tjit::proc whose body is the
    # direct call (its entry converts the arguments)
    lassign [::tjit::ffi::Wrapper $id {}] wparams wret body
    ::tjit::Define $ns $fq $wparams {*}$wret $body
    return $fq
}

# the tjit::proc of a C function's command: {params ?ret? body}; extra: the
# types of variadic arguments
proc ::tjit::ffi::Wrapper {id extra} {
    variable funcs
    set f [dict get $funcs $id]
    set wparams {}; set call [list ::tjit::ffi::f$id]; set pre ""; set postset ""
    foreach p [dict get $f params] {
        set pn [dict get $p name]
        if {[dict get $p out]} {
            lappend wparams $pn
            append pre "upvar 1 \$$pn __out_$pn\n"
            if {[dict get $p dir] eq "inout"} { append pre "set __tmp_$pn \$__out_$pn\n" }
            lappend call __tmp_$pn
            append postset "set __out_$pn \$__tmp_$pn\n"
        } else {
            set tt [dict getdef {int int double double string string bytes bytes} [dict get $p kind] ""]
            lappend wparams [expr {$tt eq "" ? $pn : "$pn:$tt"}]
            lappend call "\$$pn"
        }
    }
    set k 0
    foreach t $extra {
        set d [Type $t "a variadic argument of [dict get $f cname]"]
        if {[dict get $d kind] ni {int double string pointer}} {
            return -code error -errorcode {TJIT FFI TYPE} "variadic arguments are numbers, strings or pointers, not $t"
        }
        set tt [dict getdef {int int double double string string} [dict get $d kind] ""]
        lappend wparams [expr {$tt eq "" ? "__v$k" : "__v$k:$tt"}]
        lappend call $t "\$__v$k"
        incr k
    }
    set body "$pre"
    if {$postset eq ""} {
        append body [join $call " "]
    } else {
        append body "set __r \[[join $call " "]\]\n$postset" "return \$__r"
    }
    set wret [dict getdef {int int double double} [dict get $f ret kind] ""]
    list $wparams [expr {$wret eq "" ? "" : [list $wret]}] $body
}

# a variadic function called from Tcl: FIXED... TYPE VALUE ...
proc ::tjit::ffi::VCall {id fq args} {
    variable funcs; variable vcache
    set f [dict get $funcs $id]
    set ps [dict get $f params]
    set n [llength $ps]
    set extra [lrange $args $n end]
    if {[llength $args] < $n || [llength $extra] % 2} {
        return -code error -errorcode {TJIT FFI ARGS} \
            "wrong # args: should be \"$fq [join [lmap p $ps {dict get $p name}]] ?type value ...?\""
    }
    set types [lmap {t v} $extra {set t}]
    set key [list $id $types]
    if {![dict exists $vcache $key]} {
        set name ::tjit::ffi::v${id}_[dict size $vcache]
        lassign [Wrapper $id $types] wp wret body
        ::tjit::Define ::tjit::ffi $name $wp {*}$wret $body
        dict set vcache $key $name
    }
    tailcall [dict get $vcache $key] {*}[lrange $args 0 $n-1] {*}[lmap {t v} $extra {set v}]
}

# structs: the layout by the C rules (natural alignment), checked against
# the C compiler's in generated code (static assertion)
proc ::tjit::cstruct {name fields} {
    variable ::tjit::ffi::structs; variable ::tjit::ffi::codes
    if {![regexp {^\w+$} $name]} { return -code error -errorcode {TJIT FFI STRUCT} "bad struct name \"$name\"" }
    set off 0; set align 1; set desc {}; set cdecl {}; set fl {}
    set ptr $::tcl_platform(pointerSize)
    foreach fd $fields {
        lassign [split $fd :] fn ft
        if {$fn eq "" || $ft eq ""} { return -code error -errorcode {TJIT FFI FIELD} "bad field \"$fd\" of struct $name: name:type" }
        set count 1; set tag ""; set sub ""
        if {[regexp {^(\w+)\[(\d+)\]$} $ft -> et count]} {
            if {$et eq "char"} {
                set code [dict get $codes CHARS]; set sz 1; set al 1
                lappend cdecl "char $fn\[$count\];"
                lappend desc $fn [set o [::tjit::ffi::Align $off $al]] $code $count "" ""
                set off [expr {$o + $count}]; set align [expr {max($align, $al)}]
                lappend fl $fn
                continue
            }
            set ft $et
        }
        set d [::tjit::ffi::Type $ft "field $fn of struct $name"]
        switch -- [dict get $d kind] {
            int - double - string - pointer {
                set code [dict get $d code]
                set sz [::tjit::ffi::Size $code]; set al $sz
                set tag [dict get $d tag]
                set ct [dict get $d ctype]
            }
            struct {
                set sub [dict get $d sname]
                set code [dict get $codes STRUCT]
                set sz [dict get $structs $sub size]; set al [dict get $structs $sub align]
                set ct "jts_$sub"
                if {$count != 1} { return -code error -errorcode {TJIT FFI FIELD} "arrays of structs are not supported (field $fn of $name)" }
            }
            default { return -code error -errorcode {TJIT FFI FIELD} "field $fn of struct $name: type $ft is not supported in a struct" }
        }
        set o [::tjit::ffi::Align $off $al]
        lappend desc $fn $o $code $count $tag $sub
        lappend cdecl [expr {$count > 1 ? "$ct $fn\[$count\];" : "$ct $fn;"}]
        set off [expr {$o + $sz * $count}]
        set align [expr {max($align, $al)}]
        lappend fl $fn
    }
    set size [::tjit::ffi::Align $off $align]
    ::jtmir::ffistruct define $name $size $desc
    dict set structs $name [dict create size $size align $align fields $fl \
        cdecl "typedef struct jts_$name \{ [join $cdecl { }] \} jts_$name;\ntypedef char jts_${name}_size\[(sizeof(jts_$name) == $size) ? 1 : -1\];"]
    # the command NAME: new ?dict?, free ptr, get ptr, set ptr dict, size
    set ns [uplevel 1 {namespace current}]
    set fq [expr {$ns eq "::" ? "::$name" : "${ns}::$name"}]
    ::proc $fq {sub args} [string map [list %N $name %S $size] {
        switch -- $sub {
            new - get - set { ::jtmir::ffistruct $sub %N {*}$args }
            free { ::jtmir::ffistruct free {*}$args }
            size { return %S }
            fields { return [dict get $::tjit::ffi::structs %N fields] }
            default { return -code error "bad subcommand \"$sub\": must be new, free, get, set, size or fields" }
        }
    }]
    return $fq
}

proc ::tjit::ffi::Align {o a} { expr {($o + $a - 1) / $a * $a} }
proc ::tjit::ffi::Size {code} {
    dict get {1 1 2 1 3 2 4 2 5 4 6 4 7 8 8 8 9 4 10 8 11 8 12 8} $code
}

proc ::tjit::ccallback {name params {ret void} {default ""}} {
    variable ::tjit::ffi::callbacks
    lassign [::tjit::ffi::Params $params "callback $name" 1] ps
    set rd [::tjit::ffi::Type $ret "the result of callback $name"]
    if {[dict get $rd kind] ni {void int double pointer}} {
        return -code error -errorcode {TJIT FFI TYPE} "a callback returns void, a number or a pointer"
    }
    if {$default eq ""} { set default [expr {[dict get $rd kind] eq "pointer" ? "NULL" : 0}] }
    dict set callbacks $name [dict create params $ps ret $rd default $default]
    return $name
}

# the C function pointer for command cmd as a callback of type type:
# a trampoline compiled once per type and command
proc ::tjit::ffi::CallbackAddr {type cmd} {
    variable callbacks; variable cbcache
    set key [list $type $cmd]
    if {[dict exists $cbcache $key]} { return [dict get $cbcache $key] }
    if {![dict exists $callbacks $type]} { return -code error "unknown callback type \"$type\"" }
    set cb [dict get $callbacks $type]
    set ps [dict get $cb params]; set rd [dict get $cb ret]
    set cparams {}; set box {}; set i 0
    foreach p $ps {
        lappend cparams "[dict get $p ctype] a$i"
        switch -- [dict get $p kind] {
            int { lappend box "Tcl_NewWideIntObj((Tcl_WideInt)a$i)" }
            double { lappend box "Tcl_NewDoubleObj((double)a$i)" }
            string { lappend box "jt_ffi_str(a$i)" }
            pointer { lappend box "jt_ffi_ptrobj(a$i, [CStr [dict get $p tag]], 1)" }
            array {
                set li [dict get $p lenidx]
                set n [expr {$li >= 0 ? "(Tcl_WideInt)a$li" : [dict get $p len]}]
                if {$n eq ""} { return -code error "array parameter [dict get $p name] of callback $type needs a length" }
                lappend box "jt_ffi_arr_out(a$i, $n, [dict get $p elem code])"
            }
        }
        incr i
    }
    set n [llength $box]
    set rk [dict get $rd kind]; set rct [dict get $rd ctype]
    set def [dict get $cb default]
    set defc [expr {$rk eq "pointer" ? "NULL" : $def}]
    set c "[::tjit::RuntimeText mir]\n"
    append c "static Tcl_Obj *jcb_cmd;\n"
    append c "$rct jcb([expr {[llength $cparams] ? [join $cparams {, }] : "void"}]) \{\n"
    append c "  Tcl_Interp *interp = (Tcl_Interp *)(ptrdiff_t)[::jtmir::interp]LL;\n"
    append c "  Tcl_Obj *_a\[[expr {max($n,1)}]\], *_r = NULL;\n"
    append c "  if (!jcb_cmd) \{ jcb_cmd = Tcl_NewStringObj([CStr $cmd], -1); Tcl_IncrRefCount(jcb_cmd); \}\n"
    set j 0
    foreach b $box { append c "  _a\[$j\] = $b;\n"; incr j }
    append c "  if (jt_cb_invoke(interp, jcb_cmd, $n, _a, &_r) != TCL_OK) return[expr {$rk eq "void" ? "" : " ($rct)$defc"}];\n"
    switch -- $rk {
        void { append c "  Tcl_DecrRefCount(_r);\n  return;\n" }
        int {
            append c "  \{ Tcl_WideInt _w; if (Tcl_GetWideIntFromObj(interp, _r, &_w) != TCL_OK) \{ jt_cb_fail(interp); _w = $defc; \} Tcl_DecrRefCount(_r); return ($rct)_w; \}\n"
        }
        double {
            append c "  \{ double _d; if (Tcl_GetDoubleFromObj(interp, _r, &_d) != TCL_OK) \{ jt_cb_fail(interp); _d = $defc; \} Tcl_DecrRefCount(_r); return ($rct)_d; \}\n"
        }
        pointer {
            append c "  \{ void *_p; if (jt_ffi_ptr(interp, _r, \"\", 0, &_p) != TCL_OK) \{ jt_cb_fail(interp); _p = NULL; \} Tcl_DecrRefCount(_r); return _p; \}\n"
        }
    }
    append c "\}\n"
    set h [::jtmir::compile $c -lazy 0]
    set a [::jtmir::addr $h jcb]
    dict set cbcache $key $a
    return $a
}

proc ::tjit::ffi::CStr {s} { ::tjit::codegen::cstr $s }

proc ::tjit::pointer {sub ptr {tag ""}} {
    switch -- $sub {
        register - unregister - registered {
            ::jtmir::ffiptr $sub $ptr {*}[expr {$tag eq "" ? "" : [list $tag]}]
        }
        default { return -code error "bad subcommand \"$sub\": must be register, unregister or registered" }
    }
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
    variable funcs; variable byName; variable structs
    set s {}
    dict for {id f} $funcs { dict set s $id [dict remove $f addr] }
    list $s $byName $structs
}

# the C prototype of a declared function, for the generated code
proc ::tjit::ffi::Proto {id} {
    variable funcs
    set f [dict get $funcs $id]
    set args [lmap p [dict get $f params] {
        set k [dict get $p kind]
        expr {$k eq "struct" ? "jts_[dict get $p sname] *"
              : $k in {array buf} ? [dict get $p ctype]
              : [dict get $p out] ? "[dict get $p ctype] *" : [dict get $p ctype]}
    }]
    if {[dict get $f variadic]} { lappend args ... }
    if {![llength $args]} { set args void }
    return "extern [dict get $f ret ctype] jtf_$id\([join $args {, }]);"
}

# the C definitions of the structs a module uses (and those they contain)
proc ::tjit::ffi::StructDecls {names} {
    variable structs
    set done {}; set out ""
    proc ::tjit::ffi::_Emit {n} {
        upvar 1 done done out out
        variable structs
        if {[dict exists $done $n]} return
        dict set done $n 1
        foreach sub [regexp -all -inline {jts_(\w+) \w+;} [dict get $structs $n cdecl]] {
            if {![string match jts_* $sub] && [dict exists $structs $sub]} { _Emit $sub }
        }
        append out [dict get $structs $n cdecl] "\n"
    }
    foreach n $names { _Emit $n }
    return $out
}
