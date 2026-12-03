# Calling C libraries

`tjit::clib` loads a shared library and `tjit::cfunc` declares its
functions. No C glue is written: each declaration becomes a Tcl command,
and a `tjit::proc` that calls it makes a direct C call, with its arguments
in native types.

```tcl
package require tjit
tjit::clib sqlite3 {libsqlite3.so.0 libsqlite3.dylib sqlite3.dll}

namespace eval ::sql {
    tjit::cfunc sqlite3 sqlite3_libversion {} string
    tjit::cfunc sqlite3 sqlite3_open {filename:string db:pointer.sqlite3:out} int
    tjit::cfunc sqlite3 sqlite3_close {db:pointer.sqlite3} int
    tjit::cfunc sqlite3 sqlite3_prepare_v2 \
        {db:pointer.sqlite3 sql:string n:int stmt:pointer.stmt:out tail:pointer:out} int
    tjit::cfunc sqlite3 sqlite3_step {stmt:pointer.stmt} int
    tjit::cfunc sqlite3 sqlite3_column_int64 {stmt:pointer.stmt i:int} int64
    tjit::cfunc sqlite3 sqlite3_finalize {stmt:pointer.stmt} int

    tjit::proc sum {db sql} int {
        sqlite3_prepare_v2 $db $sql -1 st tail
        set s 0
        while {[sqlite3_step $st] == 100} { incr s [sqlite3_column_int64 $st 0] }
        sqlite3_finalize $st
        return $s
    }
}

sql::sqlite3_libversion              ;# 3.50.2
sql::sqlite3_open :memory: db        ;# 0, and db is 0x55dad76ddca8^sqlite3
sql::sum $db "SELECT 1 UNION SELECT 41"   ;# 42
```

`tjit::report ::sql::sum` shows no calls out to Tcl: `sum` calls SQLite
directly.

## Libraries

```
tjit::clib name paths
```

Loads the first of `paths` that loads (a file name searched as the system
loader does, or a full path) and names it `name` for `tjit::cfunc`. List
the names of every platform you support: `libz.so.1 libz.dylib zlib1.dll`.

## Functions

```
tjit::cfunc lib cname params ?result?
tjit::cfunc lib {cname tclname} params ?result?
```

Declares the C function `cname` of `lib`, as the command `tclname`
(default `cname`) in the current namespace. `params` lists `name:type`,
or `name:type:out` for an output; `result` defaults to `void`.

| type | C type | Tcl value |
|---|---|---|
| `int`, `uint`, `long`, `ulong` | `int`, `unsigned int`, `long`, `unsigned long` | integer |
| `int8` … `uint64`, `size_t`, `intptr` | the fixed-width types, `size_t`, `ptrdiff_t` | integer |
| `float`, `double` | `float`, `double` | number |
| `string` | `const char *` (UTF-8) | string; a result is copied |
| `bytes` | `const unsigned char *` | byte array (`binary`, `encoding convertto`) |
| `pointer`, `pointer.TAG` | `void *` | `0xADDR^TAG`, or `NULL` |
| `void` | `void` | result only: the command returns "" |

Integers are checked against the C type: `abs 4294967296` with `x:int`
raises `integer value 4294967296 out of range for C type int`. Unsigned
types refuse negative values.

**Outputs** (`:out`): the caller passes a variable name; the C function
gets a pointer to a temporary of the parameter's type, and the variable
gets its value after the call. Numbers and pointers can be outputs. In a
`tjit::proc` the name must be a literal local variable.

**Pointers** carry a tag: `sqlite3_open` makes `0x...^sqlite3`, and a
parameter `pointer.sqlite3` refuses a `pointer.stmt`. A plain `pointer`
parameter takes any pointer, and `NULL`. Pointer values are not checked
otherwise: a pointer to freed memory, or a made-up address, crashes the
process as it would in C.

A function pointer argument (`sqlite3_bind_text`'s destructor) can be
declared `intptr` to pass `-1` (`SQLITE_TRANSIENT`) or `0`.

## Speed

`bench/sqlite.tcl` inserts 200,000 rows into an in-memory database with a
prepared statement, then reads them back, against Tcl's own `sqlite3`
package (a C extension):

| | tjit + `tjit::cfunc` | sqlite3 package | speedup |
|---|---:|---:|---:|
| insert | 243 ms | 520 ms | **2.1x** |
| select and sum | 115 ms | 268 ms | **2.3x** |

The time left is SQLite's own: the loop around it is native code, and the
values go to SQLite without being converted to Tcl objects.

## Limits

- Structures, arrays, callbacks (C calling Tcl), and variadic functions are
  not supported yet.
- A `string` result is copied; who frees the C string is up to the
  library's rules (most return strings they own).
- The `mir` backend only (`tjit::configure -backend mir`).
