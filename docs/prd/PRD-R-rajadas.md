[PRD]
# PRD-R: uma rajada de mensagens, um turno

> **Situação em 04/12/2026:** R-01 a R-04 executadas na branch `feat/coalescencia-rajadas` ([relatório](../relatorios/PRD-R.md)); falta o piloto (R-05). Decisão do mantenedor (04/12): juntar na fila do chat, depois do inbox (opção B), e não no adaptador do Telegram.

> **Executor:** leia o documento inteiro antes de começar. Execute as histórias **na ordem**, com TDD e um commit por história.

## 1. Contexto

Um texto longo colado no Telegram chega à agente como várias mensagens: o cliente o divide em pedaços de até 4096 caracteres. Hoje cada pedaço vira um turno: a agente responde ao primeiro pedaço sem ter lido o resto, e depois responde a cada pedaço seguinte. O mesmo acontece quando a pessoa manda três mensagens curtas seguidas.

O caminho atual de uma mensagem de pessoa (`channel_kit.dispatch_inbound`):

1. `admit`: a mensagem é gravada no inbox durável (`inbox.receive`), que também descarta a segunda entrega.
2. `dispatch_admitted`: um job por mensagem entra na fila do chat (`chat_lanes.submit_outcome`).
3. O job roda o turno (`run_inbound_turn`) e, ao fim, tira a mensagem do inbox (`finish`).

O Telegram não garante que os pedaços cheguem no mesmo `getUpdates`, então juntar no adaptador exigiria segurar mensagens em memória, depois de confirmar o offset ao Telegram. Juntar **depois** do inbox não perde nada num restart: cada pedaço já está no disco quando espera.

**Objetivo:** mensagens de texto da mesma pessoa, no mesmo chat, que chegam em rajada viram **um** turno, com os textos na ordem de chegada.

## 2. Comportamento

- **O que junta:** mensagem (`InboundMessage`) de texto, de pessoa, que não é comando (não começa com `/`) e não traz mídia (`inbound_media.refs(content) == []`).
- **Espera:** depois de cada parte que junta, a fila do chat espera um intervalo sem parte nova antes de rodar o turno. Cada parte nova reinicia a espera.
  - 2 s depois de uma parte comum;
  - 5 s depois de uma parte com tamanho de corte do canal (Telegram: 3500 caracteres ou mais; Discord: 1800 ou mais), porque quase certamente há continuação;
  - teto de 30 s desde a primeira parte: passado o teto, o turno roda com o que chegou.
- **O que interrompe a rajada:** uma mensagem que não junta (comando, mídia, interação) ou uma mensagem de outra pessoa no mesmo chat (grupo). A rajada pendente vai para a fila **antes**, e a mensagem que interrompeu segue o caminho de hoje, depois dela. A ordem de chegada se mantém.
- **A mensagem do turno:** a última parte, com `content` = os textos das partes unidos por `\n`, e o `reply_to_id` da primeira parte.
- **Inbox:** cada parte é gravada ao chegar, como hoje (a segunda entrega de uma parte continua descartada). Ao fim do turno, **todas** as partes saem do inbox.
- **Recusa e parada:** a rajada juntada passa por `dispatch_admitted` como uma mensagem só: `Rejected` tenta de novo do mesmo jeito; `Draining` deixa todas as partes pendentes no inbox, para serem respondidas depois do restart.
- **Quem junta:** os adaptadores de pessoa com entrada real (Telegram, WhatsApp, Discord) passam a chamar `channel_kit.dispatch_inbound_bursting`, com as esperas de `StartHooks.bursts`. Em produção (`no_start_hooks`) são as padrão; os testes que montam os próprios hooks passam `None` e têm um turno por mensagem, como antes. Slack e Matrix só recebem pelos hooks de teste e não mudam. `dispatch_inbound` continua como é: o canal simulado, a agenda (`registry.inject`) e a recuperação (`dispatch_recovered`) não juntam.

## 3. Fora de escopo

- Juntar as partes recuperadas do inbox depois de um restart: elas são respondidas uma a uma, como hoje.
- Juntar mídia ou mensagens encaminhadas.
- Configurar as esperas pelo `supernova.yaml`: ficam em `coalescer/pure.default_settings`, e os testes as passam pelos hooks.

## 4. Quality gates

Ao fim de toda história:

```bash
gleam format --check src test
gleam build --warnings-as-errors
gleam test
git status --short
```

Os testes não usam `process.sleep` fixo para estabelecer estado: a espera é injetada (milissegundos nos testes) e a sincronização é por `Subject`.

## 5. Histórias

### R-01: as regras, puras

`src/supernova/channel/coalescer/pure.gleam`:

- `joins(message: port.ChannelMessage) -> Bool`: texto, não comando, sem mídia.
- `wait_ms(settings, message) -> Int`: espera comum ou de corte, pelo canal e pelo tamanho (em graphemes) da parte.
- `merge(parts: List(port.ChannelMessage)) -> port.ChannelMessage`: na ordem de chegada.
- `Settings(idle_ms, split_ms, max_ms)` e `default_settings()`.

Testes em `test/channel/coalescer_pure_test.gleam`.

### R-02: o processo que segura a rajada

`src/supernova/channel/coalescer.gleam`: um ator global (como o inbox). Por chave de fila, guarda as partes, quem as mandou e o instante da primeira, e um timer (`process.send_after`) com um token que invalida o timer anterior. Operações:

- `add(key, message, flush)`: junta à rajada da chave (ou abre uma); se a parte é de outra pessoa, solta a rajada anterior antes.
- `flush_now(key)`: solta a rajada da chave, se houver, e só volta depois de entregue (para a mensagem que interrompe entrar depois).
- Soltar uma rajada chama `flush(merged, parts)` uma vez.

Testes em `test/channel/coalescer_test.gleam`, com esperas de poucos milissegundos e o resultado recebido num `Subject`.

### R-03: `dispatch_inbound_coalesced`

Em `channel_kit` (`dispatch_inbound_coalesced_with`): admite cada parte no inbox; se junta, entrega ao coalescer com um `flush` que chama `dispatch_admitted` com a mensagem juntada e um `finish` que tira **todas** as partes do inbox; se não junta, `flush_now` da chave e o caminho de hoje.

Testes em `test/channel/inbox_test.gleam` (ou um arquivo novo ao lado): três partes viram um turno só, com os textos em ordem; um comando no meio solta a rajada antes dele; duas pessoas no mesmo chat não se juntam; ao fim, nada da rajada fica pendente no inbox.

### R-04: os adaptadores

`StartHooks` ganha `bursts: Option(coalescer_pure.Settings)`: `Some(default_settings())` em `no_start_hooks`, `None` nos hooks montados pelos testes. Telegram (polling e updates dos hooks), WhatsApp e Discord (mensagens e interações) passam a chamar `dispatch_inbound_bursting(hooks.bursts, ...)`. Atualizar `docs/PENDENCIAS.md` (item na seção 0.3 e na 3.2) e o relatório em `docs/relatorios/PRD-R.md`.

### R-05: piloto

Colar no Telegram um texto de cerca de 10 mil caracteres e conferir que a agente responde uma vez, ao texto inteiro.
