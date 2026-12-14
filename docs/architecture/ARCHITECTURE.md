# Supernova Architecture

## Overview

Supernova is an AI operating system on the BEAM, organized around a kernel/userland split.

- **Userland**: channel adapters, session-facing flows, UX routing.
- **Kernel**: scheduling, budgets, capability controls, workspace policies, syscall boundary, auditing.

Agents interact with kernel resources through `SyscallGateway`, which centralizes guardrails and accounting.

## Layers and the Dependency Rule

Supernova follows a hexagonal architecture with an effectful shell ([PRD Hexagonal](../prd/PRD-hexagonal.md), [RFC](../rfc/RFC-hexagonal.md)): **the core decides and does not perform; effects happen in a thin shell that calls the core and carries out what it decided; dependencies point inwards.**

| Layer | Where | May import |
|---|---|---|
| Core | `core/`, `self/`, `memory/`, `agenda/`, `aprovacao/` | the core and the ports |
| Ports | `channel/port`, `channel/traits`, `channel/traits/*`, `llm/provider`, `decision/types`, `decision/pure` | types |
| Channel | the rest of `channel/`: what the channels share | ports, core |
| Adapters | `adapters/`, `tools/`, the rest of `llm/` | ports, channel, core |
| Shell | `supernova.gleam`, `config`, `casca/` (composition: the channel registry, the Fênix tree and its note), the `*_main` programs, `harness/`, `sim/`, `stress/`, `instalacao/` | everything |

`health/`, `metrics/`, `tracing/`, `infra/`, `proativa/`, `sondas/`, `agenda_google/`, `decision/client` and `best_of/` have no layer yet and answer to no rule. `decision/client` is the transport of the decision port: it performs the call, so it is no contract — calling an effect a port would let the core import the network as if it were types. R1 covers `decision/pure` even outside `core/`, because its name promises purity.

Inside the core, each component splits into `types` (data), `pure` (decisions, no effect) and `actor` (state and effects). Two rules are checked by `make arquitetura`, in CI and in the quality gates:

- **R1.** No impure function in a `pure` or `types` module of `core/`. A function is impure when it is an `@external` whose Erlang target is not in `scripts/arquitetura/ffi_puros.txt`, when it calls a process, an actor, a file, the environment, the network or a log, or when it calls an impure function. A function received as a parameter is pure for whoever receives it.
- **R2.** No import that points outwards, outside `scripts/arquitetura/excecoes.txt`.

**Where the code stands (08/12/2026).** R1 holds with no exception. R2 had 77 exceptions when the check was born and has 59 after the first arrows were removed, each with its reason in the file: the core reaching model clients (`llm/`) and tool implementations (`tools/`), modules importing `config` for its types, and the arrows the Hexagonal epics remove. 47 modules of `core/` are outside the `types`/`pure`/`actor` pattern and mix decision and effect; the epics split them one by one. The list of exceptions only shrinks: a line that matches no violation fails the check.

**The closed group's published state.** The registry of handles the closed group publishes at boot (configuration, ledger, audit log, clock and the rest) lives in the shell, in `casca/closed_group_global.gleam`. Nothing outside the shell imports it. The core, the channels and the adapters receive an `Ambiente` (`core/closed_group/types`): a record with one function per reading (`config`, `runtime`, `ledger`, `audit`, `enforced`, `now`, `chat_authorized_result`). The shell builds it with `closed_group_global.ambiente()` and hands it down as the last, labelled argument (`ambiente:`). Each reading still happens at the moment it is needed, so a clock read in the middle of a turn reads the clock then.

The verifier reads the source text with regular expressions (`test/architecture/hexagonal*`). What it does not see is in the RFC, section 4.

## What Runs

`docker-compose.yml` declares ten services. Only `supernova` is always on; the others belong to profiles (`COMPOSE_PROFILES` in `.env`).

| Service | Profile | What it is |
|---|---|---|
| `supernova` | always | The BEAM node: every agent, channel and kernel service of this document. |
| `despachante` | `computador` | The dispatcher (Node): the only container with the Docker socket. It creates, starts, stops and deletes each person's computer, with parameters fixed in its code, carries Supernova's calls to them and serves the people's screens (`/tela/*`, port 7073). |
| `saida` | `computador` | The computers' only way out (Node): a proxy on its own network (`saida_net`). It refuses internal addresses and resolves names itself. No Docker socket. |
| `computador` | `computador` | The image of people's computers: a shell and a browser, holding none of Supernova's secrets. Built by compose, never run by it: the dispatcher makes one computer per person from it, on gVisor. |
| `cloudflared`, `cloudflared-token`, `cloudflared-temporario` | `tela`, `tela-fixa`, `tela-temporaria` | Three ways to publish the screens over HTTPS without opening a port. Each reaches only the dispatcher's screen server. |
| `gowa` | `whatsapp` | The bridge to a WhatsApp account (go-whatsapp-web-multidevice). Its web UI is for pairing only, on the host's loopback. |
| `prometheus`, `grafana` | `observabilidade` | The history of `/metrics` and its dashboard, on the host's loopback. |

Who talks to whom: Supernova calls the dispatcher over HTTP; the dispatcher calls Docker and each computer; a computer reaches the internet only through `saida`. GOWA calls Supernova's webhook server and Supernova calls GOWA's API. Prometheus scrapes Supernova's `/metrics`. Operations guides are in `docs/operations/` (`COMPUTADOR.md`, `WHATSAPP.md`, `OBSERVABILITY.md`, `DOCKER.md`, `INSTALAR.md`).

## Models and Their Roles

A model is named in `supernova.yaml` (`providers:`), never in code. Thirteen provider clients live in `llm/providers/` (`anthropic`, `anthropic_compatible`, `gemini`, `kimi`, `minimax`, `ollama`, `openai`, `openai_compatible`, `opencode_go`, `opencode_zen`, `openrouter`, `subq`, `zhipu`), behind one contract (`llm/provider`), with failover, retry, a circuit breaker and a cooldown per provider.

Twelve of the thirteen answer to a name in `llm/client`: `openai`, `anthropic`, `opencode_zen`, `opencode_go`, `subq`, `openrouter`, `zhipu` (also as `zhipu_coding`), `minimax`, `ollama`, `gemini`, `openai_compatible` (as `zai`, `zai_coding`, `groq`, `deepseek` and `mistral`) and `anthropic_compatible`, reached through `opencode_zen`. `kimi` is the exception: it has a module and no dispatch entry, so naming it in `providers:` answers `ProviderNotFound`, and nothing in `src/` imports it.

| Role | Where it is chosen | Module |
|---|---|---|
| The agent's turns | the default provider, or the person's `/model` choice | `core/executor`, `llm/client` |
| Reading media people send (audio, video, documents, stickers) and the voice of answers | `media.reader_model` (Gemini) | `llm/gemini_media`, `channel/media_reading`, `channel/voice` |
| Memory: the gate and `lembrar` | `conversation.recall` (a decision model; off by default) | `memory/gate`, `memory/recall`, `decision/client` |
| The closed questions of a judgement | `best_of.decider` and `best_of.decider.reserve` (off by default) | `decision/client`, `decision/pure` |
| Reflection, drift and birth | the agent's provider | `self/reflection`, `self/drift`, `self/birth` |
| Starting a conversation | a cheap call per window | `proativa/decisor` |
| A probe's conductor | the agent's provider, with only the tools of the probe's kind | `sondas/condutor` |
| The harness judge | another model family, by CLI | `harness/judge`, `harness/cli_model` |

Every one of these calls is admitted through the resource ledger before it is made and charged to the owning principal after.

## High-Level Components

- `supernova.gleam`: process bootstrap and service lifecycle.
- `core/session/*`: session supervision and runtime session model.
- `core/kernel_scheduler/*`: cooperative/fair agent scheduling.
- `core/resource_ledger/*`: per-agent resource accounting.
- `core/budget_policy/*`: quota enforcement and violation handling.
- `core/workspace_policy/*`: filesystem and workspace access controls.
- `core/capability_manifest/*`: tool/capability grants and denials.
- `core/syscall/*`: syscall protocol and execution boundary.
- `core/world_model/*`: persistent shared facts and context memory.
- `core/closed_group/*`, `core/access/*`, `core/instance_budget/*`, `core/agent_queue/*`: the closed-group gate (see below).
- `self/*`: each agent's private self (see below).
- `agenda/*`, `agenda_google/*`: scheduled requests and the person's calendar feed.
- `aprovacao/*`: approvals in the channels and the password vault.
- `proativa/*`: when the agent may start a conversation.
- `sondas/*`: probes the agent sends to work for its person.
- `best_of/*`: the Best-of-3 — risk, winner and tie-break (pure), the three generations and the judgement (`actor`), and the settings the boot publishes (`boot`). The turn calls it from `core/executor` when `best_of.enabled`.
- `decision/*`: the port of the closed questions — the body, the reading of an answer and the call, shared by the memory and by the Best-of-3.
- `memory/*`: the memory gate and `lembrar`.
- `tools/*`: built-in tools, including `computador`. `core/tool_dispatch` is the single place that knows the concrete tool modules.
- `health/*`, `metrics/*`, `tracing/*`: health endpoints and instrumentation (see `docs/operations/OBSERVABILITY.md`).
- `adapters/*`: channel integrations and external system bridges.
- `llm/*`: provider contracts, adapters, and model/catalog support.
- `infra/*`: publish/subscribe and logging that cannot crash the caller.
- `harness/*`, `sim/*`, `stress/*`, `instalacao/*`: programs apart (the personas-and-judge harness, the invariant checks, the stress run, the installer's questions).

## Runtime Flow

1. `supernova.main()` loads config and starts supervisor services.
2. Inbound channel payloads are normalized into `channel/port` types.
3. Routers resolve session scope and route requests into runtime execution.
4. Runtime executes LLM/tool loop under scheduler + budget + capability policies.
5. Outbound reply payloads return to channel adapters for rendering and delivery.
6. Resource usage and events are logged through audit and telemetry components.

## Closed Group

Since v0.4.0 an instance runs as a closed group: it denies everyone who is not on its access list. `core/closed_group/runtime.gleam` is the gate every inbound message goes through:

1. **`/eu`** is answered first, before any check, so an unauthorized person can learn their principal id.
2. **Access** (`core/access`): is this principal an admin or a member, and is this chat allowed?
3. **Commands** answered by the gate without the LLM: `/uso`, `/acesso`, `/teto`, `/auditoria`. `/esquecer` and `/agenda` also skip the checks below, so a person can always ask to forget or remove an agenda entry, even when the ceiling is reached.
4. **Rate limit** (`core/rate_limit`) and **admission** against the person's daily budget and the instance ceiling (`core/instance_budget`). An LLM call reserves tokens in the ledger before it runs and settles the real cost after.
5. **Lanes** (`core/agent_queue`): one serial queue per chat, with limits on pending turns and on the number of lanes. From here the router handles the rest.
6. **Capabilities** per role (`capabilities` in `supernova.yaml`). Members are denied the riskier tools by default.

Every charge goes to `core/resource_ledger` (`/data/ledger/<date>.jsonl`). Every decision goes to `core/audit_log`.

## Concurrency (PRD-P)

A message goes: channel adapter → **durable inbox** (`channel/inbox`, one append per batch of what is waiting, before the message enters a lane) → its **chat's lane** (one process per chat, in arrival order) → the **pre-LLM phase** (gate, session, birth, commands, model) → the **turn**, in a process of its own. Three scopes:

| Scope | Guarantees | Mechanism |
|---|---|---|
| Chat | messages in order; the session's history consistent | the chat's lane |
| Agent | one birth; one `/esquecer` at a time, waiting for the person's turns in flight; no lost write of `self_state` or the relationship | the **agent's process** (`self/desk`): the only writer of the agent's state, one change at a time; it counts the turns in flight (each monitored) |
| Instance | concurrent reads of shared state | ETS tables (`supernova_table_ffi`, `supernova_known_ffi`) |

With `routing.parallel: true` (the default) the pre-LLM phase runs in the chat's lane: chats never wait for each other. The router's state (session profiles, model choices, pending `/esquecer`) is a scope in an ETS table, not data in a process. `false` brings back one router actor per channel, until that path is removed.

File I/O goes through raw calls (`supernova_file_system_ffi`, `supernova_rawfs`): no `file_server` round trip and no I/O process per call.

## The Agent's Self

Each person gets their own agent, with a private self under `/data/agents/<principal>/self/` (`src/supernova/self/`):

| Module | Role |
|---|---|
| `constellation`, `sampler`, `birth` | Sample a coherent set of traits from `priv/constellation/constellation.json`, write the core prose, then let the person name the agent. |
| `core` | The core (`core.md`, `core.json`), traits and biography. The core is part of every prompt the agent receives, followed by `priv/constellation/agent_guidance.md`. |
| `journal` | Append-only journal of turns not yet reflected. |
| `reflection` | Turns the journal into experiences and pressures, after a number of turns or hours (`priv/reflection/reflection_prompt.md`). An hourly sweeper checks every agent. |
| `drift` | Pressures that accumulate and decay. Past a threshold, they add a short addendum to the core (`drift_prompt.md`). |
| `forget`, `epoch` | `/esquecer`: erases what the person told the agent and keeps who the agent became. |
| `incidents` | What went wrong in the agent's own turns, in exact terms, so the agent can explain it. |

The maintainer owns `priv/constellation/` and `priv/reflection/`. They are not changed without approval (see `AGENTS.md`).

## Agenda

`src/supernova/agenda/` keeps per-person scheduled requests (cron or one-shot), at most 5 per person. A sweeper runs every 30 seconds and injects due entries into the person's lane as an `[Agenda]` message. The answer is delivered to the person.

## Memory

The person's conversations are kept whole on disk; the model sees the last `conversation.history_limit` messages. To reach the rest there are two tools and a gate (`src/supernova/memory/`, [PRD-M](../prd/PRD-M-memoria.md)):

- `buscar_conversa` (`tools/buscar_conversa.gleam`): every word, without case or accents; exact things (names, numbers, codes).
- `lembrar` (`tools/lembrar.gleam`, `memory/recall.gleam`): a short list of excerpts (nearest by vector, plus most shared words) goes to a decision model (Perplexity's Decider by default, Gemini Decision by configuration), which answers how likely it is that the subject was talked about, and which excerpts. The answer opens with a tone set by that probability ("acho que não", "não lembro bem", confident) and shows the excerpts word for word. The vectors live in `conversations/recall.idx`, which `/esquecer` removes with the conversations.
- The gate (`memory/gate.gleam`): before the first LLM call of a turn, the decision model reads only the message and says whether it asks about the past; if so, the turn starts with `lembrar` already called. Its timeout (2 s) bounds what it can add to a turn; any failure leaves the turn as it would be without memory.

All of it is off unless `conversation.recall.enabled` is set, with the provider's key (`SUPERNOVA_PERPLEXITY_API_KEY` or `SUPERNOVA_GEMINI_API_KEY`). Every call is admitted through the ledger before it is made and settled after, as usage of the provider; past the instance's daily cap, or without a ledger, the memory stands aside. `/metrics` counts gate verdicts, recall bands, corrections and safety refusals, never text (`memory/metrics.gleam`).

## The Agent's Computer

Each person has a computer of their own: a container made by the dispatcher from the `computador/` image, on gVisor, holding no secrets (see What Runs). The `computador` tool (`tools/computador.gleam`, `adapters/mcp/computer`) reaches it through the dispatcher. It has a full shell, files in a volume and a persistent Chromium, and reaches the internet only through the `saida` proxy. Screenshots travel back as images in the conversation (`llm/tool_images.gleam`). The threat model and setup are in [`docs/operations/COMPUTADOR.md`](../operations/COMPUTADOR.md).

## Probes, Proactive Talk, Approvals and the Calendar

- **Probes** (`sondas/`, PRD-S). With the `sonda` tool the agent sends a probe to do something for its person and goes on talking. A probe is a conductor (`sondas/condutor`): a model with the prompt of its kind, the agent's instructions and only the tools of its kind (`sondas/maos`), with no history, no core and no memory of the agent.
- **Proactive talk** (`proativa/`, PRD-Q). A clock (`proativa/relogio`) runs every five minutes for each person: pure rules open a window (`proativa/estado`), and a cheap call decides whether to speak and about what (`proativa/decisor`). The person sets it in their own words through the `proativa` tool.
- **Approvals and the vault** (`aprovacao/`, `self/aprovacoes`, PRD-K). What the agent may do on the person's computer is asked of the person in the channel (`aprovacao/pedido`, `aprovacao/servico`); permanent permissions are listed and revoked with the `permissoes` tool, never granted by the agent. `/senha` gives a password to the vault (`aprovacao/senha`).
- **Google Calendar** (`agenda_google/`, PRD-G). A person connects a calendar feed (`agenda_google/comando`); `agenda_google/ical` reads the events of a window, with the recurring ones expanded.

## Simulation and Harness

The `sim` channel lets the harness (`src/supernova/harness/`) talk to agents the way a person would. Personas, scenarios and rubrics live in `priv/harness/`. A judge from another model family scores what code cannot check. See [`docs/HARNESS.md`](../HARNESS.md).

## Port and Adapter Boundary

`src/supernova/channel/port.gleam` defines normalized channel contracts:

- inbound messages and interactions,
- outbound replies (text + interaction-capable payloads),
- shared error/result model.

Adapters translate native provider/channel formats into this contract, allowing shared routing logic in common routers.

### Channel traits

The core never matches on channel names. What it needs to know about a channel is declared by the channel in `channel/traits/<name>.gleam` and read through `channel/catalog`:

- whether people on it can be closed-group principals,
- how to tell a private chat, and the key that authorizes a group,
- whether the agenda can reach a person privately,
- its `/help` and `/commands` text, its streaming edit limit and whether it shows typing.

A channel without its own traits module gets `traits.generic`.

### Channel runtimes

`casca/registry.gleam` only starts, stops and routes: a table of starters is the one place that lists the adapters. The runtime of each channel lives with it: `adapters/telegram_channel.gleam` (polling worker, update conversion, leaving unauthorized groups, sending, streaming), `adapters/discord_channel.gleam` (gateway bridge, events and interactions, sending, streaming, components; the session with Discord is the actor in `adapters/discord_gateway.gleam`), `adapters/slack_channel.gleam` and `adapters/matrix_channel.gleam`. What they share (start hooks, turn dispatch, generic streaming) is in `channel/channel_kit.gleam`, which knows no channel by name.

### The Fênix tree

`casca/fenix.gleam` builds the supervision tree of the processes that live while Supernova lives ([PRD](../prd/PRD-fenix.md), [RFC](../rfc/RFC-fenix.md)): `fenix` (no tolerance) holds `canais` (no tolerance, one group per channel) and `relogios`. Only the groups of leaves forgive falls, 5 in 60 seconds. A group that falls past that dies, the death climbs to the root, the `main` linked to it leaves and Docker starts the VM again. The tree stands empty until the channels (Fênix E3) and the clocks (E4) move into it.

`supernova_fenix_logger.erl` is a `logger` handler that keeps the last 20 reports of the tree's supervisors, counts each restart in `supervisor_restarts_total{filho}` and writes one log line. When a fall takes the `main`, `casca/fenix_recado.gleam` writes `data/fenix/ultima.json` before the shutdown; the next boot sends it to each admin once and moves it to `data/fenix/arquivo/`.

The core never chooses by channel name: it asks the channel's traits (`channel/traits`, `channel/catalog`), and an architecture test fails if `supernova.gleam` or the common router compares a name. One router serves every channel (`adapters/channel_router.gleam`); the per-channel router modules are thin wrappers. Channels that receive by webhook (WhatsApp, through GOWA) register a route on one shared server, `channel/webhook_server.gleam` (`POST /webhook/<channel>`, verified by the channel, 401 without a valid signature). A message is in the durable inbox before the webhook answers 200. Media a person sends goes through `channel/inbound_media.gleam`: a temporary file, an `[imagem:<id>]` tag in the text, and one read when the turn's messages are built.

**Media people send** (PRD-A). The channel keeps each medium on disk (`channel/inbound_media`: kind checked by its bytes, metadata beside it) and leaves a tag in the text. At the start of the turn, in the chat's lane, `channel/media_reading` reads audio, video, documents and animated stickers into text with Gemini (`llm/gemini_media`, Amélie's prompts in `core/media_prompts`), admitted and charged in the ledger, only for a person with access. Images stay for the turn's model. The person's preferences (`core/preferences`: `/voz`, `/transcricao`, detail) decide whether a forwarded audio comes back as its transcription and whether the answer goes as a voice note (`channel/voice`, Gemini TTS, sent only from `data_dir/voice`).

**One person, every channel.** A person's first identity (`telegram:123`) is canonical. Identities linked later with `/vincular` (`whatsapp:5511…`, a WhatsApp LID) are aliases of it, in `core/identity/aliases.gleam` (`data_dir/identity/aliases.json`). Aliases are resolved where a principal is derived: in the closed-group gate, before the access check, and in `agent_identity`. So the agent folder, conversations, memory, access, budget and `/esquecer` all follow the person.

## Safety and Control Planes

### Budget Control

`BudgetPolicy` enforces token/tool/recursion constraints and can emit policy events for violation handling.

### Workspace Isolation

`WorkspacePolicy` limits file operations to authorized paths and inheritance rules.

### Capability Governance

`CapabilityManifest` controls which tools/actions are allowed by agent identity.

### Auditability

`AuditLog` records access, refusals, ceilings, births and forgetting (`/auditoria`). The resource ledger records every LLM charge. The state of metrics and tracing is in [`docs/operations/OBSERVABILITY.md`](../operations/OBSERVABILITY.md).

## Extensibility

A new channel/provider integration should:

1. Implement adapter-side normalization into `channel/port` types.
2. Declare its traits in `channel/traits/<name>.gleam` and add them to `channel/catalog`, unless `traits.generic` fits.
3. Put its runtime in `adapters/<name>_channel.gleam`, reusing `channel/channel_kit`, and add a starter to `casca/registry`.
4. Reuse shared channel routing where possible.
5. Add explicit configuration parsing/validation in config modules.
6. Add contract and integration tests for inbound/outbound parity.

## Testing Strategy

- Architecture tests that read the source (`test/architecture/`): the hexagonal rules, the isolation of shared memory, the tool gateway.
- Unit tests for pure policy and transformation modules.
- Actor tests for lifecycle and message routing.
- Contract tests for channel Port↔Adapter mapping.
- Integration tests for command/model-picker/tool-loop behavior.

