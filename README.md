# jitc-tcl

Compila um subconjunto tipado de **Tcl puro** para código nativo em tempo de
execução, usando o [jitc](../jitc) (libslimcc + MIR) como backend.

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
```

Todo `jit::proc` também é uma `proc` Tcl válida. Sem o jitc, ele roda
interpretado.

**Status**: fase 1 implementada. Inteiros, doubles e bool, controle de
fluxo, funções matemáticas e chamadas entre `jit::proc` do mesmo módulo.
Ganho de 25–86× sobre o interpretador nos benchmarks numéricos (ver
[docs/design.md §14](docs/design.md)). Strings e listas chegam na fase 2.

```tcl
jit::proc fib {n:int} {
    if {$n < 2} { return $n }
    expr {[fib [expr {$n-1}]] + [fib [expr {$n-2}]]}
}
fib 25                    ;# compila o módulo na 1ª chamada, depois roda nativo
jit::dump types fib       ;# return int variables {n int}
jit::dump c fib           ;# C gerado
jit::configure -onfail interp   ;# se não compilar, roda interpretado (com aviso)
```

Requer o jitc ≥ 0.9 no `auto_path`. Sem ele, `jit::proc` vira `proc`.

- Design: [docs/design.md](docs/design.md)
- Estudo e protótipo: [docs/estudo.md](docs/estudo.md), `research/poc/`

## Testes e benchmark

Os testes procuram o jitc em `$JITC_PATH` ou em `../jitc/build09`.

    tclsh9.0 tests/signature.test
    tclsh9.0 tests/compile.test     # diferencial: compilado × interpretado
    tclsh9.0 bench/numeric.tcl
