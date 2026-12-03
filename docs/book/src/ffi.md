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
(default `cname`) in the current namespace. `params` lists
`name:type` or `name:type:annotation...`; `result` defaults to `void`. A
last parameter `...` makes the function variadic.

| type | C type | Tcl value |
|---|---|---|
| `int`, `uint`, `long`, `ulong` | `int`, `unsigned int`, `long`, `unsigned long` | integer |
| `int8` … `uint64`, `size_t`, `intptr` | the fixed-width types, `size_t`, `ptrdiff_t` | integer |
| `float`, `double` | `float`, `double` | number |
| `string` | `const char *` (UTF-8) | string; a result is copied |
| `bytes` | `const unsigned char *` | byte array (`binary`, `encoding convertto`) |
| `bytes[LEN]` | `unsigned char *` | an output byte buffer of `LEN` bytes |
| `T[]`, `T[LEN]` | `T *` | a list of numbers, strings or pointers |
| `pointer`, `pointer.TAG` | `void *` | `0xADDR^TAG`, or `NULL` |
| `struct.NAME` | `struct NAME *` (a result: by value) | a dict of the fields |
| `callback.NAME` | a function pointer | a command prefix, or `NULL` |
| `void` | `void` | result only: the command returns "" |

`LEN` is a number or the name of another integer parameter.

Integers are checked against the C type: `abs 4294967296` with `x:int`
raises `integer value 4294967296 out of range for C type int`. Unsigned
types refuse negative values.

### Annotations

| annotation | meaning |
|---|---|
| `out` | the caller passes a variable name; the variable gets the value the function stores |
| `inout` | the same, and the variable's value goes in |
| `dispose` | (pointer) the pointer is unregistered after the call, as by a `close` or `free` |
| `nullok` | (pointer.TAG) `NULL` is accepted |

Numbers, pointers, arrays, buffers and structs can be outputs. In a
`tjit::proc` the variable name must be a literal local variable.

```tcl
tjit::clib m {libm.so.6 libSystem.B.dylib msvcrt.dll}
tjit::cfunc m frexp {x:double exp:int:out} double
frexp 8.0 e                  ;# 0.5, and e is 4
```

### Pointers

A pointer carries a tag: `sqlite3_open` makes `0x...^sqlite3`, and a
parameter `pointer.sqlite3` refuses a `pointer.stmt`. Pointers with a tag
that C functions return are **registered**, and a `pointer.TAG` parameter
takes only a registered pointer of that tag: a pointer that was closed
(`:dispose`) or made up raises an error instead of crashing.

```tcl
tjit::cfunc sqlite3 sqlite3_close {db:pointer.sqlite3:dispose} int
sqlite3_close $db
sqlite3_errmsg $db           ;# error: pointer "0x...^sqlite3" is not registered
```

A plain `pointer` parameter takes any pointer, and `NULL`, unchecked.
`tjit::pointer register|unregister|registered PTR ?TAG?` handles pointers
made elsewhere. A function pointer argument (`sqlite3_bind_text`'s
destructor) can be declared `intptr` to pass `-1` (`SQLITE_TRANSIENT`).

### Arrays and buffers

An input array comes from a list; with a length (`double[3]`) a longer
list is an error. An output array `T[LEN]:out` is allocated with `LEN`
elements and comes back as a list. An output buffer `bytes[LEN]:out` comes
back as a byte array; if `LEN` names an `inout` parameter, its value after
the call gives the length, as zlib reports how much it wrote:

```tcl
tjit::clib z {libz.so.1 libz.dylib zlib1.dll}
tjit::cfunc z compressBound {n:ulong} ulong
tjit::cfunc z compress {dst:bytes[dlen]:out dlen:ulong:inout src:bytes slen:ulong} int
set len [compressBound [string length $data]]
compress packed len $data [string length $data]     ;# packed: len bytes
```

### Structs

```
tjit::cstruct NAME fields
```

Declares a C struct: fields `name:type` of numbers, `string`, pointers,
nested `struct.OTHER`, and fixed arrays `T[N]` (`char[N]`: a string). The
layout follows the C rules of the platform, and the generated code checks
it against the C compiler's. A struct is a dict of its fields; a parameter
`struct.NAME` passes a pointer to a copy (`:out` and `:inout` bring it
back), and a result `struct.NAME` is returned by value.

```tcl
tjit::cstruct div_t {quot:int rem:int}
tjit::cfunc c div {a:int b:int} struct.div_t
div 17 5                     ;# quot 3 rem 2
```

The command `NAME` handles structs in C memory: `NAME new ?dict?` (a
registered `pointer.NAME`), `NAME get ptr`, `NAME set ptr dict`,
`NAME free ptr`, `NAME size`, `NAME fields`.

### Callbacks

```
tjit::ccallback NAME params ?result? ?default?
```

Declares a callback type. A parameter `callback.NAME` takes a command
prefix: tjit compiles a C function with the callback's signature that calls
the command with the C arguments (an array parameter `T[n]` becomes a
list) and converts its result. One is compiled per callback type and
command, the first time it is passed.

```tcl
tjit::ccallback row {arg:pointer n:int vals:string[n] cols:string[n]} int
tjit::cfunc sqlite3 sqlite3_exec \
    {db:pointer.sqlite3 sql:string cb:callback.row arg:pointer err:pointer} int
proc collect {arg n vals cols} { lappend ::rows $vals; return 0 }
sqlite3_exec $db "SELECT a, b FROM t" collect NULL NULL
```

The command runs at global level. If it raises an error, the C function
gets `default` (0, or NULL) from the callback, and the error is raised by
the call to the C function when it returns.

### Variadic functions

The extra arguments are pairs `type value`, of numbers, strings and
pointers (passed with C's default promotions):

```tcl
tjit::cfunc c snprintf {buf:bytes[n]:out n:size_t fmt:string ...} int
set k [snprintf b 64 "%s=%d" string x int 7]     ;# b: "x=7" and zeros
```

In a `tjit::proc` the types must be literal words; from Tcl, a command is
compiled per combination of types.

## Speed

`bench/sqlite.tcl` inserts 200,000 rows into an in-memory database with a
prepared statement, then reads them back, against Tcl's own `sqlite3`
package (a C extension):

| | tjit + `tjit::cfunc` | sqlite3 package | speedup |
|---|---:|---:|---:|
| insert | 207 ms | 505 ms | **2.4x** |
| select and sum | 67 ms | 259 ms | **3.9x** |

The time left is SQLite's own: the loop around it is native code, the
values go to SQLite without being converted to Tcl objects, and a pointer
argument already checked is not looked up again.

## Limits

- Callbacks call their command through Tcl, even when it is a
  `tjit::proc`.
- Unions, bit fields, arrays of structs, and structs passed by value as
  parameters are not supported.
- A `string` result is copied; who frees the C string is up to the
  library's rules (most return strings they own).
- The `mir` backend only (`tjit::configure -backend mir`).
