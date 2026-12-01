# Estudo: JIT para Tcl (2026-12-01)

Resumo do estudo que motivou o jitc-tcl.

## Projetos existentes analisados

| projeto | abordagem | situação |
|---|---|---|
| Tcl 9.1.1 (`../tcl`) | interpretador de bytecode (`tclExecute.c`, ~10,6 mil linhas, ~190 opcodes) | ativo |
| tclquadcode (`../llvm/tclquadcode`) | bytecode → quadcode (SSA) → ~35 passes → LLVM IR | parado; Tcl 8.6 e llvmtcl/LLVM 3.9 |
| jitc (`../jitc`) | compila C em memória; 0.9 usa libslimcc + MIR | ativo; base escolhida |

## Pontos de encaixe no core (caso se queira um JIT transparente no futuro)

- `TclNRInterpProcCore` chama `TclNRExecuteByteCode` (`tcl/generic/tclProc.c:1795`).
- `ByteCode` (`tcl/generic/tclCompile.h:508`) já tem `compileEpoch`/`nsEpoch`
  para invalidação, verificados em `INST_START_CMD` (`tclExecute.c:2413`).
- Obstáculos: NRE/corrotinas ("cannot yield: C stack busy",
  `tclBasic.c:9644`), redefinição de comandos, `upvar`/traces, shimmering,
  bignum, `interp cancel`/limits e TIP 280.

## Protótipo (`research/poc`)

Tradutor em Tcl de `getbytecode` para C, compilado com `gcc -O2` e carregado
com `load`. Tem dois backends:

- **boxed**: mantém a semântica de `Tcl_Obj*` e elimina só o dispatch;
- **unboxed**: `Tcl_WideInt` com guardas, verificação de overflow e fallback
  para a versão interpretada.

Medição com Tcl 9.0.2 num Ryzen 7 3700U (`research/poc/bench.out`):

| benchmark | interp | boxed | unboxed |
|---|---|---|---|
| `f 1000000` (soma de quadrados) | 156 ms | 287 ms (0,5×) | 0,83 ms (189×) |
| `fib 25` | 92,6 ms | 67 ms (1,4×) | 0,56 ms (165×) |
| `g 200000` (`lappend`/`string length`) | 83 ms | 123 ms (0,7×) | — |

Os resultados batem com o interpretador em todos os casos. O fallback
também foi verificado: com argumento double e com overflow para bignum, a
resposta é a mesma do interpretador.

### Conclusões

1. O dispatch do TEBC é barato. O custo está no boxing, no refcount, no
   despacho genérico de tipos e na chamada de comandos.
2. Uma extensão que só use a API pública (stubs) **perde** para o TEBC se
   mantiver `Tcl_Obj` no laço quente. O ganho exige valores desempacotados.
3. Os ~170–190× são do `gcc -O2` sobre C puro. Com MIR e mais guardas,
   espera-se menos, mas ainda na casa de dezenas de vezes para código
   numérico e de strings.

## Validação com jitc 0.9 (libslimcc + MIR)

O mesmo C "unboxed" foi compilado pelo jitc 0.9 (build em `../jitc/build09`)
em vez do gcc (`research/poc/mirbench.tcl` e `research/poc/mir-overflow.tcl`):

| variante | `f 1e6` | `fib 25` | compilação |
|---|---|---|---|
| interpretado | ~140 ms | ~83 ms | — |
| gcc -O2 (referência) | 0,83 ms (189×) | 0,56 ms (165×) | ~260 ms (processo externo) |
| MIR, `__builtin_*_overflow` | ~2× | ~1× | — |
| MIR, overflow manual, arrays `S[]`/`L[]` | 5,3 ms (26×) | 2,8 ms (29×) | 17 ms |
| MIR, overflow manual, **variáveis escalares** | 5,5 ms (27×) | 1,4 ms (**59×**) | 28 ms |

O laço puro sem verificação de overflow roda em ~1 ms no MIR (próximo do
gcc). O que separa os 5,5 ms de `f` desse ~1 ms é a verificação de overflow
da multiplicação.

### Regras para o gerador de código (MIR)

1. **Não usar `__builtin_{add,sub,mul}_overflow`**: no slimcc/MIR eles são
   ~70–100× mais lentos que uma verificação manual. Usar helpers
   `static inline` (soma/subtração por XOR de sinais; multiplicação com
   fast path para operandos de 32 bits).
2. **Uma variável C por valor** (SSA → escalares), nunca arrays para a pilha
   ou as locais: o MIR não promove arrays para registradores.
3. Atenção a `Tcl_WideInt` (`long long`) × `int64_t` (`long`): ponteiros
   incompatíveis. Usar sempre `Tcl_WideInt`/`Tcl_WideUInt`.
4. Inferir intervalos de valores (ex.: contador de laço limitado por
   `string length`) para **eliminar** verificações de overflow onde for
   provado que não ocorre é a próxima otimização de maior impacto.
5. Compilação: ~5 ms para uma cdef mínima e ~17–28 ms para esta. Isso
   justifica a compilação preguiçosa e por módulo.

Daí a decisão: um **subconjunto tipado de Tcl compilado via jitc**, em vez
de um JIT transparente.
