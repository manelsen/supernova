# PRD-W, linha de base (W-00)

Conferido em 29/11/2026 no master `801ed50`, contra a seção 2 da
[PRD-W](../prd/PRD-W-wizard.md) (escrita no master `7642425`, 26/11).

## 1. A seção 2, no master de hoje

| Afirmação da PRD | Hoje |
|---|---|
| `wizard.gleam` com 963 linhas, gera `supernova.yaml`, roda com `gleam run` | Igual. Entrada em `wizard_main.gleam`; `make configure` e `bin/supernova configure` chamam `gleam run -m supernova/wizard_main`. |
| `bin/supernova`: CLI local sobre `make` e o código-fonte | Igual (95 linhas). Há uma cópia antiga em `scripts/quickstart/supernova`, da PRD superada. |
| `docker.yml` publica só a imagem da Supernova, amd64 e arm64, em tags `v*` | Igual. Também constrói (sem publicar) em PR para o master e aceita `workflow_dispatch`, mas com `push` só no evento `push`, ou seja, o `workflow_dispatch` constrói sem publicar. |
| O computador não é publicado; despachante, proxy e túnel ainda não existem | **Mudou.** A PRD-K criou `despachante/`, `saida/` e o túnel (`cloudflared/config.yml`, imagem oficial `cloudflare/cloudflared` fixada por digest). Cada um tem workflow de teste (`despachante.yml`, `saida.yml`, `computador.yml`), que constrói a imagem mas não publica. No `docker-compose.yml`, `supernova`, `despachante`, `saida` e `computador` usam `build:`; só `cloudflared`, `searxng`, `gowa`, `prometheus` e `grafana` usam imagens de fora. |
| `computador` pede passos manuais com `sudo` (gVisor, firewall) em `COMPUTADOR.md`; as regras nunca foram aplicadas por roteiro | Igual. As regras agora cobrem `brc+` (uma ponte por pessoa) e `br-computador` (SearXNG). Ainda não persistem: o documento só sugere `iptables-persistent`. |
| Detecção: Docker, Compose ≥ 2.33.1, `runsc`, KVM | Igual. O Compose ≥ 2.33.1 vem do `gw_priority` do SearXNG e da saída. |

## 2. O que o wizard antigo pergunta

1. Nome da aplicação (`my-bot`).
2. Canal: 1 de 10 (Discord, Telegram, Matrix, Lark, Google Chat, Slack,
   Mattermost, WeChat Work, WhatsApp, todos).
3. Para cada canal escolhido: o token, com um guia de passos (Discord e
   Telegram); no Discord, `app_id` e `guild_id` opcionais; no WhatsApp,
   `bridge_url` e `device_id`.
4. Provedor do modelo (lista numerada), a chave e o modelo.
5. "Memory backend": nenhum, SQLite ou Redis.
6. Onde gravar (`/config/supernova.yaml`).

## 3. O que se aproveita

| Do wizard antigo | Destino |
|---|---|
| `read_line` e `write_file` do `supernova_wizard_ffi.erl` | Aproveitados. |
| Guias de passos do BotFather e do Developer Portal | Aproveitados, traduzidos (W13). |
| `parse_choice` e a pergunta numerada que repete até a resposta valer | Aproveitados; cada pergunta passa a dizer o padrão (W2). |
| Separação entre estado puro e `generate_yaml` testável | Aproveitada: estado → arquivos é função pura, testada sem terminal. |

| Do wizard antigo | Por que não se aproveita |
|---|---|
| Banner e seções com caracteres de desenho de caixa (`╔═╗`, `───`) | Proibidos pela W2. |
| Textos em inglês | W13. |
| Matrix, Lark, Google Chat, Slack, Mattermost, WeChat Work | W7: só Telegram, Discord e WhatsApp. |
| "Memory backend" (SQLite, Redis) | Não existe mais. A memória é `conversation.recall` (PRD-M), com chave da Perplexity ou do Gemini. |
| `providers.default.provider` e `memory_backend` no YAML gerado | Formato que o `config.gleam` de hoje não lê: os provedores são um mapa por nome (`providers.gemini.api_key`). O YAML gerado hoje não sobe. |
| Tokens e chaves escritos no `supernova.yaml` | Vão para o `.env` (modo 600); o YAML só traz `${VAR}`. |
| `environment: development` e nenhum bloco `access` | A instância nasce em grupo fechado (W9), com `access.mode: allowlist` e sem admins até o pareamento (W10). |
| Rodar com `gleam run` | Na imagem publicada, `/app` é de root e a Supernova roda como `supernova`; `gleam run` tentaria compilar. O wizard roda pelo `erl`, como o `CMD` da imagem (`supernova@wizard_main:main()`). |

## 4. Lacunas que as histórias precisam fechar

- **W-01:** não há imagem publicada de `despachante`, `saida` e
  `computador`. O `docker-compose.yml` usa `build:` para elas e a imagem da
  Supernova. O de release precisa de `image:` com versão e digest.
- **W14 × despachante:** as vagas estão fixas no código
  (`LIMITS.maxOn = 4`, `despachante/despachante.mjs`), e cada computador
  tem 1,5 GB (`LIMITS.memoryBytes`), o que bate com a fórmula da seção 3.1.
  Para o wizard escolher as vagas, o despachante precisa lê-las do ambiente
  (`DESPACHANTE_VAGAS`, de 1 a 4).
- **W10 × acesso:** existe pareamento só para o WhatsApp
  (`channel/pairing.gleam`: o código que o GOWA dá para ligar o aparelho), o
  que é outra coisa. Não há código de primeiro admin. Hoje o primeiro admin
  entra por `SUPERNOVA_ACCESS_ADMINS` ou por `access.admins` no YAML.
- **W-03:** as regras de firewall não persistem entre reinícios.
- **Gates:** `shellcheck` não faz parte do CI (o runner `ubuntu-latest` já o
  traz). Não há testes de scripts bash: os `scripts/teste-*.sh` são
  conferências com Docker de verdade, rodadas no CI ou à mão.
- **Saúde:** `/health/ready` existe (`health/server.gleam`) e responde na
  porta 8080 de dentro do contêiner, que não é publicada. A espera da
  primeira subida usa o `healthcheck` do compose (`docker compose ps`) ou
  `docker compose exec supernova wget`.
