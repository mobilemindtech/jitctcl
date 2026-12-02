/* c2mirtcl.c -- prototype backend for jitc::tcl on upstream MIR's c2mir
 *
 *   c2mir::compile code ?-O level? ?-lazy 0|1?   -> handle
 *   c2mir::bind cmdName handle symbol            creates a Tcl command
 *   c2mir::release handle                         drops the handle
 *
 * A unit (one MIR context: the compiled module) lives while its handle or
 * any command bound to it exists; the last reference frees the context and
 * its machine code.  Symbols the C code references but does not define are
 * resolved in the process (dlsym): the Tcl core, libc, libm.
 *
 * Prototype: not thread safe (one error jmp_buf), no Tcl stubs.
 */
#define _GNU_SOURCE
#include <tcl.h>
#include <dlfcn.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "mir.h"
#include "mir-gen.h"
#include "c2mir/c2mir.h"

typedef struct Unit {
    MIR_context_t ctx;
    int refs;
    int lazy;
} Unit;

static Tcl_HashTable units;     /* handle -> Unit* */
static int unitSeq = 0;

/* MIR reports errors through a callback that must not return */
static jmp_buf errJmp;
static char errMsg[1024];
static MIR_NO_RETURN void OnMirError(MIR_error_type_t type, const char *fmt, ...) {
    va_list ap;
    (void)type;
    va_start(ap, fmt);
    vsnprintf(errMsg, sizeof errMsg, fmt, ap);
    va_end(ap);
    longjmp(errJmp, 1);
}

/* unresolved imports, collected for the error message */
static Tcl_Obj *missing = NULL;
/* this extension: it carries the jitc::tcl runtime helpers (rt_impl.c,
 * compiled with gcc), which generated code calls; Tcl loads it with
 * RTLD_LOCAL, so RTLD_DEFAULT does not see them */
static void *selfHandle = NULL;
static void *Resolve(const char *name) {
    void *p = selfHandle ? dlsym(selfHandle, name) : NULL;
    if (!p) p = dlsym(RTLD_DEFAULT, name);
    if (!p && missing) Tcl_ListObjAppendElement(NULL, missing, Tcl_NewStringObj(name, -1));
    return p;
}

static void UnitUnref(Unit *u) {
    if (--u->refs > 0) return;
    MIR_gen_finish(u->ctx);
    MIR_finish(u->ctx);
    Tcl_Free(u);
}

typedef struct { const char *s; } Src;
static int GetC(void *d) {
    Src *src = d;
    unsigned char c = (unsigned char)*src->s;
    if (!c) return EOF;
    src->s++;
    return c;
}

static int CompileCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    int level = 2, lazy = 1, i, ok, isNew;
    const char *code;
    char *msgs = NULL;
    size_t msgLen = 0;
    FILE *mf;
    struct c2mir_options ops;
    MIR_context_t ctx;
    MIR_module_t m;
    Unit *u;
    char handle[32];
    Src src;
    (void)cd;
    if (objc < 2 || objc % 2) { Tcl_WrongNumArgs(interp, 1, objv, "code ?-O level? ?-lazy bool?"); return TCL_ERROR; }
    for (i = 2; i < objc; i += 2) {
        const char *o = Tcl_GetString(objv[i]);
        if (strcmp(o, "-O") == 0) { if (Tcl_GetIntFromObj(interp, objv[i+1], &level) != TCL_OK) return TCL_ERROR; }
        else if (strcmp(o, "-lazy") == 0) { if (Tcl_GetBooleanFromObj(interp, objv[i+1], &lazy) != TCL_OK) return TCL_ERROR; }
        else { Tcl_SetObjResult(interp, Tcl_ObjPrintf("bad option \"%s\"", o)); return TCL_ERROR; }
    }
    code = Tcl_GetString(objv[1]);

    ctx = MIR_init();
    MIR_set_error_func(ctx, OnMirError);
    mf = open_memstream(&msgs, &msgLen);
    memset(&ops, 0, sizeof ops);
    ops.message_file = mf;
    src.s = code;
    if (setjmp(errJmp)) {
        fclose(mf);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("c2mir: %s%s", msgs ? msgs : "", errMsg));
        free(msgs);
        MIR_finish(ctx);
        return TCL_ERROR;
    }
    c2mir_init(ctx);
    ok = c2mir_compile(ctx, &ops, GetC, &src, "cdef", NULL);
    c2mir_finish(ctx);
    fclose(mf);
    if (!ok) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("c2mir: compile failed:\n%s", msgs ? msgs : ""));
        Tcl_SetErrorCode(interp, "C2MIR", "COMPILE", (char *)NULL);
        free(msgs);
        MIR_finish(ctx);
        return TCL_ERROR;
    }
    free(msgs);
    for (m = DLIST_HEAD(MIR_module_t, *MIR_get_module_list(ctx)); m != NULL; m = DLIST_NEXT(MIR_module_t, m))
        MIR_load_module(ctx, m);
    MIR_gen_init(ctx);
    MIR_gen_set_optimize_level(ctx, (unsigned)level);
    missing = Tcl_NewListObj(0, NULL);
    Tcl_IncrRefCount(missing);
    if (setjmp(errJmp)) {
        Tcl_Size n;
        Tcl_ListObjLength(NULL, missing, &n);
        if (n) Tcl_SetObjResult(interp, Tcl_ObjPrintf("c2mir: undefined symbols: %s", Tcl_GetString(missing)));
        else Tcl_SetObjResult(interp, Tcl_ObjPrintf("c2mir: %s", errMsg));
        Tcl_DecrRefCount(missing); missing = NULL;
        MIR_gen_finish(ctx);
        MIR_finish(ctx);
        return TCL_ERROR;
    }
    MIR_link(ctx, lazy ? MIR_set_lazy_gen_interface : MIR_set_gen_interface, Resolve);
    Tcl_DecrRefCount(missing); missing = NULL;

    u = Tcl_Alloc(sizeof *u);
    u->ctx = ctx; u->refs = 1; u->lazy = lazy;
    snprintf(handle, sizeof handle, "c2mir%d", ++unitSeq);
    Tcl_SetHashValue(Tcl_CreateHashEntry(&units, handle, &isNew), u);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(handle, -1));
    return TCL_OK;
}

static Unit *GetUnit(Tcl_Interp *interp, Tcl_Obj *h) {
    Tcl_HashEntry *e = Tcl_FindHashEntry(&units, Tcl_GetString(h));
    if (!e) { Tcl_SetObjResult(interp, Tcl_ObjPrintf("no c2mir unit \"%s\"", Tcl_GetString(h))); return NULL; }
    return Tcl_GetHashValue(e);
}

static void *FindFunc(Unit *u, const char *name) {
    MIR_module_t m;
    MIR_item_t it;
    for (m = DLIST_HEAD(MIR_module_t, *MIR_get_module_list(u->ctx)); m != NULL; m = DLIST_NEXT(MIR_module_t, m))
        for (it = DLIST_HEAD(MIR_item_t, m->items); it != NULL; it = DLIST_NEXT(MIR_item_t, it))
            if (it->item_type == MIR_func_item && strcmp(it->u.func->name, name) == 0) return it->addr;
    return NULL;
}

static void CmdDeleted(void *cd) { UnitUnref(cd); }

static int BindCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    Unit *u;
    void *f;
    (void)cd;
    if (objc != 4) { Tcl_WrongNumArgs(interp, 1, objv, "cmdName handle symbol"); return TCL_ERROR; }
    if (!(u = GetUnit(interp, objv[2]))) return TCL_ERROR;
    f = FindFunc(u, Tcl_GetString(objv[3]));
    if (!f) { Tcl_SetObjResult(interp, Tcl_ObjPrintf("no function \"%s\"", Tcl_GetString(objv[3]))); return TCL_ERROR; }
    u->refs++;
    Tcl_CreateObjCommand(interp, Tcl_GetString(objv[1]), (Tcl_ObjCmdProc *)f, u, CmdDeleted);
    return TCL_OK;
}

static int ReleaseCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    Tcl_HashEntry *e;
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "handle"); return TCL_ERROR; }
    e = Tcl_FindHashEntry(&units, Tcl_GetString(objv[1]));
    if (!e) return TCL_OK;
    UnitUnref(Tcl_GetHashValue(e));
    Tcl_DeleteHashEntry(e);
    return TCL_OK;
}

/* number of live units (for leak checks) */
static int StatsCmd(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; (void)objc; (void)objv;
    Tcl_SetObjResult(interp, Tcl_NewIntObj(units.numEntries));
    return TCL_OK;
}

int C2mir_Init(Tcl_Interp *interp);
int C2mir_Init(Tcl_Interp *interp) {
    static int inited = 0;
    if (!inited) {
        Dl_info di;
        Tcl_InitHashTable(&units, TCL_STRING_KEYS);
        if (dladdr((void *)C2mir_Init, &di) && di.dli_fname)
            selfHandle = dlopen(di.dli_fname, RTLD_LAZY | RTLD_NOLOAD);
        inited = 1;
    }
    Tcl_CreateObjCommand(interp, "::c2mir::compile", CompileCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "::c2mir::bind", BindCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "::c2mir::release", ReleaseCmd, NULL, NULL);
    Tcl_CreateObjCommand(interp, "::c2mir::handles", StatsCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, "c2mir", "0.1");
}
