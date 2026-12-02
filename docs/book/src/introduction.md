# Introduction

**jitc-tcl** compiles Tcl procedures to native machine code at run time. You
write ordinary Tcl and declare the procedure with `jit::proc` instead of
`proc`:

```tcl
package require jitc::tcl

jit::proc collatz {limit:int} {
    set best 0; set arg 0
    for {set n 1} {$n < $limit} {incr n} {
        set x $n; set steps 0
        while {$x != 1} {
            if {$x % 2 == 0} { set x [expr {$x / 2}] } else { set x [expr {3*$x + 1}] }
            incr steps
        }
        if {$steps > $best} { set best $steps; set arg $n }
    }
    return $arg
}

collatz 100000   ;# compiled on the first call, then ~60x faster than interpreted
```

The first call compiles the procedure, and every procedure defined with it in
the same namespace, to C, and then to machine code in memory. Later calls run
the native code.

## The central rule

**Every `jit::proc` is also a valid Tcl `proc`.** Type hints such as
`limit:int` are optional, and they are stripped when the code runs
interpreted. Without a backend, or with `jit::configure -enable 0`, a
`jit::proc` is just a `proc`. If the compiler can't handle a procedure, it
either reports an error or, with `-onfail interp`, falls back to the
interpreter. Both versions give the same result, and the test suite checks
this for every case by running each one both ways.

## What you get

- **Numeric code**: 25–100x faster than the interpreter. Integers, doubles,
  and booleans live in machine registers, and calls between `jit::proc`s are
  direct C calls.
- **String and list scanning**: 9–41x faster on a JSON tokenizer written in
  plain Tcl. Strings are indexed as Unicode arrays, and the hot loop never
  goes back to the interpreter.
- **Unmodified library code**: 97% of tcllib's procedures (3525 of 3611)
  compile without type annotations. Real packages such as sha256, aes, and
  blowfish run 2.4–3.5x faster. Glue code that mostly calls other Tcl
  commands runs at about the interpreter's speed.

See [Performance](performance.md) for the numbers and for what makes code
fast or slow.

## What it is not

- It is not a transparent JIT for all Tcl. Only code declared with
  `jit::proc` is compiled.
- It doesn't change the Tcl core. It is a regular package that needs a C
  compiler only to build its backend.
- A few constructs are refused, such as coroutines, `vwait`, and
  `info frame`. The `jit::tcl` hatch runs such a fragment interpreted
  inside a compiled procedure.

## Requirements

- Tcl 9.0 or 9.1 (tested on 9.0.0, 9.0.2, 9.0.4, and 9.1.0).
- Linux (x86_64, aarch64), macOS (arm64, x86_64), or Windows (x86_64, built
  with MinGW-w64), all tested in CI. MIR also supports ppc64, s390x, and
  riscv64, which are untested.
- A C compiler and git to build the backend once.

## Status

This is a young project. The compiler is tested differentially: every test
runs compiled and interpreted, and the results must be identical. The tests
run on both backends with the generated C also checked by `gcc -Wall`.
Expect rough edges, and report programs whose compiled result differs from
the interpreted one. Those are bugs.
