# tjit release notes

## 0.2 — renamed to tjit

The package was `jitc::tcl` (repository `jitctcl`) in 0.1. Only the names
changed:

| 0.1 | 0.2 |
|---|---|
| `package require jitc::tcl` | `package require tjit` |
| `jit::proc`, `jit::compile`, `jit::report`, `jit::dump`, `jit::configure`, `jit::cache`, `jit::memtime`, `jit::tcl` | `tjit::proc`, `tjit::compile`, ... |
| errorCodes `{JITC TCL ...}` | `{TJIT ...}` |
| installed directory `jitc-tcl0.1` | `tjit0.2` |
| cache directory `~/.cache/jitc-tcl` | `~/.cache/tjit` |
| https://github.com/mobilemindtech/jitctcl | https://github.com/mobilemindtech/tjit |

The `jitc` backend (the third-party package) keeps its name.

New: **calling C libraries** without glue code. `tjit::clib` loads a shared
library; `tjit::cfunc` declares a C function with typed parameters (integers
range-checked, doubles, strings, byte arrays, tagged pointers, outputs) as a
command, and `tjit::proc`s call it directly in C. SQLite from compiled code
runs 2.4x (insert) and 3.9x (select) faster than through Tcl's own sqlite3
package (`bench/sqlite.tcl`). Also: `inout` parameters, arrays and output
buffers (`T[LEN]`, `bytes[LEN]`), structs (`tjit::cstruct`, layout checked
against the C compiler), callbacks (`tjit::ccallback`: a C trampoline
compiled per command), variadic functions, and a registry of tagged
pointers (`:dispose`, `:nullok`, `tjit::pointer`). Structs can have bit
fields (`name:uint:3`, laid out as the platform's C compiler does), arrays
of structs (`struct.NAME[N]`), and be passed by value (`:byval`);
`tjit::cunion` declares unions. A callback whose command is a `tjit::proc`
calls its compiled code directly: a SQL function for SQLite runs 2.4x
faster than with the sqlite3 package's `db function` (`bench/sqlfunc.tcl`).

## 0.1 — first release (as jitc::tcl)

tjit compiles a typed subset of Tcl 9 procedures to native code through
C and [MIR](https://github.com/vnmakarov/mir). `tjit::proc` is a drop-in
`proc`; type annotations on parameters (`n:int`, `s:string`, ...) are
optional.

- **Coverage**: 3525 of tcllib 2.0's 3611 procedures (97.6%) compile
  without any annotation and behave as interpreted; the rest are refused
  with a message naming the construct.
- **Speed**: numeric kernels 21–150x faster than the interpreter;
  unmodified tcllib packages up to 5x (sha256), 3.9x (aes), 2.6x (blowfish);
  a tail-recursive loop 400x.
- **Language**: arithmetic with Tcl's semantics (64-bit, with an overflow
  error), strings and Unicode indexing, lists, dicts (`dict for`/`map`/`set`/
  `incr`/`lappend`/`append`), arrays, `foreach`/`lmap`, `switch` (also with
  escaped patterns), `catch`/`try`/`throw`, `return -code/-level`,
  `tailcall`, `regexp`/`regsub`, `upvar`/`global`/`variable`, `uplevel`,
  `eval`/`subst`, `{*}`; any other command is called through Tcl.
- **Calls**: direct C calls inside a module, inlining, and specialized
  variants of untyped procedures for typed callers.
- **Tools**: `tjit::report`, `tjit::dump`, a compile cache on disk,
  `tjit::memtime` (time and allocations), `errorInfo` as Tcl writes it, and
  a perf map for Linux `perf` (`-perfmap`).
- **Platforms**: Linux (x86_64, aarch64), macOS (arm64, x86_64), Windows
  (x86_64, MinGW-w64); Tcl 9.0 and 9.1, one binary for any of them.

Packages below: unpack into a directory on `auto_path`. Documentation:
https://mobilemindtech.github.io/tjit/
