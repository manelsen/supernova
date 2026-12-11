[PRD]
# Hexagonal: o quê e o porquê

> **Situação em 08/12/2026:** aprovada pelo mantenedor, com D1 a D6. Os issues dos épicos só se abrem
> depois dela. O como está no [RFC Hexagonal](../rfc/RFC-hexagonal.md).
>
> **Depende de:** nada. Convive com o [Fênix](PRD-fenix.md): os dois mexem
> em `closed_group/runtime` e nos canais, e a ordem está na seção 7.

> **Executor:** agente autônomo. Um épico por PR, na ordem, cada um
> fechando o seu issue. Um commit por história, com os quality gates
> verdes. **Não improvise decisões.**

## 1. Visão

A Supernova nasceu com um desenho: o núcleo decide, os adaptadores falam
com o mundo, e cada componente do núcleo se divide em `types`, `pure` e
`actor`. O desenho funciona onde foi seguido. Em 08/12/2026, os módulos
`pure` e `types` de `core/` somavam 305 funções e nenhuma delas era impura.

O resto cresceu em volta. 47 módulos de `core/` ficam fora do padrão, com
decisão e efeito no mesmo arquivo. Os adaptadores carregam mais lógica pura do que
efeito. O núcleo importa provedores de modelo e implementações de
ferramenta. Nenhuma dessas coisas quebra nada hoje, e por isso sempre há
algo mais urgente.

Esta PRD faz duas coisas, nesta ordem. Primeiro põe uma trava: o que está
certo não pode piorar, e o que está errado fica contado e só pode diminuir.
Depois estende o padrão aos módulos soltos do núcleo, um por história, sem
mudar comportamento.

O alvo é a arquitetura hexagonal com casca de efeitos: **o núcleo decide e
não efetua; os efeitos acontecem numa casca fina, que chama o núcleo e
executa o que ele decidiu; as dependências apontam para dentro.**

## 2. Contexto (conferido em 08/12/2026, na `master` em `8ba63aa`)

O levantamento, com método, scripts e limites, está em
[`research/arquitetura-20261208/`](../research/arquitetura-20261208/README.md).

- **Tamanho:** 304 módulos, 92,5 mil linhas, 4.603 funções; 10 serviços no
  compose; 13 provedores de LLM.
- **Documentação:** `docs/architecture/` parou em 25/11. Desde então
  entraram 247 commits em 149 arquivos de `src`. A tabela de diretórios do
  `AGENTS.md` lista 6 dos 20 que existem.
- **O padrão cumpre o que promete:** nos módulos `pure` e `types` do núcleo,
  0 de 305 funções são impuras.
- **Os módulos soltos misturam:** 47 módulos de `core/` fora do padrão, com
  263 funções impuras e 256 puras nos mesmos arquivos. Os que mais
  concentram impureza:

  | Módulo | Funções | Impuras | Puras |
  |---|---|---|---|
  | `closed_group/runtime` | 54 | 39 | 9 |
  | `executor` | 63 | 33 | 26 |
  | `closed_group/global` | 27 | 23 | 0 |
  | `session/server` | 23 | 20 | 2 |
  | `tool_registry` | 14 | 12 | 1 |
  | `sub_agent` | 21 | 12 | 8 |

- **Setas que apontam para fora:** `core` importa `llm` 29 vezes, `tools`
  22 e `channel` 4; `channel` importa `adapters` 12 vezes (10 delas em
  `channel/registry`, que é quem monta os canais); `self` e `tools`
  importam `adapters/mcp/computer`.
- **Lógica pura nos adaptadores:** em `adapters`, `tools`, `llm` e `channel`,
  1.040 de 1.751 funções são puras. A planilha não separa tradução de
  formato, que pertence ao adaptador, de regra de domínio.
- **`@external`:** 460 declarações para 154 alvos em Erlang, em 140
  módulos. Não existe lista de quais são cálculo e quais são efeito.

Os números de pureza são o que duas réguas dizem juntas (um script que
propaga a impureza pelas chamadas, e um modelo decisório com um checklist).
Elas concordam em 96% das funções; as 161 em disputa não foram lidas.

## 3. Decisões (mantenedor, 08/12/2026)

- **D1. As camadas e a regra de dependência.** Quatro camadas: **núcleo**
  (`core/`, e as partes puras de `self/`, `memory/`, `agenda/`,
  `aprovacao/`), **portas** (`channel/port`, `channel/traits`,
  `llm/provider`), **adaptadores** (`adapters/`, `llm/providers/`,
  `tools/`) e **casca** (`supernova.gleam`, `config`, o registro dos
  canais, os `global`, os supervisores). Núcleo importa núcleo e portas.
  Adaptador importa portas e núcleo. Só a casca importa tudo.
  O mapa fino, módulo a módulo, fica na RFC.
- **D2. A trava só afrouxa para um lado.** As violações de hoje entram numa
  lista de exceções versionada. O CI falha quando aparece uma violação fora
  da lista, e também quando uma exceção da lista deixa de existir e não foi
  retirada. A lista só encolhe.
- **D3. `blackboard` e `memory_federation` ficam de fora**, como manda o
  `AGENTS.md`. Entram na lista de exceções e ninguém os toca.
- **D4. O modelo decisório entra pelo PR-Agent, e só avisa.** Um passo do
  mesmo workflow roda antes da revisão, pergunta ao modelo decisório sobre
  as funções de `core/` que o PR toca e compara com o verificador. As
  discordâncias, como dados (função e as duas leituras), entram nas
  instruções da revisão. Quem decide se vale um comentário é o revisor. O
  bloqueio continua com o verificador mecânico, que não depende de serviço
  de fora nem de preview.
- **D5. Onde mora a casca.** Um diretório novo, `src/supernova/casca/`,
  recebe o que hoje é composição espalhada (`channel/registry`, os
  `*/global`, `memory/boot`). O nome segue o do padrão; `shell` confundiria
  com `tools/safe_shell`.
- **D6. A ordem dos módulos soltos.** Do menor e menos arriscado para o
  maior: `tool_registry`, `sub_agent`, `closed_group/global`,
  `session/server`, `closed_group/runtime`, `executor`. O `executor` por
  último, com o método já calibrado.

## 4. O que o mantenedor vive

- Um PR que põe um efeito num módulo `pure` falha no CI com o nome da
  função e a cadeia de chamadas até o efeito.
- Um PR que faz o núcleo importar um adaptador falha no CI com a seta.
- `make arquitetura` mostra, em uma tela, quantas exceções restam por
  regra, e a lista delas.
- `docs/architecture/` descreve o que roda: os contêineres e quem fala com
  quem, qual modelo faz qual papel, as camadas e a regra de dependência.
- Depois de cada história do E3 ao E5, o número de exceções cai, e a
  Supernova se comporta igual.

## 5. Épicos e histórias

Cada épico é um issue e uma PR. Depois de cada história: os gates do
`AGENTS.md` verdes e `make arquitetura` verde.

### Épico E1: a trava (issue: #158)

- **E1-01. O registro dos `@external`.** Um arquivo versionado lista os
  alvos em Erlang que são só cálculo; todo alvo fora dele é efeito. Cada
  entrada foi conferida lendo o Erlang. Um teste falha se o arquivo cita um
  alvo que nenhum módulo declara.
  Commit: `feat(arquitetura): registro dos @external que são só cálculo`
- **E1-02. O verificador.** `make arquitetura` roda um verificador que
  calcula a pureza por função, com propagação pelas chamadas, e as setas de
  import entre camadas (RFC, seções 3 e 4). Duas regras: nenhum módulo
  `pure` ou `types` de `core/` tem função impura; nenhuma seta proibida fora
  da lista de exceções. Testes com módulos de mentira: efeito direto, efeito
  por chamada, efeito em função anônima, função recebida por parâmetro (não
  conta), variável com nome de função (não conta).
  Commit: `feat(arquitetura): verificador de pureza e de dependência entre camadas`
- **E1-03. A lista de exceções e o CI.** A lista nasce com as violações de
  hoje. O verificador falha com violação nova e com exceção vencida (D2). O
  passo entra em `test.yml` e nos quality gates do `AGENTS.md`.
  Commit: `ci(arquitetura): a trava entra nos gates, com a lista de exceções`
- **E1-04. A documentação do que roda.** `ARCHITECTURE.md` e
  `COMPONENTS.md` reescritos pelo código: contêineres, papéis dos modelos,
  os módulos que faltavam, as camadas de D1. A tabela de diretórios do
  `AGENTS.md` completa, e uma regra nova: PR que cria módulo, serviço ou
  provedor atualiza a arquitetura no mesmo PR.
  Commit: `docs(arquitetura): o que roda hoje, e a regra de manter em dia`

### Épico E2: as setas baratas (issue: #159)

- **E2-01. O registro dos canais vai para a casca.** `channel/registry` é
  composição: conhece todos os adaptadores. Muda para `casca/` (D5), e
  `channel/` deixa de importar `adapters/` por ele.
  Commit: `refactor(casca): o registro dos canais sai de channel/`
- **E2-02. `channel_kit` sem adaptador.** As duas dependências de
  `channel/channel_kit` em `adapters/telegram` e `adapters/discord_gateway`
  passam a chegar por parâmetro ou mudam de lado.
  Commit: `refactor(channel): channel_kit não importa adaptador`
- **E2-03. O núcleo recebe os traços do canal por parâmetro.** `core/ux`,
  `agenda/sweeper` e `aprovacao/servico` deixam de importar
  `channel/catalog`: quem chama entrega os traços, ou a função que os acha.
  `core/principal` e `closed_group/runtime` (catálogo e pairing) ficam para
  o E4-03: o portão é chamado em mais de cem pontos com o nome do canal, e
  trocar isso é a reforma do próprio portão.
  Commit: `refactor(core): o núcleo recebe os traços do canal por parâmetro`
- **E2-04. O computador por parâmetro.** `self/forget` deixa de importar
  `adapters/mcp/computer`: quem chama entrega a função que apaga o
  computador da pessoa. `tools/computador` continua importando o adaptador,
  e pode: os dois estão na mesma camada.
  Commit: `refactor(computador): o esquecimento recebe por parâmetro como apagar o computador`

### Épico E3: os soltos pequenos (issue: #160)

Cada história separa um módulo em `pure` e `actor` (ou casca), pela receita
da RFC, seção 5, sem mudar comportamento: os testes existentes passam sem
edição, e as funções puras novas ganham teste próprio.

- **E3-01.** `core/tool_registry`.
  Commit: `refactor(core): tool_registry em pure e actor`
- **E3-02.** `core/sub_agent`.
  Commit: `refactor(core): sub_agent em pure e actor`

### Épico E4: o grupo fechado e a sessão (issue: #161)

- **E4-01.** `core/closed_group/global`: o estado global passa a ser lido
  na casca e entregue por parâmetro. O que desce é um registro com uma
  função por leitura (`Ambiente`), para cada leitura acontecer na mesma
  hora de antes (RFC, seção 5).
  Commit: `refactor(closed_group): o global é lido na casca`
- **E4-02.** `core/session/server`.
  Commit: `refactor(session): server em pure e actor`
- **E4-03.** `core/closed_group/runtime`, e com ele `core/principal`: o
  portão recebe os traços do canal e o pedido de pareamento por parâmetro,
  e as três setas que sobraram do E2-03 saem da lista. Só depois do E2 a E4
  do Fênix (seção 7).
  Commit: `refactor(closed_group): runtime em pure e actor`

### Épico E5: o executor (issue: #162)

- **E5-01.** As 26 funções puras de `core/executor` saem para
  `executor/pure`, com testes.
  Commit: `refactor(executor): as decisões saem para executor/pure`
- **E5-02.** O que resta é o laço de efeitos: chama o modelo, chama a
  ferramenta, cobra o ledger. Cada passo decide em `pure` e efetua aqui. A
  ordem de admissão e cobrança no ledger não muda.
  Commit: `refactor(executor): o laço só efetua o que pure decidiu`

### Épico E6: o vigia (issue: #163)

- **E6-01. A varredura.** `make vigia` pergunta a um modelo decisório, com
  o checklist da RFC (seção 6) e a frase de defesa, se cada função de
  `core/` é pura, e lista onde ele discorda do verificador. Roda à mão, sem
  CI.
  Commit: `feat(arquitetura): make vigia, o modelo decisório contra o verificador`
- **E6-02. O vigia dentro do PR-Agent.** Um passo do workflow `pr-agent.yml`
  roda a mesma comparação só nas funções de `core/` que o PR toca e entrega
  as discordâncias à revisão como instrução extra. Sem chave, sem resposta
  ou com erro, a revisão segue sem elas. Só depois de o E6-01 mostrar, em
  uso, que as discordâncias valem a leitura.
  Commit: `ci(pr-agent): o vigia entrega as discordâncias à revisão`

## 6. Invariantes (cada uma com teste)

1. Nenhuma função impura em módulo `pure` ou `types` de `core/`.
2. Nenhuma seta proibida fora da lista de exceções; nenhuma exceção vencida
   na lista.
3. Todo alvo de `@external` fora do registro conta como efeito.
4. As histórias do E2 ao E5 não mudam comportamento. Um teste que existia
   só muda onde uma assinatura ou um import mudou: argumentos, imports e
   anotações de tipo. Nenhuma asserção nem valor esperado muda, e cada
   edição de teste é listada na mensagem do commit. Teste que precise mudar
   além disso é motivo de parar e chamar o mantenedor. (Regra do mantenedor
   em 08/12/2026, na execução do E2; antes, nenhum teste podia mudar.)
   Em 10/12/2026, no E3-02, o mantenedor aceitou também a troca do
   prefixo do módulo num construtor (`sub_agent.ResultSuccess` para
   `sub_agent_types.ResultSuccess`), porque o Gleam não reexporta
   construtores: o valor esperado é o mesmo.
5. As invariantes do kernel do `AGENTS.md` continuam: toda chamada de LLM
   passa pelo ledger; sem ledger, nega; `self/` e `.supernova/` só o kernel
   escreve.
6. O vigia (E6) nunca bloqueia e nunca recebe segredo: só o texto dos
   módulos tocados. O que ele entrega à revisão são nomes de função e
   números, nunca texto livre do modelo nem trecho do PR.

## 7. Riscos

- **O verificador erra.** É análise por texto, sem o compilador. No
  levantamento ele errou em 5 de 6 casos em que dois modelos discordavam
  dele. As correções conhecidas entram no E1-02 como testes; o resto
  aparece como falso positivo no CI e vira exceção anotada, com o motivo.
- **Conflito com o Fênix.** O Fênix mexe em `closed_group/runtime` e nos
  canais. O E4-03 espera o Fênix E2 a E4. O E2-01 daqui e o E3 do Fênix
  tocam o registro dos canais: quem entrar depois faz o rebase.
- **Refatorar sem mudar comportamento é a promessa mais fácil de quebrar.**
  Por isso a invariante 4, e o `executor` por último.
- **A lista de exceções vira depósito.** D2 obriga a retirar exceção
  vencida; `make arquitetura` mostra a contagem a cada rodada.
- **O modelo decisório está em preview**, e o texto de um PR é conteúdo
  não confiável para qualquer modelo que o leia. Por isso ele só avisa
  (D4), e a pergunta leva a frase de defesa.

## 8. Fora do escopo

- **`core` importando `llm` (29) e `tools` (22).** São as setas mais caras:
  pedem uma porta para o modelo e outra para as ferramentas, dentro do
  núcleo. Ficam na lista de exceções e pedem PRD própria.
- **Os tipos de configuração.** O verificador do E1 mostrou 14 módulos do
  núcleo, dos canais e dos adaptadores importando `config`, que junta os
  tipos e a carga do arquivo. Separar os tipos fica para PRD própria.
- **As 1.040 funções puras dos adaptadores.** Antes de mover qualquer uma é
  preciso separar tradução de formato de regra de domínio, e essa pergunta
  ainda não tem régua.
- **`channel_common_router`** (3.943 linhas), `config` (2.512) e
  `telegram` (2.346).
- `blackboard` e `memory_federation` (D3).
- Os 29 `spawn_unlinked`: são do Fênix.
