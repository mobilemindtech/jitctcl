# Levantamento: tcllib como `tjit::proc`

Quanto do tcllib compila com o tjit, e o que bloqueia o resto.
Levantamento feito em 2026-12-01, sobre o commit `72fed9a` (fase 3 +
fallback de opcodes), com Tcl 9.0.2.

## Método

    tclsh9.0 survey.tcl TCLLIB/modules pkg ?pkg ...? > out/pkg.txt
    tclsh9.0 aggregate.tcl out/*.txt      # status, motivos, saídas mais comuns
    tclsh9.0 groups.tcl out/*.txt         # recusas por causa raiz

Para cada proc que o pacote define, o script cria uma cópia **sem tipos**
como `tjit::proc`. A cópia fica no mesmo namespace (a resolução de comandos
não muda) e num módulo próprio. Depois o script compila e registra o
resultado. Cada pacote roda num processo separado.

Ressalvas:

- O analisador para no **primeiro** motivo de recusa. Um proc pode ter
  vários bloqueios, e os números abaixo contam só o primeiro de cada.
- Os parâmetros não têm tipo, então valem `string`. Isso infla o grupo
  "números dinâmicos": com `n:int` na assinatura, parte dessas recusas
  some. Outra parte é real, porque valores vindos de `lindex`, `dict get`
  etc. também são strings.
- Entram procs de "cola" (I/O, configuração, OO), que nunca seriam
  candidatos a jit. A taxa geral é um piso, não uma meta.

Pacotes (79 carregados): json, json::write, base32, base64, uuencode,
yencode, ascii85, csv, md5, md4, sha1, sha256, crc32, cksum, sum, crc16,
uuid, uri, textutil (e subpacotes), struct::list, struct::set, math (e 10
subpacotes), soundex, rc4, blowfish, des, aes, ncgi, html, yaml, inifile,
cmdline, bibtex, htmlparse, fileutil, string::token, ripemd160, ripemd128,
otp, asn, md5crypt, tar, units, mime, nmea, png, jpeg, valtype::luhn,
stringprep, unicode::data, javascript, map::slippy, pt::rde, lambda,
term::ansi::code::ctrl, rcs.

## Resultados

| | procs | % |
|---|---:|---:|
| total | 3611 | |
| compilam | 818 | 22,7% |
| … sem nenhuma saída para o Tcl | 237 | 6,6% |
| recusados | 2793 | 77,3% |
| C gerado não compilou (bug do compilador) | **0** | |

### Recusas por causa raiz (primeiro bloqueio)

| causa | procs | % das recusas |
|---|---:|---:|
| variáveis que vivem no Tcl: `variable`, `global`, `upvar`, `namespace upvar`, arrays | 1236 | 44,3% |
| números dinâmicos: string usada como número, comparação ambígua | 640 | 22,9% |
| `args` | 407 | 14,6% |
| `catch`/`try` | 189 | 6,8% |
| comandos que escrevem variáveis: `binary scan`, `regexp`/`regsub`/`scan`/`gets` com variáveis | 139 | 5,0% |
| variável possivelmente não definida | 78 | 2,8% |
| `eval`, nomes de variável calculados, `namespace current` | 47 | 1,7% |
| outros (`lindex` com índice string, `switch` com escapes, `{*}`…) | 57 | 2,0% |

Números dinâmicos por operador: `*` 81, `-` 48, `+` 43, `&` 26, menos
unário 24, `abs()` 21, `<<` 19, `^` 15, `/` 10, `%` 7, `~` 6, `>>` 5.
Comparações ambíguas: `<` 101, `==` 62, `>` 55, `<=` 46, `>=` 23, `!=`
18. Os operadores só de inteiros são minoria (~80). O grosso é aritmética
e comparação, onde o Tcl decide entre int e double em tempo de execução.

No código-fonte do tcllib: `variable` 5416 ocorrências, `global` 356,
`upvar #0` 442, `upvar` relativo (`1`, `2`, `$nivel`) 1144.

### Código quente (cripto, checksums, codificação)

É onde o jit mais rende, e é onde menos compila:

| pacote | compilam | bloqueios típicos |
|---|---:|---|
| md5, md4 | 1/20, 1/19 | `variable` (tabelas), `upvar #0 $token state` (array de estado), `args` |
| sha1, sha256 | 3/24, 3/35 | idem; `&`, `^`, `<<` sobre valores sem tipo |
| crc32, cksum, sum, crc16 | 0/58 | `variable` com a tabela de CRC; `binary scan` |
| aes, des, blowfish, rc4 | 7/82 | `upvar #0` de estado; bit ops sem tipo |
| base32, ascii85, uuencode, yencode | 4/33 | `variable`, `binary scan` |
| json, csv | 7/34 | `upvar` (parser recursivo), `regsub` com variável, `regexp` compilado |
| math::bigfloat, math::numtheory | 11/91 | números dinâmicos |

O padrão é sempre o mesmo. A rotina quente lê uma **tabela de namespace**
(`variable tbl` e depois `lindex $tbl …`) e mantém **estado num array
global** (`upvar #0 $token state`; `set state(A) …`). Além disso, faz
aritmética de bits sobre valores que vêm de listas. Nenhum proc de hash
ou CRC compila hoje.

### Saídas mais comuns nos procs que compilam

Procs do próprio pacote (chamadas entre módulos diferentes no
levantamento), `join`, `split`, `lsort`, `::tcl::namespace::*`,
`::tcl::file::*`, `string repeat`, `string map`/`trim` (fallback),
`binary format`, `open`/`close`.

## Ordem proposta

1. **`args`** (14,6%). Barato: `args` vira um parâmetro `list` com o
   resto dos argumentos.
2. **Variáveis que vivem no Tcl** (44,3%, e é o que bloqueia todo o
   código quente). `variable`, `global`, `upvar #0` e arrays acessados
   pela API (`Tcl_ObjGetVar2`/`Tcl_ObjSetVar2`), por nome resolvido uma
   vez. O `upvar` relativo também funciona quando o `tjit::proc` é chamado
   do Tcl, porque o quadro corrente é o de quem chamou. Chamado direto de
   outro `tjit::proc`, não funciona, já que quem chama não tem quadro. Esse
   caso precisa virar erro de compilação ou forçar a chamada pelo Tcl.
3. **Números dinâmicos** (22,9%). Um tipo `num` (int ou double decidido
   em tempo de execução, com as regras do Tcl). Resolve também a
   consequência descrita em design.md §16: trocar um `tjit::proc` por
   `proc` deixa de quebrar quem usa o resultado como número. Os
   operadores só de inteiros (`& | ^ << >> % ~`) podem converter direto
   com `Tcl_GetWideIntFromObj`, sem ambiguidade.
4. **`catch`/`try`** (6,8%).
5. **Comandos que escrevem variáveis** (5%). Rodar o comando num quadro
   descartável e devolver os valores das variáveis como lista, que o C
   atribui às variáveis locais.

Com 1–3 resolvidos, um re-levantamento deve mostrar a maior parte das
rotinas de hash e CRC compilando. Aí dá para medir o ganho real contra o
Tcl interpretado e contra os aceleradores em C (critcl) do próprio
tcllib.

## Re-levantamento após `args`

Com `args` suportado, os procs que compilam passaram de 818 para **879**
(24,3%), sem nenhum bug de compilador. Dos 407 procs que paravam em
`args`, só 61 compilaram. Os demais pararam no bloqueio seguinte,
principalmente variáveis que vivem no Tcl, que subiram de 1236 para 1407
(51,5% das recusas). Isso confirma a prioridade do próximo passo.

## Re-levantamento após variáveis que vivem no Tcl

`variable`, `global`, `upvar` (1, #0, sem nível), `namespace upvar`,
arrays em variáveis ligadas, nomes qualificados literais, `namespace
current/origin`:

| | antes | depois |
|---|---:|---:|
| compilam | 879 (24,3%) | **1320 (36,6%)** |
| … sem saída para o Tcl | — | 336 |
| recusas por variáveis do Tcl | 1407 | 226 |
| bugs de compilador | 0 | 0 |

Recusas agora (primeiro bloqueio): números dinâmicos **1036 (45,2%)**,
variável possivelmente não definida 224, variáveis 226 (arrays locais
119, `uplevel` 46, `variable` como comando 35), comandos que escrevem
variáveis 204 (`binary scan` à frente), `catch`/`try` 189, `eval` e nomes
calculados 179.

Nos pacotes quentes (hash, CRC, cifras), o bloqueio agora é quase sempre
aritmética de bits sobre valores sem tipo (`lindex $tbl …` e `^`, `<<`,
`&`), além de `binary scan`. O próximo passo são os **números
dinâmicos**.

## Re-levantamento após números dinâmicos

| | antes | depois |
|---|---:|---:|
| compilam | 1320 (36,6%) | **2017 (55,9%)** |
| … sem saída para o Tcl | 336 | 639 |
| bugs de compilador | 0 | 0 |

Recusas agora (primeiro bloqueio, 1594 procs): variável possivelmente não
definida 290, variáveis que vivem no Tcl 268 (arrays locais à frente),
comandos que escrevem variáveis 216 (`binary scan`), `eval` e nomes
calculados 199, `catch`/`try` 189, e "outros" 432, entre eles índices
string em `lindex`/`string index`/`string range` (~135), `return` com
opções calculadas (83), `info level` (40), proc devolvendo números e
strings sem tipo declarado (40), `rand()` (25) e `{*}` (23).

## Re-levantamento após locais não definidas e variáveis por nome

| | antes | depois |
|---|---:|---:|
| compilam | 2017 (55,9%) | **2370 (65,6%)** |
| … sem saída para o Tcl | 639 | 668 |
| bugs de compilador | 0 | 0 |

Recusas agora (1241 procs): variáveis que vivem no Tcl 299 (arrays locais,
`uplevel`, `variable` como comando), `eval` e nomes calculados 215,
`catch`/`try` 189, comandos que escrevem variáveis 42, e "outros" 496: índices
string em `lindex`/`string index`/`string range` (~156), `return` com opções
calculadas (91), proc que devolve números e strings sem tipo declarado (64),
`info level` (41), `subst` (35), `rand()` (25).

## Re-levantamento após índices de strings e catch/try

| | antes | depois |
|---|---:|---:|
| compilam | 2370 (65,6%) | **2575 (71,3%)** |
| … sem saída para o Tcl | 668 | 700 |
| erros internos do gerador | 0 | 1 (corrigido: `incr` de variável ligada por `num`) |

Recusas agora (1036): variáveis que vivem no Tcl 357 (arrays locais,
`uplevel`, `variable` como comando), `eval` e nomes calculados 262,
comandos que escrevem variáveis com nomes calculados 61, e "outros" 356: proc
que devolve números e strings sem tipo declarado (115), `info level` (50),
`rand()` (46), `subst` (35), `{*}` (25), `switch` com escapes (21),
`namespace which` (17), `return -level 2` (16).

## Re-levantamento após tjit::tcl, arrays locais, uplevel, variable $nome

| | antes | depois |
|---|---:|---:|
| compilam | 2575 (71,3%) | **2827 (78,3%)** |
| … sem saída para o Tcl | 700 | 718 |
| bugs de compilador | 0 | 0 |

Recusas agora (784): `eval` e nomes calculados 289, comandos que escrevem
variáveis com nomes calculados 61, variáveis 22, e "outros" 412: proc que
devolve números e strings sem tipo declarado (117), `info level` (58),
`subst` (56), `rand()` (52), `{*}` (25), `switch` com escapes (24),
`namespace which` (20), `return -level 2` (16).

## Re-levantamento após eval/subst, info level, rand(), retornos mistos

| | antes | depois |
|---|---:|---:|
| compilam | 2827 (78,3%) | **3314 (91,8%)** |
| … sem saída para o Tcl | 718 | 795 |
| bugs de compilador | 0 | 0 |

Recusas agora (297): comandos que escrevem variáveis com nomes calculados
68, `eval` com nomes calculados e afins 84, variáveis 23, e "outros" 122:
`{*}` (25), `switch` com escapes (25), `return -level 2` (16), `expr` com
expressão calculada (12), `return -code 7` (7), `vwait`/`trace`/`unset` como
comando (17).

Evolução desde o primeiro levantamento (mesmos 3611 procs):

| etapa | compilam |
|---|---:|
| fase 3 + fallback de opcodes | 818 (22,7%) |
| `args` | 879 (24,3%) |
| variáveis que vivem no Tcl | 1320 (36,6%) |
| números dinâmicos | 2017 (55,9%) |
| locais não definidas, variáveis por nome | 2370 (65,6%) |
| índices de strings, `catch`/`try` | 2575 (71,3%) |
| `tjit::tcl`, arrays locais, `uplevel` | 2827 (78,3%) |
| `eval`/`subst`, `info level`, `rand()`, retornos mistos | 3314 (91,8%) |
| nomes calculados, `expr $e`, `{*}`, `lmap`, opcode `regexp` | **3467 (96,0%)** |

## Re-levantamento após a cauda longa

3314 → **3467 (96,0%)**, sem bugs de compilador. As 144 recusas restantes:
`vwait` (26), `switch` com padrões escapados (25), `return -level 2` e
outros códigos (27), variáveis em formas não suportadas (28), `trace` (6),
`dict append/lappend` em variáveis (4) e casos isolados.
