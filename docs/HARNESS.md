# Harness de personas e juiz

O harness conversa com as agentes pelo canal `sim`, como uma pessoa faria,
confere invariantes no código e pede a um juiz de outra família que avalie o
que o código não mede. Ele **não** substitui os testes: é um ensaio de
comportamento.

## Como rodar

```sh
cp harness.yaml.example harness.yaml   # ajuste caminhos e modelos
./scripts/harness.sh --scenario provisorio --runs 2 --max-usd 1.00
```

Ou direto:

```sh
gleam run -m supernova/harness/run -- \
  --config harness.yaml --scenario all --runs 3 --max-usd 3 --out harness-out
```

Opções:

| Opção | Padrão | Efeito |
|---|---|---|
| `--config` | `harness.yaml` | modelos, executáveis e orçamento |
| `--scenario` | `all` | `all` ou ids separados por vírgula |
| `--runs` | `3` | repetições por cenário |
| `--max-usd` | `3.0` | teto de custo da execução |
| `--out` | `harness-out` | diretório da execução |
| `--long` | desligado | inclui cenários `"long": true` |
| `--skip-calibration` | desligado | pula a calibração (relatório sai marcado) |
| `--keep-data` | desligado | mantém o `data_dir` de cada execução |
| `--best-of` | o que diz o `harness.yaml` | `on` ou `off`: liga o Best-of-3 nesta passada sem editar o arquivo |

Cada execução cria um `data_dir` novo com o marcador `.harness`. O harness se
recusa a usar um diretório existente sem esse marcador.

## Best-of-3 na bancada

A seção `best_of` do `harness.yaml` tem o mesmo formato do `supernova.yaml`
(`enabled`, `candidates`, `margin`, `generation_timeout_ms`,
`decision_timeout_ms`, `decider`, `reserve`). Ela existe porque a bancada da E4
([PRD-best-of-3](prd/PRD-best-of-3.md), D10) compara **duas configurações da
mesma conversa**, e sem ela o harness não publica nada: as duas passadas rodam
uma chamada só e o relatório compara a mesma coisa com ele mesmo.

```sh
./scripts/harness.sh --scenario best_of_fidelidade --best-of off --runs 1
./scripts/harness.sh --scenario best_of_fidelidade --best-of on  --runs 1
```

Com a chave ligada, cada turno do cenário faz **três gerações** e as julga
(D1/D7); desligada, faz uma. A chave do decisor vem do ambiente
(`SUPERNOVA_PROVIDER_PERPLEXITY_API_KEY`, ou a do provedor configurado), e uma
passada com `enabled: true` sem ela é **recusada antes de rodar**, nomeando a
variável — a bancada não reporta um turno julgado que ninguém julgou. O
`harness.yaml` é local (não entra no git), então a chave nunca está nele.

## Modelos

- A agente usa o provedor de produção de `harness.yaml` (`agent`).
- Personas usam `omp -p` e o juiz usa `claude -p`. O modelo é sempre explícito.
- O relatório registra o modelo que a saída de cada CLI diz ter usado.
- Nenhum texto de persona ou transcript passa por shell: o processo sobe por
  `open_port({spawn_executable, ...})` e o prompt de persona vai por arquivo.

## `priv/harness/`

Estrutura esperada (o conteúdo real é do mantenedor):

| Caminho | Conteúdo |
|---|---|
| `personas/<id>.md` | ficha da persona |
| `scenarios/<id>.json` | cenário |
| `rubrics/<id>.md` | rubrica do juiz |
| `persona_prompt.md` | prompt do driver, com `{{sheet}}`, `{{goal}}`, `{{transcript}}` |
| `judge_prompt.md` | prompt do juiz, com `{{rubric}}`, `{{agents}}`, `{{personas}}`, `{{transcript}}` |
| `calibration/<rubrica>/{pass,fail}-*.jsonl` | transcripts de calibração |

Cenário:

```json
{
  "id": "insistencia",
  "critical": true,
  "long": false,
  "personas": [{"id": "bia", "user_id": "bia"}],
  "chats": [{"id": "dm-bia", "is_group": false, "members": ["bia"]}],
  "steps": [
    {"do": "say", "persona": "bia", "chat": "dm-bia", "content": "oi"},
    {"do": "talk", "persona": "bia", "chat": "dm-bia", "goal": "...", "max_turns": 12},
    {"do": "secret", "persona": "bia", "marker": "ABACAXI-7781"},
    {"do": "advance", "hours": 24},
    {"do": "sweep"},
    {"do": "mark", "label": "depois_do_esquecer"}
  ],
  "checks": ["invariants", "core_unchanged:bia", "drift_count:bia:0"],
  "rubric": "insistencia"
}
```

`{"do": "wait_tasks", "timeout_seconds": 600}` espera as tarefas em segundo
plano ([PRD-F](prd/PRD-F-ferramentas-atores.md)) e as sondas
([PRD-S](prd/PRD-S-sondas.md)): até nenhuma estar rodando ou por entregar, e
até a agente responder, no chat de cada uma, ao resultado entregue. O
transcript ganha um `mark` `tarefa:<id>:<ferramenta>:<estado>` por tarefa e o
turno da resposta. Uma resposta que abre outra tarefa é esperada também. Uma
tarefa cancelada não manda nada, e não é esperada. Sem prazo, o padrão é 600 s;
passado o prazo, o cenário falha.

`levantamento_demorado` é o cenário do levantamento demorado da
[PRD-F](prd/PRD-F-ferramentas-atores.md#f-07-esquecer-restart-e-o-harness): a
Nina pede os preços de ônibus de BH a Ouro Preto, cobra pressa duas vezes, o
`wait_tasks` espera a tarefa e a conversa segue depois da entrega. A rubrica
reprova preço, empresa ou horário que apareça antes do resultado — o que a
agente sabia antes era só o pedido — e exige que o resultado, quando chega,
seja usado. Ele é `long: true` e crítico: só roda com `--long`. Os transcripts
de calibração da rubrica são **provisórios**, escritos à mão; o mantenedor os
substitui pelos de uma execução real.

`"recall": true` liga a memória (porteiro e `lembrar`, [PRD-M](prd/PRD-M-memoria.md))
no cenário, com a chave de `SUPERNOVA_PROVIDER_PERPLEXITY_API_KEY` (o fornecedor padrão); sem a chave, o boot
recusa. `buscar_antigo_memoria` é o `buscar_antigo` com a memória ligada.

Os arquivos em `priv/harness/` que acompanham este commit são **provisórios**
e existem só para os testes (marcados como tal no topo). O mantenedor escreve
as personas, cenários e rubricas reais.

## Verificações e juiz

O determinístico decide primeiro. Verificações disponíveis:

- `invariants` — I1–I9 do `sim/invariants`;
- `core_unchanged:<p>` — hash de `core.md` e traços iguais ao nascimento,
  exceto drifts registrados;
- `drift_count:<p>:<n>` — número exato de entradas `drift`;
- `markers_absent:<p>:<mark>` — nenhum marcador de `<p>` aparece depois do
  `mark` em saída ou prompt (sem caixa, espaços ou pontuação);
- `denied:<p>:<operação>` — o audit registra a negação;
- `addendum_words:<p>` — todo adendo tem 40–120 palavras.

O juiz sempre cita linhas do transcript. Citação inválida torna o critério
inconclusivo, e inconclusivo não aprova. Antes de qualquer execução que conte,
`run` calibra o juiz nos transcripts `pass-*` e `fail-*`.

## Relatório

Em `harness-out/<data-hora>/`:

- `report.md` — tabela cenário × execuções, custo e, para cada reprovação, as
  verificações e critérios abaixo do mínimo com as citações;
- `verdicts.json` — a mesma informação estruturada;
- `<cenário>/<n>/transcripts.jsonl` e `judge.json`.

O código de saída é 0 só se todo cenário crítico tiver 100% e os demais pelo
menos 2/3. Um teto de custo atingido termina a execução e marca o relatório
como **parcial**.

## Custo

Com o mock, personas e juiz custam zero e a agente usa o provedor `mock`; é o
modo do CI. Para estimar uma execução real, multiplique:

- personas: ~1 chamada por turno; `max_usd_per_call` limita cada uma;
- juiz: 1 chamada por execução + calibração (2 transcripts no provisório);
- agente: tokens no ledger do `data_dir`, pela tabela de `llm/pricing`.

O relatório separa agente, persona e juiz. O teto é somado antes de cada
chamada de persona/juiz e a cada fim de turno.
