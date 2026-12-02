# Getting started

## Installing a release

Each [release](https://github.com/mobilemindtech/jitctcl/releases) has a
prebuilt package per platform: Linux (x86_64, aarch64), macOS (arm64,
x86_64), and Windows (x86_64). Unpack it into a directory on your Tcl's
`auto_path`, such as `/usr/local/lib/tcl9.0`, or add the directory you
unpacked it in:

```tcl
lappend auto_path /path/to/dir      ;# the directory holding jitc-tcl0.1/
package require jitc::tcl
```

One package works with any Tcl 9.0.x or 9.1.x.

## Building the backend

The default backend, `libjtmir`, is a small C library built on
[MIR](https://github.com/vnmakarov/mir) and its C compiler, c2mir. The
Makefile fetches MIR at a pinned commit and builds it:

```sh
git clone https://github.com/mobilemindtech/jitctcl.git
cd jitctcl/native
make            # produces ../lib/libjtmir.so (.dylib, .dll)
```

The build needs `cc`, `git`, and the `tclConfig.sh` of Tcl 9.0 or 9.1. The
Makefile finds it through `tclsh9.0`; set `TCLSH=...` (for example
`TCLSH=tclsh9.1`) or `TCLCONFIG=...` to choose another. The library uses Tcl
stubs and only stub slots present in every Tcl 9, so one build works with
any Tcl 9.0.x or 9.1.x.

The first build of a checkout also regenerates `lib/rt_tcl.h`, the small Tcl
header the generated code is compiled with, for the platform's types. On
Windows, build in an MSYS2 MinGW-w64 shell (`mingw-w64-x86_64-gcc`, `make`,
`git`) against a Tcl built there; `tools/smoke.tcl` checks a new build
stage by stage.

`make install` (from the top directory) installs the package into a directory
on that Tcl's `auto_path`; `PKGDIR=...` chooses another, and `DESTDIR=...`
stages it for packaging. `make test` runs the test suites.

Or use the checkout directly: the package itself is plain Tcl in `lib/`. Put
that directory on your `auto_path`:

```tcl
lappend auto_path /path/to/jitctcl/lib
package require jitc::tcl
```

If `libjtmir.so` is missing and the optional
[jitc](https://github.com/cyanogilvie/jitc) package is not installed either,
the package still loads, and `jit::proc` defines ordinary procs.

## Your first jit::proc

```tcl
package require jitc::tcl

jit::proc fib {n:int} {
    if {$n < 2} { return $n }
    expr {[fib [expr {$n-1}]] + [fib [expr {$n-2}]]}
}

puts [fib 25]                  ;# 75025: compiles the module, then runs natively
puts [jit::dump types fib]     ;# return int variables {n int}
```

`n:int` tells the compiler that `n` is an integer. The compiler infers the
return type and the types of the local variables. Without the hint, `fib`
still compiles, but `n` arrives as a generic Tcl value, and the arithmetic
checks its type at run time.

Calling `fib` with a value that is not an integer gives the same error as
Tcl:

```tcl
fib abc   ;# expected integer but got "abc"
```

## Looking inside

```tcl
jit::dump types fib     ;# inferred types of the return value and locals
jit::dump c fib         ;# the C generated for fib's module
jit::dump mir fib       ;# the MIR code of the module
jit::report fib         ;# calls the compiled code makes, with line numbers
```

`jit::report` is the main tool for performance work. It lists every place
where compiled code calls back into the Tcl interpreter. See
[Calling Tcl](calls.md).

## Running the tests

```sh
tclsh9.0 tests/all.tcl                  # every suite; exit status 1 on any failure
tclsh9.0 tests/all.tcl calls vars       # some suites
JT_LINT=1 tclsh9.0 tests/all.tcl        # also compiles the generated C with gcc -Wall
JT_BACKEND=jitc tclsh9.0 tests/all.tcl  # with the jitc backend
```

The GitHub workflow `tests` runs every suite, with `JT_LINT=1`, on Tcl
9.0.0, 9.0.4, and 9.1.0.
