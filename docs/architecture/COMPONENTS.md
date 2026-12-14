# Components and Responsibilities

The layers, the dependency rule and what runs in each container are in [ARCHITECTURE.md](ARCHITECTURE.md).

## Bootstrap and Lifecycle

- `src/supernova.gleam`
  - starts core runtime services,
  - reports enabled channels,
  - coordinates shutdown sequence.

## Configuration Layer

- `src/supernova/config.gleam`
  - parses `supernova.yaml`,
  - validates required/optional fields,
  - resolves environment overrides.

## Channel Layer

- `src/supernova/channel/port.gleam`
  - canonical channel contract used by adapters and routers.
- `src/supernova/channel/traits.gleam`, `channel/traits/*`, `channel/catalog.gleam`
  - what the core knows about each channel, declared by the channel.
- `src/supernova/casca/registry.gleam`
  - starts, stops and routes adapters; the starter table lists them.
- `src/supernova/channel/channel_kit.gleam`
  - start hooks, turn dispatch and generic streaming shared by channel runtimes.
- `src/supernova/adapters/*_channel.gleam`
  - per-channel runtime (Telegram, Discord, Slack, Matrix). WhatsApp receives
    by webhook through GOWA (`adapters/whatsapp_adapter`, `adapters/whatsapp_inbound`).
- `src/supernova/adapters/*_router.gleam`
  - per-channel entrypoint routing inbound to common logic.
- `src/supernova/adapters/channel_common_router.gleam`
  - shared command/runtime path across channels; its state is a scope in an ETS table, so each chat's lane runs it (`routing.parallel`).
- `src/supernova/channel/inbox.gleam`
  - durable inbox: a message is on disk before it enters its lane; writes are grouped.

## Kernel Layer

- `core/kernel_scheduler`: run-queue and fairness logic.
- `core/resource_ledger`: accounting and charge recording.
- `core/budget_policy`: guardrails and policy exceptions.
- `core/workspace_policy`: filesystem access policy.
- `core/capability_manifest`: action authorization policy.
- `core/syscall`: formalized calls from agents to kernel.

## Intelligence and Execution

- `src/supernova/llm/provider.gleam`
  - provider-neutral request/response types.
- `src/supernova/llm/providers/*`
  - provider-specific transport/protocol mapping.
- `src/supernova/llm/client.gleam`
  - provider routing and call orchestration.
- `src/supernova/llm/failover.gleam`, `llm/retry/*`, `llm/circuit_breaker/*`, `llm/failover_cooldown/*`
  - what happens when a provider fails.
- `src/supernova/llm/catalog.gleam`, `llm/pricing.gleam`
  - the models a person may choose and what each call costs.
- `src/supernova/llm/gemini_media.gleam`, `llm/tool_images.gleam`
  - media read into text, and images that tools return.
- `src/supernova/core/executor.gleam`
  - the LLM and tool loop of a turn.
- `src/supernova/core/tool_dispatch.gleam`, `core/tool_registry/` (`types`, `pure`, `actor`), `core/tool_runner.gleam`
  - the one place that knows the concrete tools, the list offered to the model, and how a tool call runs.

## Persistence and Shared Context

- `core/world_model`
  - global facts/knowledge storage.
- `core/memory`
  - session/local memory construction and retrieval.

## Infrastructure

- `infra/pubsub.gleam`: publish/subscribe between processes; one subscriber list, no history.
- `infra/safe_io.gleam`: the logging that cannot take a turn down — the group leader a shell command leaves behind is not a reason to lose the answer.

## Support Services

- `adapters/mcp_manager`
  - MCP integration and tool-server lifecycle.
- `plugins.gleam`
  - plugin registry and plugin execution path.


## Closed Group

- `core/closed_group/*`: the gate every inbound message passes (access, commands, admission, lanes).
- `core/access/*`: admins, members and allowed chats (`/acesso`).
- `core/instance_budget/*`, `core/rate_limit/*`: the instance ceiling and per-person limits.
- `core/agent_queue/*`: one serial lane per chat.
- `core/audit_log/*`: decisions shown by `/auditoria`.

## The Agent's Self

- `self/*`: birth, core, journal, reflection, drift, forgetting and incidents, stored per agent under `/data/agents/<principal>/self/`.
- `self/desk`: the agent's process, the only writer of its `self_state` and relationships; it serializes birth and `/esquecer` and counts the turns in flight.
- `priv/constellation/`, `priv/reflection/`: maintainer-owned content used by `self/*`.

## Agenda and Tools

- `agenda/*`: per-person scheduled requests and the 30-second sweeper.
- `agenda_google/*`: the person's Google Calendar feed.
- `tools/*`: built-in tools (`file_system`, `safe_shell`, `web`, `github`, `git_inspect`, `canvas`, `agenda`, `agenda_google`, `buscar_conversa`, `lembrar`, `computador`, `permissoes`, `proativa`, `tarefa`).
- `sondas/*`: the `sonda` tool, the conductor of a probe and the tools of each kind.
- `proativa/*`: the clock, the rules and the decision that let the agent start a conversation.
- `aprovacao/*`: approval requests in the channels, permissions and the password vault.
- `best_of/*`: the three candidates and the judgement ([PRD Best-of-3](../prd/PRD-best-of-3.md), [RFC](../rfc/RFC-best-of-3.md), 4 and 5): `best_of/pure` weighs the judge's probabilities into a risk, picks the lowest and breaks a tie under `Δ < 0,15` by asking twice, in both orders; `best_of/actor` runs the generations in parallel with one deadline and judges each candidate in its own call, the reserve taking every score over when the principal fails; `best_of/boot` builds the settings the boot publishes; `best_of/metrics` holds the four series. The executor multiplies only the opening call of a turn, and the winner's tool calls are the only ones that run. Off by default until the E4 measures it.
- `decision/*`: the port of the closed questions ([RFC Best-of-3](../rfc/RFC-best-of-3.md), 3): `decision/types` (what is asked and answered), `decision/pure` (the body, the reading of an answer, the error summary) and `decision/client` (the call, holding the injected transport and the deadline). The memory and the Best-of-3 ask through it.
- `memory/*`: the gate, `lembrar` and their index, client, cost and metrics ([PRD-M](../prd/PRD-M-memoria.md)); off unless `conversation.recall.enabled`.
- `computador/`: the image of each person's computer, run on gVisor.
- `despachante/`: the dispatcher, the only container with the Docker socket.
- `saida/`: the computers' proxy to the internet.

## Health and Instrumentation

- `health/*`: `/health`, `/health/live`, `/health/ready`, `/metrics` on port 8080.
- `metrics/*`, `tracing/*`: instrumentation actors. Their current state is in `docs/operations/OBSERVABILITY.md`.

## Harness and Other Programs

- `sim/*`, `harness/*`: the simulated channel, invariant checks and the personas-and-judge harness (`docs/HARNESS.md`).
- `stress/*`: many agents under parallel load, with the mock LLM.
- `instalacao/*`, `instalacao_main.gleam`: the installer's questions and what they write.
- `check_config_main.gleam`, `primeiro_admin_main.gleam`: small command-line programs.

## Architecture Checks

- `scripts/arquitetura/ffi_puros.txt`: the Erlang targets that only compute.
- `scripts/arquitetura/excecoes.txt`: today's violations of the dependency rule; it only shrinks.
- `test/architecture/hexagonal*`: the verifier and its tests (`make arquitetura`).
- `test/architecture/documentacao_test.gleam`: this file and `ARCHITECTURE.md` against the repository — every directory under `src/supernova/`, every service of `docker-compose.yml` and every module of `llm/providers/` has to be named here, so a new one that nobody documents fails `make arquitetura`.

## Conversation memory and execution

- [Research and pilot settings](../research/memoria-agentica-20261213.md) describe the opt-in source-line selector in `memory/evidence`. Excerpts belong to one chat. The search covers the principal's chats.
- `memory/skills` stores private, user-taught procedures in `conversations/habilidades.json`. The chat router handles changes directly and only offers the read tool on private human turns. The syscall gateway supplies the principal. The forget path shares the writer lock.
- `core/context_window` limits the outgoing prompt for ordinary turns before admission. The soft limit `conversation.prompt_token_limit` defaults to 32,000 estimated input tokens including tool definitions. Set it to zero to disable compaction. Old complete turns go first, then long tool outputs are shortened. The active request and instructions remain intact. Explicit provider context errors allow one smaller retry with fresh admission. The counters `llm_context_compactions_total` and `llm_context_estimated_tokens_saved_total` contain no message text.
- The workspace tool supports numbered `read` pages and literal `search` with `start_line` and `max_lines` (1–200). A search requires `query`. An `edit` needs write access, one exact `old_text` match and explicit `new_text`. These operations accept one UTF-8 file up to 1 MiB. The syscall gateway fixes the path before execution.
- [Personal board](../operations/KANBAN.md) commands and the private `kanban` tool share `self/kanban`. It stores one atomic snapshot per principal under the same lock as skills and forgetting. `core/board` uses `core/task_graph` to validate dependencies and selects the oldest ready card.
- `sondas/buscar` serves both probe search and [direct chat search](../operations/COMPUTADOR.md#the-probes-search-buscar). The dispatcher offers `web_search` only with a configured Tavily key and checks its permission separately from `web_fetch`.
- The personal board dispatcher runs a bounded text batch through the task registry and the budgeted executor. Each state change compares the saved board and forget epoch under the private lock.
- The [local console](../operations/CONSOLE.md) in `scripts/console` provides a terminal client, ACP stdio and A2A loopback endpoints for a dedicated sim identity. Only the terminal submits manual ComfyUI workflows. The chat client also supports Groq and DeepSeek through `llm/providers/openai_compatible`.
- [Delegated goals](../operations/DELEGACAO.md) enter through the private chat router. `tools/tarefa` validates the goal and hands work to `self/tasks`. The registry worker calls `adapters/delegation`, which runs `core/sub_agent/actor.run` with the authenticated executor. `core/sub_agent/pure` validates depth and translates the supplied result into state. Standalone actors without a runner return a failure.
