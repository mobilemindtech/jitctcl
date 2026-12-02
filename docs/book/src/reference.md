# Command reference

All commands are in the `::jit` namespace, which exports them.

## jit::proc

```
jit::proc name arglist ?rettype? body ?-types spec? ?-module name? ?-strict? ?-inline|-noinline?
```

Defines `name` as a compiled procedure. The procedure is compiled with its
module on the first call of any procedure of the module. See
[Writing jit::procs](writing.md).

- `arglist`: as in `proc`, with optional `name:type` hints.
- `rettype`: optional return type, recognized because the body never
  starts with `-`.
- `-types {p1 t1 ... ?-> ret?}`: types without touching the argument list.
- `-module name`: compilation module; the default is the namespace.
- `-strict`: a call out to Tcl is a compile error.
- `-inline`: always inline it where its module calls it (only a hint for
  recursive procedures).
- `-noinline`: never inline it.

Types: `int`, `double`, `bool`, `char`, `string`, `bytes`, `list`, `dict`, `obj`,
and `void` (return only).

## jit::compile

```
jit::compile ?module ...?
```

Compiles the given modules now instead of on first call, or all modules if
no module is given. Use it to pay the compile time at startup, or to see
compile errors early.

## jit::tcl

```
jit::tcl ?varNames? script
```

Runs `script` interpreted inside a compiled procedure, with the listed
locals (or every local named in the script) visible to it and updated
afterwards. Outside a `jit::proc`, runs `script` in the caller's frame. See
[the hatch](calls.md#the-jittcl-hatch).

## jit::report

```
jit::report procName
```

Compiles the procedure's module if needed and returns a dict:

- `module`: the module name.
- `return`: the inferred return type.
- `calls`: a list of dicts `{line N kind direct|module|tcl command NAME}`,
  one per call the compiled code makes, sorted by line.
- `escapes`: the number of calls out to the Tcl interpreter (`kind tcl`).

## jit::dump

```
jit::dump types|c|mir procName
```

- `types`: dict `{return TYPE variables {name type ...}}` with the inferred
  types. `obj` is a generic Tcl value, `num` a number decided at run time,
  and `link` a variable linked to another frame or namespace.
- `c`: the C source of the procedure's module.
- `mir`: the MIR code of the module, as produced by the backend's C
  compiler.

## jit::configure

```
jit::configure ?-option ?value? ...?
```

With no arguments, returns all options. With one, returns its value.
Otherwise, sets options.

| option | default | meaning |
|---|---|---|
| `-enable` | `1` | `0`: later `jit::proc`s are defined as plain procs |
| `-onfail` | `error` | `interp`: a module that fails to compile runs interpreted, with a warning on stderr |
| `-opt` | `-O2` | backend optimization level (`-O0` … `-O2`) |
| `-backend` | `mir` | `mir` (libjtmir) or `jitc` (the jitc package), if available |
| `-cache` | see below | directory of the compile cache; `""` keeps it in memory only |

## jit::cache

```
jit::cache info|clear
```

`info` returns a dict `{dir DIR hits N misses N memory N}`: the cache
directory, the modules found in the cache and compiled since the package
was loaded, and the entries kept in memory. `clear` forgets the entries in
memory and deletes the files. See
[the compile cache](writing.md#the-compile-cache).

## Environment variables

| variable | meaning |
|---|---|
| `JT_BACKEND` | `mir` or `jitc`: default backend at package load |
| `JT_CACHE` | default compile cache directory (`""`: none on disk); the tests use none unless it is set |
| `JITC_PATH` | where the tests and benchmarks look for the jitc package |
| `JT_LINT` | `1`: the tests also compile the generated C with `gcc -Wall` |
