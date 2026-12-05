# R1: o Telegram não cai por timeout — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** O polling do Telegram nunca entra em pânico por timeout: o `getUpdates` lento vira `Error(TimeoutError)` e entra no backoff, e o loop segue.

**Architecture:** O HTTP do `getUpdates` passa a usar `supernova_telegram_ffi:send/5` com `recv_timeout` explícito (`polling_timeout` s + folga). Toda chamada síncrona do loop ao poller troca `actor.call` (pânico no timeout) por envio + `process.receive` com timeout maior que o do HTTP, devolvendo `Error(TimeoutError)`.

**Tech Stack:** Gleam 1.19.2, gleam_otp 1.3, hackney via FFI, gleeunit, `test/telegram_fake.gleam` (mist local).

**Spec:** `docs/prd/PRD-R-fenix.md` (épico R1, issue #127) e `docs/rfc/RFC-R-fenix.md` seção 4. Na branch `docs/atualiza-roadmap` / PR #132.

## Global Constraints

- Gleam 1.19.2; formatar só os arquivos tocados.
- Sem rede real; só o `telegram_fake` em loopback.
- Sem `process.sleep` fixo nos testes para estabelecer estado; esperar por mensagens com `process.receive(..., within:)`.
- Regra de timeouts (RFC 4): `timeout_do_chamador > timeout_do_chamado + margem`.
- Nenhuma mensagem de erro inclui a URL (ela carrega o token).
- Fora do escopo do R1: token rejeitado continua em backoff (vira queda no R3, D7); supervisão (R2/R3); mover o offset para o loop (R3).
- Um commit por história (R1-01, R1-02), com a falha do teste registrada na mensagem. A PR leva `Closes #127`.

## Review Focus

1. Poller ocupado com um long poll quando o loop pede `GetState`: o loop espera o suficiente e não entra em pânico (coberto pela ordem dos timeouts: o `GetState` espera `call_timeout_ms`).
2. Telegram que aceita a conexão e não responde: `recv_timeout` explícito encerra o pedido (Task 1, teste com `hang`).
3. Poller morto ou que não responde: `start_polling_loop_reporting` devolve `Error(TimeoutError)` em vez de pânico (Task 2).
4. Resposta atrasada de um `getUpdates` que já deu timeout na chamada: com `call_timeout_ms` > connect + recv, não acontece; documentado no doc-comment de `call_timeout_ms`.
5. `polling_timeout` 0 (testes) ou 100 (máximo): `recv_timeout_ms` sempre positivo e maior que o long poll.

---

### Task 1 (R1-01): `getUpdates` com timeout explícito e sem pânico

**Files:**
- Modify: `src/supernova/adapters/telegram.gleam` (Config, `new_config`, `get_updates`, `fetch_updates`)
- Modify: `test/telegram_fake.gleam` (adicionar `hang`)
- Test: `test/adapters/telegram_live_test.gleam`

**Interfaces:**
- Produces:
  - `Config.poll_grace_ms: Int` (padrão `10_000`) e `pub fn with_poll_grace_ms(config: Config, ms: Int) -> Config`
  - `pub fn recv_timeout_ms(config: Config) -> Int` = `polling_timeout * 1000 + poll_grace_ms`
  - `pub fn call_timeout_ms(config: Config) -> Int` = `30_000 (connect) + recv_timeout_ms + poll_grace_ms`
  - `pub fn get_updates_within(poller: Poller, waiting: Int) -> Result(List(Update), TelegramError)`; `polling_loop` usa `call_timeout_ms` do config que o `GetState` devolve.
  - `telegram_fake.hang(fake, method)`: o próximo pedido a `method` nunca é respondido.

- [ ] **Step 1: testes que falham**
  - `slow_get_updates_times_out_and_the_loop_goes_on_test`: config com `with_poll_grace_ms(300)`, `hang(fake, "getUpdates")`, depois `queue` de `updates_body([#(7, "oi")])`. Espera `Ok(Error("telegram poll timed out"))` em `reports` (within 5000) e depois `Ok(7)` em `updates` (within 5000).
  - `get_updates_within_returns_timeout_when_the_poller_is_silent_test`: `let silent = process.new_subject()`; `telegram.get_updates_within(silent, 50)` deve ser `Error(telegram.TimeoutError)`.
  - `recv_timeout_covers_the_long_poll_test`: `new_config("t") |> recv_timeout_ms` == `40_000`; `call_timeout_ms` == `80_000`.
- [ ] **Step 2:** `make test-only T="test/adapters/telegram_live_test.gleam"` — falha (funções não existem).
- [ ] **Step 3: implementar**
  - `fetch_updates` chama `supernova_telegram_ffi:send("GET", url, headers, "", recv_timeout_ms(config))` por um `@external` novo, mapeia o `Response` para `handle_response`, e `"timeout"` para `TimeoutError`; outro erro para `HttpError(motivo)` sem URL.
  - `get_updates_within`: `let reply = process.new_subject()`, `process.send(poller, GetUpdates(reply))`, `process.receive(reply, waiting)` → `Error(Nil)` vira `Error(TimeoutError)`.
  - `get_updates(poller)` mantém a assinatura e usa `call_timeout_ms(new_config(""))` como espera padrão (compatibilidade); `polling_loop` usa `get_updates_within(poller, call_timeout_ms(state.config))`.
  - `telegram_fake.hang`: mensagem `Hang(method)` guarda o método num conjunto; `Answer` para método em espera não responde (remove do conjunto) e deixa o `serve` esperando.
- [ ] **Step 4:** mesmo comando — passa.
- [ ] **Step 5: commit** `fix(telegram): getUpdates lento vira erro, não pânico (R1-01)` com a saída da falha do Step 2.

### Task 2 (R1-02): as outras chamadas do loop ao poller sem pânico

**Files:**
- Modify: `src/supernova/adapters/telegram.gleam` (`start_polling_loop_reporting`, `polling_loop`)
- Test: `test/adapters/telegram_live_test.gleam`

**Interfaces:**
- Consumes: `call_timeout_ms`, `get_updates_within` (Task 1).
- Produces: `fn ask(poller: Poller, waiting: Int, make: fn(Subject(a)) -> PollingMessage) -> Result(a, TelegramError)`, privada, usada por `StartPolling` e `GetState` no loop.

- [ ] **Step 1: teste que falha** `silent_poller_does_not_crash_the_loop_test`: `let silent = process.new_subject()`; `telegram.start_polling_loop_reporting(silent, fn(_) { Nil }, fn(_) { Nil })` deve ser `Error(telegram.TimeoutError)` (hoje entra em pânico).
- [ ] **Step 2:** rodar — falha com pânico `callee did not send reply before timeout`.
- [ ] **Step 3: implementar** `StartPolling` com `ask(poller, 1000, StartPolling)`; no `polling_loop`, `GetState` com `ask(poller, call_timeout_ms(config_conhecido), GetState)`: o loop guarda o config lido no primeiro `GetState` bem-sucedido (o primeiro usa `call_timeout_ms(new_config(""))`). `Error` no `GetState` vira `report(Error(describe_poll_error(TimeoutError)))`, backoff e nova volta. `stop_polling` e `get_poller_state` públicos ficam como estão (fora do loop).
- [ ] **Step 4:** rodar — passa; rodar também `test/adapters/telegram_channel_test.gleam test/adapters/telegram_test.gleam`.
- [ ] **Step 5: gates** `gleam format --check src test` (só arquivos tocados), `gleam build --warnings-as-errors`, `make coverage`.
- [ ] **Step 6: commit** `fix(telegram): o loop de polling não entra em pânico com o poller lento (R1-02)`; push e PR com `Closes #127`.
