# Performance

All numbers in this chapter were measured on an AMD Ryzen 7 3700U laptop
(x86_64 Linux) with Tcl 9.0.2, the `mir` backend, and `-O2`, with the
machine otherwise idle. Each figure is the best of several runs. The
benchmarks are in `bench/` and can be rerun.

## Numeric code (`bench/numeric.tcl`)

Small kernels with typed parameters:

| benchmark | interpreted | jit::proc | speedup |
|---|---:|---:|---:|
| `sumsq 1000000` (sum of squares) | 136.9 ms | 1.77 ms | **77x** |
| `fib 25` (recursive calls) | 79.5 ms | 1.24 ms | **64x** |
| `collatz 100000` (longest chain) | 2238 ms | 36.6 ms | **61x** |
| `gcdsum 300` (Euclid on 90000 pairs) | 55.2 ms | 2.24 ms | **25x** |
| `mandel 200 200` (doubles) | 1952 ms | 19.3 ms | **101x** |

Compiling the module of 5 procs (analysis, C generation, and native code)
takes 51 ms.

## A JSON tokenizer in plain Tcl (`bench/json.tcl`)

A character-by-character scanner over a 1 MB JSON document. The string
parameter is typed `string`; nothing else is annotated.

| task | interpreted | jit::proc | speedup |
|---|---:|---:|---:|
| build the list of tokens (304301 tokens) | 559 ms | 62.7 ms | **8.9x** |
| scan only (count tokens) | 499 ms | 12.1 ms | **41x** |

Building the list is dominated by creating 300 thousand Tcl string objects,
which costs the same in both versions. The scan alone runs at 83 MB/s,
within 4.9x of a hand-written re2c validator in C.

## Unmodified tcllib packages (`bench/tcllib.tcl`)

Each package's procedures were redefined as `jit::proc`s **without any
type annotation**, with one module per namespace. Procedures that did not
compile were left interpreted. The workload was timed and the result
compared with the interpreted run; all results are identical.

| package | interpreted | jit::proc | speedup | compile time | procs compiled |
|---|---:|---:|---:|---:|---:|
| sha256 | 216 ms | 63 ms | **3.4x** | 0.31 s | 33/35 |
| blowfish | 44 ms | 17 ms | **2.6x** | 0.23 s | 17/18 |
| aes | 303 ms | 126 ms | **2.4x** | 0.36 s | 30/31 |
| statistics | 44 ms | 29 ms | **1.5x** | 3.2 s | 164/169 |
| rc4 | 58 ms | 39 ms | **1.5x** | 0.17 s | 12/13 |
| ascii85 | 29 ms | 21 ms | **1.4x** | 0.15 s | 6/6 |
| uuencode | 84 ms | 59 ms | **1.4x** | 0.15 s | 6/6 |
| json | 220 ms | 194 ms | 1.1x | 0.10 s | 13/20 |
| des | 71 ms | 71 ms | 1.0x | 0.65 s | 16/20 |
| base32 | 14 ms | 14 ms | 0.9x | 0.13 s | 8/9 |
| soundex | 13 ms | 14 ms | 0.9x | 0.03 s | 1/1 |
| csv | 75 ms | 89 ms | 0.8x | 0.29 s | 14/14 |

md5, sha1, crc32, and crc16 run into the [64-bit limit](errors.md): their
code relies on Tcl's bignums to hold intermediate values.

How to read this table:

- **Arithmetic-heavy code gains the most** (sha256, blowfish, aes), even
  without types. The compiler infers integer types from the operations and
  the masks.
- **Code that mostly calls Tcl commands gains little.** json and csv spend
  their time in `regexp`, `string map`, `split`, and `lsort`, which run the
  same C code either way: profiled, both spend most of their time in Tcl's
  regular expression engine. json's parser procedures also pass variables
  by name with `upvar`, so they stay interpreted.
- **Compile time is paid once per module**, and then once per program
  change: it is usually well under a second; `statistics` compiles 164
  procedures in 3.2 s, and loads them from the
  [compile cache](writing.md#the-compile-cache) in 0.9 s on later runs.

## Making code fast

1. **Keep the hot loop native.** Run `jit::report` and move calls to Tcl
   commands out of the inner loop. `-strict` enforces this.
2. **Type the parameters of hot procedures.** `int`, `double`, and `string`
   let the compiler keep values unboxed from the start. Untyped numbers
   still work, with a run-time check of their type.
3. **Index strings rather than splitting them.** `string index $s $i` on a
   `string` parameter is an array access. `foreach c [split $s ""]` builds
   a list of objects.
4. **Put procedures that call each other in the same module.** Calls inside
   a module are C calls; calls across modules go through the Tcl command.
5. **Avoid passing locals by name in loops** (`scan ... v`, computed
   names, `eval`). They work, but each call mirrors the variables into a
   temporary frame. `regexp`/`regsub` with literal variable names are the
   exception (see [variables passed by name](calls.md#variables-passed-by-name)).
6. **Mask modular arithmetic early.** `& 0xFFFFFFFF` right after the
   operation keeps the computation in 64-bit registers and avoids the
   overflow error.
