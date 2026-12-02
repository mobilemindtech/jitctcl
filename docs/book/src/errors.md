# Errors and divergences from Tcl

The goal is that compiled code behaves exactly like the interpreted code.
Runtime errors use Tcl's messages and `errorCode`s: `expected integer but
got "abc"`, `can't read "x": no such variable`, `index "5" out of range`,
and so on. `errorInfo` is written as Tcl writes it: the command that
failed (`while executing "expr {$a / $b}"`), each enclosing call
(`invoked from within "inner $x"`), and `(procedure "name" line N)` with
the line of the command in the procedure's body. One difference: the
procedure is named by its qualified name (`::ns::inner`), where Tcl uses
the name it was called by (`inner`). The first call of a procedure, which
compiles its module, adds one more `invoked from within` line.

There are a few deliberate exceptions, listed below.

## Integer overflow

Integers are 64 bits. Tcl promotes integers that grow too large to
bignums; compiled code raises an error instead:

```tcl
jit::proc square {n:int} { expr {$n * $n} }
square 10000000000
;# integer overflow in jit::proc (value does not fit in 64 bits)
;# errorCode: JITC TCL OVERFLOW
```

You never get a wrong result: either the value fits and is exact, or it is
an error.

**Modular arithmetic is exempt.** Code that masks its results, which is
typical of hashes and ciphers, doesn't overflow. When the compiler can prove
that only the low bits of a `+`, `-`, `*`, or `<<` are used, for example
because the result is masked with `& 0xFFFFFFFF`, it computes the result
modulo 2^64. Those bits are exactly the ones Tcl computes with bignums.

```tcl
jit::proc rotl32 {x:int n:int} int {
    expr {(($x << $n) | ($x >> (32 - $n))) & 0xFFFFFFFF}
}
rotl32 0xDEADBEEF 8   ;# 2914971614, same as Tcl
```

The analysis follows values through expressions and simple local
variables. Code that lets values grow beyond 64 bits on purpose and
truncates them much later, as the md5, sha1, and crc32 packages of tcllib do
(they were written for the `int()` of Tcl 8.4, which truncated), still gets
the overflow error.

## Compile errors

A construct the compiler can't handle (see [What compiles](subset.md))
raises an error at the first call of the module, with
`errorCode JITC TCL COMPILE` and the line:

```
jit::proc ::t: yield is not supported yet
    at line 1: yield $x
```

Signature mistakes, such as an unknown type or a bad default, are reported
when the `jit::proc` is defined (`JITC TCL SIGNATURE`).

With `jit::configure -onfail interp`, a module that doesn't compile prints a
warning to stderr and runs interpreted instead.

## Other error codes

| errorCode | meaning |
|---|---|
| `JITC TCL OVERFLOW` | 64-bit integer overflow |
| `JITC TCL COMPILE` | the module did not compile |
| `JITC TCL SIGNATURE` | invalid `jit::proc` signature or options |
| `JITC TCL ESCAPECODE` | `return`/`break`/`continue` inside `jit::tcl` |
| `JITC TCL RETURNCODE` | a called command returned a code the compiled procedure can't pass on |
| `JITC TCL UPVAR0` | `upvar 0` to an unqualified local name |

## Known divergences

- `info level 0` returns the procedure's fully qualified name, not the name
  as it was typed at the call.
- A `jit::proc` that uses `upvar` or `uplevel` with a relative level works
  when called from Tcl, but another `jit::proc` can't call it: the caller has
  no Tcl frame to offer, and this is a compile error in the caller. Plain
  procs that use `upvar` can be called from compiled code without
  restrictions.
