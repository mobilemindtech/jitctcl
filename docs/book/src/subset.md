# What compiles

tjit reads the **bytecode** that Tcl itself produces for the procedure
body, so any syntax Tcl accepts is parsed the same way. The question is what
each bytecode operation becomes. There are three possible outcomes:

1. **Native code**. Most of the core language becomes C.
2. **A call out to Tcl**. Any other command runs the real Tcl command, with
   the values the compiled code has, and the code continues natively. This is
   always correct, but it costs a command invocation. `tjit::report` lists
   these calls.
3. **Refused at compile time**, with a message that points at the line. This
   happens only for the few constructs that need the procedure's own Tcl call
   frame, which a compiled procedure does not have.

## Compiled to native code

- **Variables**: `set`, `incr`, `append`, `lappend`, `unset`,
  `info exists`, on locals, namespace variables (`variable`, `global`,
  `::ns::x`), and variables of other frames (`upvar`). A variable linked
  on some paths only (`if {$m} { upvar 1 $name v }`) also compiles: where
  it is not linked it is an unset local, so reading it fails as in Tcl and
  `info exists` gives 0, but writing it there is an error
  (`TJIT UNLINKED`).
- **Variables passed by name between `tjit::proc`s**: a procedure that
  links a parameter with `upvar 1 $name v`, called from another
  `tjit::proc` of the same module, gets the caller's variable by reference:
  a direct C call, no Tcl frame.
- **Arrays**: local arrays (`set a($k) ...`, `incr count($c)`,
  `array set/get/names/size/exists/unset`) and namespace or global arrays.
  A local array that is never passed by name is a hash table of the call,
  with Tcl's hash and iteration order.
- **Expressions**: every `expr` operator, the common math functions, and
  integer/double/boolean arithmetic with Tcl's semantics. Functions that need
  the interpreter, such as `rand()` and user `tcl::mathfunc`s, call Tcl.
- **Control flow**: `if`, `while`, `for`, `foreach` (multiple variables and
  lists), `lmap`, `switch` (`-exact`, `-glob`, `-regexp`), `break`,
  `continue`, `return` (including `return -options`, and `return -code`
  / `-level` with literal values: `return -level 2`, `return -code break`,
  custom codes, passed between compiled procedures as in Tcl), `error`,
  `throw`, `catch`, `try/on/trap/finally`, `tailcall` (see
  [Calling Tcl](calls.md#tailcall)).
- **Strings**: `string index|range|length|first|last|equal|compare|cat`,
  `string is <class>`, `string map` with a single pair, `eq`/`ne`/`in`/`ni`,
  indexes such as `end-1` and `$i+1`.
- **Lists**: `list`, `lindex`, `llength`, `lrange`, `lappend`, `lset` on a
  local list (modified in place when not shared), `lassign`.
- **Dicts**: `dict get`, `dict exists`, `dict for`, `dict map`,
  `dict merge`, `dict filter` by key or value, and `dict set`, `dict unset`,
  `dict incr`, `dict lappend`, `dict append`, `dict update`, `dict with` on
  locals and on linked variables (`upvar`, `global`). Forms Tcl does not
  compile to bytecode (`dict incr d k $n`, `dict lappend d k a b`,
  `dict filter ... script`) call Tcl with the variables mirrored.
- **`binary scan`** with literal variable names: no Tcl frame. With a
  format known at compile time (a literal, or one built from literals and
  locals such as `"@${pos}cu"`), the fields are read from the bytes
  straight into typed locals.
- **Regular expressions**: `regexp` with a literal pattern.
- **Calls** to other `tjit::proc`s: direct C calls within a module.
- `{*}` expansion, computed variable names (`set $name v`), `eval`,
  `subst`, `expr $e`, `uplevel`, and `info level`. These work by mirroring
  the locals into a Tcl frame, so they are correct but slower. See
  [Calling Tcl](calls.md).

## Called out to Tcl

Everything else. Examples include `lsort`, `string trim`, `format`, `scan`,
`puts`, `apply`, `namespace eval`, `coroutine`, I/O, and your own procs.
Commands that read or write variables by name, such as `scan $s %d v`,
`regexp ... match`, `gets $ch line`, and `upvar 1 $name x` in the callee,
work. The named locals are passed in a temporary frame and read back after
the call.

## Refused

| construct | why | what to do |
|---|---|---|
| `yield`, `yieldto` | compiled code can't be suspended | keep the coroutine body as a proc |
| `tailcall` inside `catch`/`try` | the caught script would have to end the procedure | move it out of the `catch` |
| `info frame`, `info locals`, `info vars` | inspect the proc's frame | `tjit::tcl` hatch or a plain proc |
| `vwait`, `trace` on a local | need a Tcl variable that lives in a frame | use a namespace variable |
| a call, inside a loop, of a `tjit::proc` that may `return -code break`/`continue` | the loop would have to be left from the middle of the call | a plain proc, or `catch` around the call |
| `switch` with backslash escapes in patterns given as separate words, or with `-matchvar`/`-indexvar` | Tcl doesn't compile that switch (the form with one braced list of patterns is rewritten as `if`/`elseif` and compiles) | one braced list, or `if`/`elseif` with `eq` |
| calling, from a `tjit::proc`, a `tjit::proc` that uses `upvar`/`uplevel` with a relative level, except `upvar 1 $param v` within one module | the callee needs its caller's Tcl frame | put both in the same module, make the callee a plain proc, or pass and return values |

A module that contains a refused procedure does not compile. Either fix the
procedure, move it to its own `-module`, wrap the fragment in
[`tjit::tcl`](calls.md#the-jittcl-hatch), or set
`tjit::configure -onfail interp`.

## Coverage on real code

As a check of coverage, every procedure of tcllib 2.0 (3611 procs, no type
annotations) was declared as a `tjit::proc` and compiled: **3534 compile
(97.9%)** and none triggers a compiler error. The rest use the constructs in
the table above.
