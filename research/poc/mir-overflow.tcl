# jitc 0.9: $JITC_PATH, else ../../../jitc/build09 relative to this script
set here [file dirname [file normalize [info script]]]
set jitc [expr {[info exists env(JITC_PATH)] ? $env(JITC_PATH) : [file normalize [file join $here .. .. .. jitc build09]]}]
set auto_path [linsert $auto_path 0 $jitc]
package require jitc
set c {
#include <stdint.h>
static int64_t plain(int64_t n) { int64_t s = 0; for (int64_t i = 0; i < n; i++) s += i*i; return s; }
static int ovf(int64_t n, int64_t *r) { int64_t s = 0, t;
  for (int64_t i = 0; i < n; i++) { if (__builtin_mul_overflow(i, i, &t)) return 1; if (__builtin_add_overflow(s, t, &s)) return 1; }
  *r = s; return 0; }
static int64_t manual(int64_t n) { int64_t s = 0;
  for (int64_t i = 0; i < n; i++) { int64_t t = i*i; int64_t u = s + t; if (((s ^ u) & (t ^ u)) < 0) return -1; s = u; } return s; }
OBJCMD(t_plain)  { Tcl_WideInt n; Tcl_GetWideIntFromObj(interp, objv[1], &n); Tcl_SetObjResult(interp, Tcl_NewWideIntObj(plain(n))); return TCL_OK; }
OBJCMD(t_ovf)    { Tcl_WideInt n; int64_t r = -1; Tcl_GetWideIntFromObj(interp, objv[1], &n); ovf(n, &r); Tcl_SetObjResult(interp, Tcl_NewWideIntObj(r)); return TCL_OK; }
OBJCMD(t_manual) { Tcl_WideInt n; Tcl_GetWideIntFromObj(interp, objv[1], &n); Tcl_SetObjResult(interp, Tcl_NewWideIntObj(manual(n))); return TCL_OK; }
}
foreach O {-O1 -O2} {
    set cdef [list options $O code $c]
    foreach s {t_plain t_ovf t_manual} { jitc::bind $s$O $cdef $s }
    foreach s {t_plain t_ovf t_manual} {
        puts [format "%s %-9s %8.1f us  %s" $O $s [lindex [timerate [list $s$O 1000000] 500] 0] [$s$O 1000000]]
    }
}
