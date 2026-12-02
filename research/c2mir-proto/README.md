# Protótipo: backend próprio sobre o c2mir do MIR oficial

> Concluído: o protótipo virou o backend `native/jtmir.c` (docs/design.md §19).

Pergunta: o jitc-tcl precisa do jitc (Cyan Ogilvie: libslimcc + forks do
slimcc e do MIR), ou dá para ter um backend próprio direto sobre o MIR
oficial (`vnmakarov/mir`, MIT), que já traz um compilador C (c2mir)?

Feito em 2026-12-01.

## O que foi feito

- `c2mirtcl.c` (~200 linhas): extensão Tcl com `c2mir::compile code ?-O n?
  ?-lazy b?`, `c2mir::bind cmd handle symbol` e `c2mir::release handle`. Uma
  unidade (um `MIR_context`) vive enquanto houver o handle ou algum comando
  ligado a ela. O último libera o código. Símbolos externos são resolvidos
  com `dlsym` no processo. Os erros do c2mir e do MIR viram erros Tcl.
- `jit::configure -backend jitc|c2mir` (ou `$JT_BACKEND`). A extensão é
  carregada de `$JT_C2MIR`.

Para reproduzir:

    git clone --depth 1 https://github.com/vnmakarov/mir.git mir
    (cd mir && make -j8 libmir.a)
    gcc -shared -fPIC -O2 -o libc2mirtcl.so c2mirtcl.c -Imir mir/libmir.a -ldl -lm -lpthread
    JT_C2MIR=$PWD/libc2mirtcl.so JT_BACKEND=c2mir tclsh9.0 ../../tests/numbers.test

## Resultados

**Correção:** as 6 suítes (150 verificações) passam nos dois backends, com
`JT_LINT=1`. Apareceu uma diferença real: geramos declarações logo depois de
rótulos (`L58: Tcl_Obj *x = …`), o que só o C23 aceita. O c2mir é C11. O
codegen agora emite `L58: ;`, que é válido nos dois.

**Desempenho** (Ryzen 7 3700U, Tcl 9.0.2):

| | jitc 0.9 | c2mir -O2 | c2mir -O3 |
|---|---:|---:|---:|
| compilação, módulo numérico (5 procs) | 68 ms | 141 ms | 129 ms |
| compilação, módulo JSON | 84 ms | 175 ms | — |
| sumsq / fib / collatz / gcdsum / mandel | 68× / 59× / 63× / 24× / 88× | 63× / 50× / 49× / 27× / 109× | 70× / 49× / 48× / 22× / 106× |
| JSON: tokens / varredura | 8,5× / 43× | 8,5× / 30× | — |

**De onde vem o tempo de compilação no c2mir:** `#include <tcl.h>` sozinho
custa **36 ms**, e o `runtime.h` (30 KB) mais 31 ms. São 67 ms fixos por
módulo antes do nosso código, que tem uns 7 KB.

**Memória:** o código é liberado ao recompilar. Em 400 recompilações, o RSS
cresce ~3 MB com o c2mir (~9 KB por recompilação, sobre uma base de 52 MB) e
fica estável em 22 MB com o jitc. Precisa ser investigado (valgrind).

## Conclusões

- **Viável.** O backend próprio coube em ~200 linhas de C e passou em todos
  os testes na primeira rodada completa. A única mudança no compilador foi a
  dos rótulos, que deixa o C mais portável.
- **Como está, perde para o jitc:** compila 2× mais devagar e gera código
  de 0,7× a 1,2× (melhor no `mandel`, pior no `collatz` e na varredura JSON).
- **O tempo de compilação tem conserto óbvio num backend próprio** (pelo
  jitc não dá): trocar o `tcl.h` por um cabeçalho mínimo com o que o código
  gerado usa, e compilar os helpers grandes do `runtime.h` uma vez com gcc,
  dentro da extensão, deixando no cabeçalho só macros e funções pequenas.
  Estimativa pelas medidas acima: ~10–15 ms por módulo, contra 57 ms do jitc
  e 67 ms fixos do c2mir hoje. Os helpers compilados com gcc também ficariam
  mais rápidos que os gerados pelo MIR.
- **A qualidade do código gerado** é a diferença que resta. O fork do MIR
  usado pelo jitc tem inlining adiado, e o slimcc pode gerar MIR melhor que o
  c2mir. Medir caso a caso (collatz, varredura JSON) antes de concluir.

## Segunda rodada: cabeçalho mínimo, helpers pré-compilados, peephole de saltos

1. **Runtime dividido** (`lib/rt.h` + `lib/rt_impl.c`) e **`lib/rt_tcl.h`**
   gerado do `<tcl.h>` instalado por `tools/gen_rt_tcl.tcl` (34 protótipos,
   conferidos contra o `<tcl.h>` pelo próprio gerador). No c2mir, cada
   módulo processa só `rt_tcl.h` + `rt.h` (18 KB); os 51 helpers vêm da
   extensão, compilados com gcc -O2.
2. **Causa da lentidão no collatz**: o c2mir compila `if (c) goto L;` como
   desvio invertido em torno de um salto (`b!c Lskip; jmp L; Lskip:`), e o
   gerador do MIR mantém o salto extra. O compilador C é a causa, não o
   gerador: o c2mir sobre o gerador do fork do jitc dá o mesmo tempo. A
   extensão reescreve o padrão para `bc L` antes de carregar o módulo
   (`JumpPeephole`: só desvios de inteiros, só quando os rótulos removidos
   não têm outras referências).

| | jitc 0.9 | c2mir (antes) | c2mir (agora) |
|---|---:|---:|---:|
| compilação de módulo, Tcl aquecido | 22,7 ms | — | **10,2 ms** |
| compilação de módulo, primeira | 47 ms | — | 23 ms |
| sumsq / fib / collatz / gcdsum / mandel | 68× / 61× / 64× / 24× / 89× | 63× / 50× / 49× / 27× / 109× | 68× / 65× / 64× / 25× / 114× |
| JSON tokens / varredura | 8,6× / 43,7× | 8,5× / 30× | 9,4× / 44,0× |
| varredura JSON ÷ validador re2c em C (mesma rodada) | 4,56× | 6,08× | 4,55× |
| RSS em 400 recompilações | 22 MB, estável | 52→55 MB | **12 MB, estável** |

As 6 suítes passam nos dois backends, com `JT_LINT=1` nas duas montagens
(cabeçalho completo e mínimo).

**Conclusão:** um backend próprio sobre o MIR oficial (MIT) empata ou supera
o jitc em velocidade do código gerado, compila 2,2× mais rápido e usa metade
da memória. O que falta para substituir o jitc: empacotamento (build da
extensão e do MIR por plataforma), Tcl stubs, threads (o protótipo usa um
`jmp_buf` global), mensagens de erro de compilação com linha e coluna, e
`-g`.
