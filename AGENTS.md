# Repository Guidelines

This document provides essential information for AI assistants working with the Supernova codebase.

## Hard Rules (read first)

These rules apply to every contributor, human or automated (executor agents, CodeRabbit Autofix, reviewers). They come from real incidents in this repository.

### Toolchain

- **Use exactly the versions in `.tool-versions`** (Gleam 1.19.2, Erlang 28.5.0.8). Check `gleam --version` before formatting.
- **Never run `gleam format` over all of `src`/`test` with a different Gleam version.** Another version reformats untouched files and breaks the CI `format --check`. If your local version differs, format only the files you touched and inspect the diff.

### Safety in tests

- **No test may execute a blocked or destructive command.** A test that ran `find . -delete` once deleted the repository. Test shell blocking only through `safe_shell.validate/1`, never by running the command.
- Tests use no real network, real tokens or real LLM. The LLM is the mock provider.
- No fixed `process.sleep` to establish concurrent state; use the test clock (`supernova_mock_ffi:clock_set/1`) or explicit synchronization.
- Only the process that owns a `Subject` receives on it. Jobs and handlers create their own reply subjects.

### Workflow

- **TDD:** write the test, confirm it fails, then implement. Record the failing run in the commit message.
- **Fast loop:** while working on a story, run only the affected test modules with `make test-only T="test/path/to_test.gleam test/some_dir"` (seconds, not minutes). Run the full gates below before each commit.
- One commit per story when working from a PRD, with the commit message the PRD gives.
- **PRD, RFC, epics, issues.** The PRD (`docs/prd/`) says what and why, and splits the work into epics, each with its stories and acceptance criteria. The RFC (`docs/rfc/`, same name as the PRD) says how: the technical design the epics follow. When the PRD is approved, open one GitHub issue per epic (title = epic title, body links the PRD and RFC sections) and write each issue number next to its epic in the PRD. Each epic is executed in its own PR, one commit per story, and the PR body carries `Closes #<n>`. One epic, one issue, one PR.
- **Name a PRD by a short title, not a letter:** `docs/prd/PRD-<title>.md` and `docs/rfc/RFC-<title>.md` (for example `PRD-fenix.md`), lowercase, hyphenated, no accents. Epics are `E1`, `E2`... and stories `E1-01`, unique within their PRD; issue titles start with the PRD title (`Fênix · E2: ...`). Letter-named PRDs from before 05/12/2026 keep their names.
- PRDs live in `docs/prd/` and their execution reports in `docs/relatorios/`. Open work, with the maintainer's decisions and priorities, is in `docs/PENDENCIAS.md`. Its section 0 is the single ordered roadmap: a new PRD enters there when it is proposed. Keep it current: mark an item done when its PR merges.
- Pull before committing on a shared branch: executor agents and CodeRabbit Autofix may both commit to the same PR branch.
- **Never merge, tag, publish a release or push images.** The maintainer does that after review.
- **Keep the architecture documents current.** A PR that creates a directory under `src/supernova/`, a service in `docker-compose.yml` or an LLM provider updates `docs/architecture/` and the Key Directories table below in the same PR. `make arquitetura` checks it: `test/architecture/documentacao_test.gleam` reads the tree, the compose file and the provider modules and fails when one of them is not named in the documents.
- **"shipa"** is the maintainer's one-word go for the whole delivery: branch from the up-to-date default branch, one atomic commit per story (with the failing test run in the message where TDD applies), run the full gates, push, and open a PR (with `Closes #<n>` when there is an issue). Never merge: the maintainer merges after review.

### Kernel invariants

- **An agent's `self/` directory and its workspace `.supernova/` directory are kernel state.** Only the kernel or runtime writes there; no tool may read or write them. Do not weaken `workspace_policy` checks for these paths.
- **Every LLM call is admitted through the resource ledger** (`admit_llm_call`) and charged to the owning principal. If admission is denied, the operation does not happen.
- **Fail closed:** when access, budget or ledger state is unavailable, deny.
- In closed-group mode the agent's core (`self/core.md`) is never rewritten after birth.

### Architecture rules

`make arquitetura` checks two rules of the hexagonal architecture ([PRD](docs/prd/PRD-hexagonal.md), [RFC](docs/rfc/RFC-hexagonal.md)):

- **R1: no impure function in a `pure` or `types` module of `core/`.** A function is impure when it is an `@external` outside `scripts/arquitetura/ffi_puros.txt`, calls a process, an actor, a file, the environment, the network or a log, or calls an impure function. Receive the effect as a parameter, or move the function to the `actor`.
- **R2: dependencies point inwards.** The core imports the core and the ports; nothing imports the shell but the shell. Today's violations are in `scripts/arquitetura/excecoes.txt`.
- **The list of exceptions only shrinks.** Do not add a line to make a new violation pass. When you fix one, remove its line in the same commit: a line that matches nothing fails the check too.
- **A new `@external` is an effect** until someone reads its Erlang and adds it to the registry, with the reason.

### Maintainer-owned content

- **Do not write or change the content of `priv/constellation/` or `priv/reflection/`.** The constellation and the birth, reflection and drift prompts belong to the maintainer. Executors may create test fixtures and clearly marked provisional files only when a PRD asks for them.
- Do not touch `blackboard` or `memory_federation` unless a PRD says so.

## Project Overview

**Supernova** is an AI operating system built on the BEAM (Erlang VM) using the Gleam language. It provides infrastructure for multi-agent systems with:

- Resource accounting (tokens, tool calls, CPU per agent)
- Workspace isolation (path-level allow/deny policies)
- Central scheduler with fair scheduling and starvation detection
- Shared world model for versioned facts
- Formal syscall interface between agents and kernel
- Budget enforcement with configurable limits
- Audit trail for all operations

## Architecture & Data Flow

### Kernel/Userland Split

Supernova follows a strict kernel/userland architecture. Agents (userland) interact with system resources exclusively through `SyscallGateway`:

```
Agents (userland)
    │
    ▼
SyscallGateway
    │
    ├── WorkspacePolicy      (can this agent access this path?)
    ├── BudgetPolicy         (does this agent have quota remaining?)
    ├── CapabilityManifest   (is this tool allowed for this agent?)
    ├── ResourceLedger       (charge the operation)
    └── AuditLog             (record the outcome)
```

The `KernelScheduler` runs above all of this, deciding which agents get CPU time.

### Three-Layer Component Pattern

Each core component follows a three-layer architecture:

1. **types.gleam** - Public type definitions (enums, records)
2. **pure.gleam** - Business logic (pure functions, no side effects)
3. **actor.gleam** - State management with FFI side effects (OTP actors)

### Key Directories

| Directory | Purpose |
|-----------|---------|
| `src/supernova/` | Main application source |
| `src/supernova/adapters/` | Channel integrations (Telegram, Discord, etc.) |
| `src/supernova/core/` | Kernel primitives (scheduler, budget, workspace, audit) |
| `src/supernova/casca/` | The effectful shell: the Fênix supervision tree, the channel registry and the closed-group global |
| `src/supernova/llm/` | LLM provider clients and dispatch, including Groq and DeepSeek via openai_compatible |
| `src/supernova/channel/` | Port contract definitions |
| `src/supernova/tools/` | Tool implementations (shell, filesystem, web, computer, memory) |
| `src/supernova/self/` | Each agent's private self (birth, core, reflection, drift, forgetting) |
| `src/supernova/memory/` | The memory gate and `lembrar` |
| `src/supernova/best_of/` | The three candidates and the judgement: `types`, `pure` (weights, risk, winner, tie-break), `actor` (three generations in parallel, one judgement each), `boot` (the settings from `best_of`) and `metrics` |
| `src/supernova/decision/` | The port of the closed questions: `types`, `pure` (the body, the reading of an answer, the questions) and `client` (the call, with the injected transport) |
| `src/supernova/agenda/`, `agenda_google/` | Scheduled requests and the person's calendar feed |
| `src/supernova/aprovacao/` | Approvals in the channels and the password vault |
| `src/supernova/proativa/` | When the agent may start a conversation |
| `src/supernova/sondas/` | Probes the agent sends to work for its person |
| `src/supernova/health/`, `metrics/`, `tracing/` | Health endpoints and instrumentation |
| `src/supernova/infra/` | Publish/subscribe and safe logging |
| `src/supernova/harness/`, `sim/`, `stress/`, `instalacao/` | Programs apart: harness, invariant checks, stress run, installer |
| `computador/`, `despachante/`, `saida/` | The people's computers, their dispatcher and their proxy (Node) |
| `scripts/arquitetura/` | Registry of pure `@external` targets and the list of architecture exceptions |
| `test/` | Test suite mirroring source structure |

### Data Flow

1. `supernova.main()` loads config and starts supervisor services
2. Inbound channel payloads normalized via `channel/port` types
3. Routers resolve session scope and route to executor
4. Runtime executes LLM/tool loop under scheduler + budget + capability policies
5. Outbound replies return to channel adapters for delivery
6. Resource usage logged through audit and telemetry

## Development Commands

```sh
# Install dependencies
gleam deps download

# Build the project
gleam build

# Run the application
gleam run

# Answer the installer's questions here (writes supernova.yaml and .env)
make configure

# Run tests
gleam test

# Run only some test modules (fast TDD loop)
make test-only T="test/self/drift_apply_test.gleam test/sim"

# Format code (Gleam 1.19.2 only, see Hard Rules)
gleam format src test

# Check formatting (CI gate)
gleam format --check src test

# Type check without building
gleam check
```

### Docker Development

```sh
# CLI (recommended for local development)
bin/supernova help            # show available commands
bin/supernova configure       # the installer's questions (supernova.yaml, .env)
bin/supernova start           # build + start container
bin/supernova logs            # tail container logs
bin/supernova stop            # stop services
bin/supernova restart         # restart
bin/supernova test           # run tests

# Or use Makefile directly
make up-build   # build + start (first time or after code changes)
make up         # start without rebuilding
make logs       # tail container logs
make down       # stop services
make clean      # stop + remove volumes
make configure  # the installer's questions
```

## Code Conventions

### Naming Conventions

- **Modules**: `snake_case.gleam`
- **Functions/Variables**: `snake_case`
- **Types/Records**: `PascalCase`
- **Constants**: `SCREAMING_SNAKE_CASE`

### Import Organization

Imports follow a standard order:
1. Standard library (`gleam/...`)
2. Third-party packages
3. Internal project imports

### Error Handling

All fallible operations return `Result` types. Use pattern matching on Results:

```gleam
case some_operation() {
  Ok(value) -> handle_success(value)
  Error(reason) -> handle_failure(reason)
}
```

### Documentation Style

Public functions use triple-slash doc comments:

```gleam
/// Does something useful.
///
/// ## Arguments
/// - `input`: The input value to process
/// - `config`: Optional configuration
pub fn process(input: String, config: Config) -> Result(Output, ProcessError) {
  // ...
}
```

### Pure/Actor Separation

- **pure.gleam** files contain business logic (no side effects)
- **actor.gleam** files handle orchestration and state management
- Keep adapter logic at Port boundaries; avoid leaking channel-specific payloads into core

### Module Pattern (Adapters)

Adapters implement a consistent pattern:

```gleam
// src/supernova/adapters/telegram_router.gleam
// src/supernova/adapters/discord_router.gleam
// etc.
```

Each adapter:
1. Translates channel-specific payloads into `channel/port` types
2. Uses shared `channel_common_router` for validation and routing
3. Handles outbound rendering back to channel format

## Important Files

### Entry Points

| File | Purpose |
|------|---------|
| `src/supernova.gleam` | Main application bootstrap |
| `src/supernova/instalacao_main.gleam` | The installer's questions (PRD-W), run in the image by `scripts/instalar/instalar.sh` |
| `src/supernova/config.gleam` | Configuration loading and validation |

### Configuration

| File | Purpose |
|------|---------|
| `supernova.yaml` | Runtime configuration (providers, budgets, channels) |
| `gleam.toml` | Project dependencies and build target |

### Key Core Modules

| File | Purpose |
|------|---------|
| `src/supernova/core/agent.gleam` | Generic agent actor implementation |
| `src/supernova/core/syscall/types.gleam` | Formal syscall interface definitions |
| `src/supernova/core/kernel_scheduler/actor.gleam` | Fair agent scheduling |
| `src/supernova/core/resource_ledger/actor.gleam` | Per-agent resource accounting |
| `src/supernova/core/budget_policy/actor.gleam` | Budget enforcement |
| `src/supernova/core/workspace_policy/actor.gleam` | Filesystem isolation |
| `src/supernova/core/world_model/actor.gleam` | Shared versioned facts |
| `src/supernova/core/session/supervisor.gleam` | Session lifecycle management |

### Port Contract

| File | Purpose |
|------|---------|
| `src/supernova/channel/port.gleam` | Normalized channel message types |

## Runtime & Tooling

| Requirement | Version |
|-------------|---------|
| Gleam | 1.19.2 (`.tool-versions`) |
| Erlang/OTP | 28.5.0.8 (`.tool-versions`) |

### Key Dependencies

- `gleam_otp` - Actor/supervisor patterns
- `gleam_json` - JSON serialization
- `stratus` - WebSocket support
- `yay` - YAML parsing
- `envoy` - Environment variables

### Build Target

- **Platform**: Erlang/OTP (BEAM)
- **Package Manager**: Gleam native (gleam.toml)
- **Docker Base**: erlang:28.5.0.8-alpine

## Testing & QA

### Test Framework

Gleam uses **Gleeunit** for testing (built into the standard library).

### Test Organization

- Tests live in `test/` directory mirroring `src/` structure
- Test files named `*_test.gleam`
- Fixtures in `test/fixtures/` for JSON API responses

### Test Examples

```gleam
// Pure function test
import gleeunit/should
import supernova/core/checkpoint/pure

@test
fn pure_function_test() {
  pure.transform(input)
  |> should.equal(expected)
}

// Actor test (with full lifecycle)
@test
fn actor_integration_test() {
  // Start actor, send messages, verify behavior, stop
}
```

### Quality Gates

Before opening a PR, ensure:

```sh
gleam --version                     # Must be 1.19.2
gleam format --check src test       # Must pass
gleam build --warnings-as-errors    # No warnings
make arquitetura                    # Hexagonal rules, see Hard Rules
make coverage                       # Whole suite, once, instrumented: all green and line coverage >= 79%
```

`make coverage` already runs every test module and fails on any failing test, so there is no need to run `gleam test` before it.

CI enforces:
- Format checking with Gleam 1.19.2
- Build with warnings as errors
- The architecture rules (`make arquitetura`)
- One instrumented run of the full suite with the coverage gate

## Adding New Channels

To add a new channel adapter (e.g., Matrix, Slack):

1. **Implement adapter module** (`src/supernova/adapters/matrix_adapter.gleam`)
2. **Normalize to port types** using `channel/port` contract
3. **Declare the channel's traits** in `channel/traits/<name>.gleam` and `channel/catalog` (private chats, group keys, agenda delivery, help text). The core never matches on channel names.
4. **Put the runtime** in `adapters/<name>_channel.gleam` and add a starter to `casca/registry`
5. **Add configuration parsing** in config modules, and add the channel to `config.is_channel_enabled`: the registry runs a starter only when that returns `True`
6. **Add tests** following the adapter test pattern
7. **Add the channel to `route_channel_inbound_for_handler`** in `src/supernova.gleam` if the adapter passes inbound events to the production handler; any other name is `Ignored`

The adapter should:
- Translate inbound messages to `PortInboundMessage`
- Translate outbound replies to channel-specific format
- Handle channel-specific auth and payload structures

## Adding New LLM Providers

LLM providers live in `src/supernova/llm/providers/`:

1. Create provider module implementing the provider contract
2. Add dispatcher case in `src/supernova/llm/client.gleam`
3. Add configuration options in `src/supernova/config.gleam`
4. Add tests for request/response mapping

## Common Patterns

### Syscall Execution

All agent→kernel operations go through SyscallGateway:

```gleam
// In syscall/types.gleam - define syscall types
pub type Syscall {
  SpawnAgent(config: AgentConfig)
  ReadFile(path: String)
  WriteFile(path: String, content: String)
  // ... etc
}

// In syscall handler - enforce policies in order
fn handle_syscall(syscall: Syscall, agent_id: AgentId) {
  // 1. Check WorkspacePolicy
  // 2. Check BudgetPolicy  
  // 3. Check CapabilityManifest
  // 4. Execute and charge ResourceLedger
  // 5. Log to AuditLog
}
```

### Message Passing (Actors)

Actors communicate via message passing:

```gleam
// Send message
process_actor <-- SomeMessage(payload)

// Handle message
pub fn handle_unsafe(state: State, message: Message) -> actor.Next(a, b) {
  case message {
    SomeMessage(payload) -> #(
      updated_state,
      [reply_to <-- Response()],
      actor.continue(updated_state)
    )
  }
}
```
