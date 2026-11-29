# Deploy

## Quick Start

```bash
# 1. Edit supernova.yaml — add your LLM provider API key
vim supernova.yaml

# 2. Launch
docker compose up
```

## Container Images (GHCR)

CI (`.github/workflows/release.yml`) publishes the four images Supernova builds **only on `v*` tags**, amd64 and arm64: `ghcr.io/<owner>/supernova`, `supernova-computador`, `supernova-despachante` and `supernova-saida`.

| Git tag | Image tags |
|---------|------------|
| `v0.3.0` | `0.3.0`, `0.3` |

The same run opens the release page with `docker-compose.yml` pointing at those images by version and digest, `supernova-<version>.tar.gz` (the compose and the files it mounts) and `SHA256SUMS`.

The moving `:master` tag is **not published**, and there are no commit-SHA tags. A push to `master` triggers no build. Pull requests that touch the release (the workflow, the Dockerfiles, `docker-compose.yml`) and `workflow_dispatch` build the same images and assemble the same files without publishing; the files are kept as the run's artifact.

```bash
docker pull ghcr.io/<owner>/supernova:0.3.0
```

Deploy a released version tag (or a digest); there is no image that tracks `master`.

## What You Need

At minimum, add a `providers` section to `supernova.yaml`:

```yaml
providers:
  openai:
    api_key: "${OPENAI_API_KEY}"   # or paste your key directly
    model: "gpt-4o-mini"
```

Then set the env var (optional — use env var or paste key directly):
```bash
export SUPERNOVA_PROVIDER_OPENAI_API_KEY=sk-...
docker compose up
```

## If the App Fails to Start

The error message tells you exactly what's missing. For example, if no LLM provider is configured:

```
❌ Failed to start services: no LLM providers configured

Add this to supernova.yaml providers section:

  providers:
    openai:
      api_key: "your-key-here"
      model: "gpt-4o-mini"

Then restart: docker compose restart
```

## Installer

To install a server from a published version, with the agents' computer, gVisor and the firewall, follow [docs/operations/INSTALAR.md](docs/operations/INSTALAR.md) (in Portuguese). `instalar.sh` asks the questions, checks every key, writes `supernova.yaml` and `.env` and starts everything; `instalar.sh atualizar` updates with a backup and goes back if the new version does not get ready.

On a development machine, `make configure` asks the same questions and writes `supernova.yaml` and `.env` in the repository.

## Health Endpoints

Once running, the health server is on port **8080**:

| Endpoint | Purpose |
|----------|---------|
| `GET /health` | Basic status + uptime |
| `GET /health/live` | Liveness probe |
| `GET /health/ready` | Readiness probe (503 when a channel is not ready) |

Test locally:
```bash
curl http://localhost:8080/health
```

## Troubleshooting

**App crashes on startup:**
```bash
docker compose logs supernova
```


## What You Need

At minimum, set **one** LLM provider key (or answer the installer's questions to generate a config):

```bash
# Option A: answer the questions; writes supernova.yaml and .env
make configure

# Option B: Set env vars + a pre-existing supernova.yaml with provider defined
SUPERNOVA_OPENAI_API_KEY=sk-...
```

**Note:** `SUPERNOVA_OPENAI_API_KEY` alone won't work — the provider must already be defined in `supernova.yaml`. `make configure` generates this for you.

Then configure the channels you use (optional but recommended):
```bash
SUPERNOVA_TELEGRAM_TOKEN=123456:ABC-DEF...
SUPERNOVA_DISCORD_TOKEN=your-discord-bot-token
```

## What You Need

At minimum, set **one** LLM provider key:
```bash
SUPERNOVA_OPENAI_API_KEY=sk-...
# OR
SUPERNOVA_ANTHROPIC_API_KEY=sk-ant-...
```

Then configure the channels you use (optional but recommended):
```bash
SUPERNOVA_TELEGRAM_TOKEN=123456:ABC-DEF...
SUPERNOVA_DISCORD_TOKEN=your-bot-token
```

## Architecture

```
supernova/
  .env               ← your secrets (not committed)
  supernova.yaml     ← written by the installer (or make configure) OR use env overrides
  docker-compose.yml ← runs the app

supernova_data (Docker volume) ← everything the agents keep, mounted at /data
```

## Health Endpoints

Once running, the health server is on port **8080**:

| Endpoint | Purpose |
|----------|---------|
| `GET /health` | Basic status + uptime |
| `GET /health/live` | Liveness probe (Kubernetes) |
| `GET /health/ready` | Readiness probe (503 when a channel is not ready) |

Test locally:
```bash
curl http://localhost:8080/health
```

## Guided Setup

To install a server, follow [docs/operations/INSTALAR.md](docs/operations/INSTALAR.md). On a development machine, `make configure` asks the same questions and writes `supernova.yaml` and `.env`.

## Without the Installer

The app works without `supernova.yaml` — it uses environment variable overrides. Configure channels directly in `.env`:
```bash
SUPERNOVA_TELEGRAM_TOKEN=...
SUPERNOVA_DISCORD_TOKEN=...
```

## Troubleshooting

**App crashes on startup:**
```bash
docker compose logs supernova
```

**Health check failing:**
```bash
docker compose exec supernova wget -qO- http://127.0.0.1:8080/health/live
```


## Smoke Test

Verify that the container builds, boots, and responds on `/health/live` without external API tokens using [test/fixtures/docker/supernova.yaml](test/fixtures/docker/supernova.yaml):

```bash
docker build -t supernova:smoke .
docker run -d --name supernova-smoke -p 127.0.0.1:8080:8080 \
  -v "$(pwd)/test/fixtures/docker/supernova.yaml:/config/supernova.yaml:ro" \
  supernova:smoke
curl -fsS http://127.0.0.1:8080/health/live
docker rm -f supernova-smoke
docker rmi supernova:smoke
```

## Grupo fechado

A instância nega todas as pessoas por padrão. Configure a lista antes de
expor o bot:

```yaml
access:
  mode: allowlist
  admins: ["telegram:123"]
  members: ["discord:456"]
  denied_reply: "Esta instância é privada."
  allowed_chats: ["telegram:-100123", "discord:guild:789"]
```

### Descobrir o próprio id

Envie `/eu`. O comando responde mesmo para quem ainda não está autorizado,
sem chamar o LLM e sem consumir a negação de 24 h. Em grupos/servidores ele
também mostra a chave do chat (`telegram:-100...` ou `discord:guild:...`).

### Primeiro admin e convidados

Defina o primeiro admin por ambiente e reinicie:

```bash
export SUPERNOVA_ACCESS_ADMINS="telegram:123"
docker compose up -d
```

Também é possível definir o primeiro admin em `access.admins` no
`supernova.yaml` montado. Depois use `/acesso adicionar discord:456` (membro)
ou `/acesso adicionar discord:456 admin`. Um admin não pode remover a si
mesmo quando é o último admin.

O YAML é a base e `<data_dir>/access.json` guarda apenas as diferenças feitas
por comando (`added`/`removed`). Se alguém foi adicionado ou removido por
comando, essa decisão continua valendo depois de mudanças no YAML. Para
revogar de vez, rode `/acesso remover <principal>` e só depois remova a
entrada do YAML; para conceder, rode `/acesso adicionar`. Não edite
`access.json` à mão.

### Dados persistentes

No compose, `SUPERNOVA_DATA_DIR=/data` e o volume nomeado
`supernova_data` monta esse diretório. Ele contém `access.json`, `ledger/` e
`audit_log/`; recriar o contêiner não perde esses arquivos. Para migrar um
diretório `data/` existente antes de trocar o contêiner:

```bash
docker compose run --rm --no-deps \
  -v "$PWD/data:/backup:ro" supernova \
  sh -c 'cp -a /backup/. /data/ && ls -l /data/access.json'
```

O `run` monta o mesmo volume nomeado que o serviço usa, qualquer que seja o
nome do projeto Compose; o `ls -l` confirma que os arquivos chegaram ao
destino. Reinicie o serviço depois.

A Supernova roda como o usuário `supernova` (uid 10001), sem capabilities.
Um volume criado quando ela ainda rodava como root precisa ser entregue a
esse usuário uma vez, antes de subir a versão nova:

```bash
docker compose run --rm --no-deps --user root --cap-add CHOWN supernova \
  chown -R supernova:supernova /data
```

Sem isso ela não consegue gravar em `/data` (`access.json`, ledger,
auditoria). Um volume novo já nasce com o dono certo.

### Grupos e servidores

Conversas privadas com principals autorizados passam sempre. Grupos e
servidores precisam estar em `access.allowed_chats`. Autorize com
`/acesso chat adicionar telegram:-100123` ou
`/acesso chat adicionar discord:guild:789`. No Telegram, se o bot for
adicionado a um grupo não autorizado, ele sai automaticamente; no Discord,
ele apenas ignora.

### Orçamento, teto, preços, limite e capabilities

```yaml
budget:
  member: { tokens_per_hour: 50000, tool_calls_per_hour: 60 }
  admin:  { tokens_per_hour: -1,    tool_calls_per_hour: -1 }
rate_limit:
  member: { messages_per_minute: 10 }
  admin:  { messages_per_minute: -1 }
capabilities:
  member:
    allowed: ["web", "web_fetch", "file_system", "canvas", "github"]
    denied: ["safe_shell", "process", "browser", "gateway"]
  admin: { allowed: ["*"], denied: [] }
pricing:
  default: { input_per_mtok: 1.0, output_per_mtok: 4.0 }
  models: {}
instance_budget:
  daily_usd: 5.0        # -1 = sem teto
  timezone: "America/Sao_Paulo"
data_dir: "data"
```

Use `/uso` para o consumo próprio, `/uso todos` (admin) para a tabela da
instância e `/teto liberar <usd>` (admin) para elevar o teto do dia. O teto
global vale para todos, inclusive admins.

### Comandos

| Comando | Quem pode usar |
|---|---|
| `/eu` | todos, inclusive não autorizados |
| `/uso` | membros e admins |
| `/uso todos` | admin |
| `/acesso listar` | admin |
| `/acesso adicionar <principal> [admin\|membro]` | admin |
| `/acesso remover <principal>` | admin |
| `/acesso chat adicionar <id>` | admin |
| `/acesso chat remover <id>` | admin |
| `/acesso chat listar` | admin |
| `/teto liberar <usd>` | admin |
| `/auditoria [n]` | admin |
| `/auditoria <principal> [n]` | admin |
| `/agenda`, `/agenda remover <id>` | membros e admins |
| `/esquecer`, `/esquecer confirmo` | membros e admins |

### Validar antes de subir

```bash
bin/supernova check-config supernova.yaml
make check-config
```

Erros impedem o boot; avisos são registrados no log.
