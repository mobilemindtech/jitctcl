# jitc-tcl

Compila um subconjunto tipado de **Tcl puro** para código nativo em tempo de
execução. O backend padrão é o `libjtmir` (em `native/`), sobre o
[MIR](https://github.com/vnmakarov/mir); o [jitc](https://github.com/cyanogilvie/jitc)
pode ser usado no lugar dele.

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

**Status**: fases 1, 2 e 3 implementadas. Inteiros, doubles e bool, strings,
chars e listas, `foreach`, `switch`, `string is`, `lappend`/`append`,
`error`, chamadas entre `jit::proc` (diretas em C no mesmo módulo) e
saídas para qualquer comando Tcl, com invalidação quando um `jit::proc` é
redefinido, renomeado ou apagado. Comandos que o Tcl compila em opcodes
ainda sem C próprio (`string map/trim`, `dict get`, `lset`, `lreplace`…)
rodam pelo comando Tcl equivalente. Variáveis de namespace, globais e de
quem chamou (`variable`, `global`, `upvar`, arrays, `$::ns::x`) são
acessadas pela API do Tcl. Strings usadas como números são convertidas com
as regras e as mensagens do Tcl, e int ou double é decidido em tempo de
execução quando não dá para saber antes. Ganho de 25–82× em
código numérico; num tokenizador JSON em Tcl puro, 8,6× ao gerar a lista de
tokens e 41× na varredura (a 4,5× de um validador re2c em C). Ver
[docs/design.md §14–18](docs/design.md).

```tcl
jit::proc fib {n:int} {
    if {$n < 2} { return $n }
    expr {[fib [expr {$n-1}]] + [fib [expr {$n-2}]]}
}
fib 25                    ;# compila o módulo na 1ª chamada, depois roda nativo
jit::dump types fib       ;# return int variables {n int}
jit::dump c fib           ;# C gerado
jit::report fib          ;# chamadas e saídas para o Tcl, com linha
# jit::tcl ?nomes? script: um trecho interpretado dentro de um jit::proc
jit::configure -onfail interp   ;# se não compilar, roda interpretado (com aviso)
```

Para compilar o backend: `cd native && make` (baixa o MIR no commit fixado e
gera `lib/libjtmir.so`; precisa de um compilador C e do `tclConfig.sh` do
Tcl 9). Sem nenhum backend, `jit::proc` vira `proc`.

- Design: [docs/design.md](docs/design.md)
- Estudo e protótipo: [docs/estudo.md](docs/estudo.md), `research/poc/`

## Testes e benchmark

Os testes usam o backend padrão (`JT_BACKEND=mir|jitc` para escolher); o jitc,
se usado, é procurado em `$JITC_PATH` ou em `../jitc/build09`.

    tclsh9.0 tests/signature.test
    tclsh9.0 tests/compile.test     # fase 1, diferencial: compilado × interpretado
    tclsh9.0 tests/strings.test     # fase 2: strings, listas, tokenizador JSON
    tclsh9.0 tests/calls.test       # fase 3: saídas, fallback de opcodes, módulos, invalidação
    tclsh9.0 tests/vars.test        # variable/global/upvar, arrays, nomes qualificados
    tclsh9.0 tests/numbers.test     # números dinâmicos, comparações decididas em execução
    JT_LINT=1 tclsh9.0 tests/strings.test   # + compila o C gerado com gcc -Wall
    tclsh9.0 bench/numeric.tcl
    tclsh9.0 bench/json.tcl ?KB?
