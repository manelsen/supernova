# Relatório da PRD-R: uma rajada de mensagens, um turno

Branch `feat/coalescencia-rajadas`, 04/12/2026. PRD: [PRD-R-rajadas.md](../prd/PRD-R-rajadas.md).

## O que mudou

| História | Commit | O quê |
|---|---|---|
| R-01 | `feat(rajadas): R-01` | `channel/coalescer/pure`: quais mensagens juntam, quanto esperar (2 s; 5 s depois de uma parte com tamanho de corte do Telegram, ≥3500, ou do Discord, ≥1800; teto de 30 s) e como as partes viram a mensagem do turno. |
| R-02 | `feat(rajadas): R-02` | `channel/coalescer` + `supernova_coalescer_ffi`: um gerente global, como as filas por chat, que segura a rajada de cada chave e a solta depois da espera, no teto, quando outra pessoa escreve ou por `flush_now`. |
| R-03 | `feat(rajadas): R-03` | `channel_kit.dispatch_inbound_coalesced_with`: cada parte entra no inbox ao chegar; a rajada vai à fila como uma mensagem; o fim do turno tira todas as partes do inbox. Comando, mídia e interação soltam a rajada antes. Métrica `channel_bursts_joined_total`. |
| R-04 | `feat(rajadas): R-04` | `StartHooks.bursts` e `dispatch_inbound_bursting`; Telegram, WhatsApp e Discord ligados. |

## Decisões tomadas na execução

- **As esperas vão pelos hooks, não por um global.** Ligar os adaptadores com a espera padrão quebrou 6 testes que mandam uma mensagem e esperam o turno em menos de 2 s. Com `bursts: None` nos hooks dos testes, eles seguem com um turno por mensagem; a junção é coberta por `test/channel/coalesced_dispatch_test.gleam` e `test/channel/coalescer_test.gleam`.
- **Slack e Matrix não mudam:** hoje só recebem pelos hooks de teste.
- **O release roda no gerente.** Soltar a rajada chama `dispatch_admitted`, que espera a resposta da fila (até 1 s). Assim `flush_now` só volta depois de a rajada estar na fila, e a mensagem que a interrompeu entra depois dela.

## Gates

`gleam format --check src test`, `gleam build --warnings-as-errors` e `gleam test` (3040 testes) verdes ao fim da R-04.

## Falta

- ~~R-05, o piloto: colar no Telegram um texto de cerca de 10 mil caracteres e conferir uma resposta só.~~ Feito em 14/12 pelo mantenedor: o texto grande foi colado de uma vez e a agente respondeu **uma vez só**, ao texto inteiro. O PRD fecha com R-01 a R-05.
- Não há teste do polling real do Telegram com a rajada ligada: a ligação no adaptador é uma troca de função, e o comportamento está coberto no `channel_kit`.
