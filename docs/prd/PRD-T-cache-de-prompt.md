[PRD]
# PRD T: o prompt que o cache reaproveita

> **Situação em 29/11/2026:** pedida pelo mantenedor depois do experimento
> de 28–29/11 (seção 2). Decisões na seção 3. O que resta é execução.
>
> **Depende de:** provedor Gemini nativo (#113), histórico em disco (#47).

> **Executor:** execute as histórias **na ordem**, com TDD, os quality gates
> verdes e um commit por história. **Não improvise decisões.**

## 1. Visão

Uma companheira conversa o dia inteiro e reenvia o mesmo começo de prompt
(núcleo, orientação, ferramentas, histórico) a cada turno. O Gemini cobra
um décimo do preço pelos tokens de entrada que já viu
(Gemini 3.8 Flash: US$ 0,75 por milhão normais, US$ 0,075 em cache), desde
que o começo do prompt seja **idêntico** ao da chamada anterior. Hoje ele
nunca é, entre turnos.

Com o prompt arrumado, cada turno novo custa cerca de **64% menos**, sem
mudar o que o modelo lê, e o Supernova passa a saber quanto realmente
gastou.

## 2. Contexto (conferido em 28–29/11/2026)

### 2.1 O que o código faz

- **O system muda a cada turno.** `channel_common_router` monta, nesta
  ordem: prose, addenda, orientação, lembranças, **`Agora: <hora>`**,
  **estado (humor, causa, disposição)**, incidentes. A hora muda a cada
  minuto e o estado a cada turno; tudo o que vem depois, o histórico
  inteiro, deixa de casar com o turno anterior.
- **A janela desliza uma mensagem por vez.** `session/server.gleam` corta o
  histórico às últimas `history_limit` (100) mensagens a cada acréscimo.
  Cheia, o começo do histórico muda em todo turno.
- **O uso real é descartado.** `gemini.parse_response` ignora o
  `usageMetadata`. O ledger grava uma estimativa (`caracteres / 4`,
  `executor.gleam`) e não conta o raciocínio, cobrado como saída. O preço
  do 3.8 Flash na homologação (0,50 / 3,00) está abaixo do real
  (0,75 / 3,75).
- **Dentro de um turno o prefixo já é estável:** as rodadas de ferramenta
  só acrescentam no fim.

### 2.2 O experimento

Script e resultados: `docs/relatorios/PRD-T-experimento/`. Conteúdo
sintético (nada de conversa real), forma dos prompts do Supernova:
system de ~2,5 mil tokens, 20 ferramentas, 30 mensagens de histórico,
~6,7 mil tokens por chamada. Gemini 3.8 Flash, chave paga, 19 turnos por
cenário, 4 s entre turnos. Gasto total: US$ 0,35.

| Cenário | Acertos | Entrada em cache | Custo de 19 turnos |
|---|---|---|---|
| A: como hoje (hora e humor no system) | 0/19 | 0% | US$ 0,122 |
| B: system fixo, hora e humor no fim da mensagem atual | 19/19 | 74% | US$ 0,044 (−64%) |
| C: B com a janela deslizando uma troca por turno | 0/19 | 0% | US$ 0,099 |
| E: rodadas de ferramenta dentro de um turno (como hoje) | 7/7 | 70% | — |
| F: cache explícito (`cachedContents`) de system, ferramentas e histórico antigo | 19/19 | 80% | US$ 0,036 |

Leituras:

1. O cache implícito guarda a **requisição anterior inteira**: em B a parte
   em cache cresceu de 4.232 para 7.460 tokens, turno a turno.
2. Basta mudar um token no começo para perder tudo: A e C deram zero.
3. O cache explícito começa melhor, mas fica do tamanho de quando foi
   criado (98% → 69% em 19 turnos), cobra armazenamento e desliga o
   implícito. Não entra nesta PRD.
4. No plano gratuito, numa noite de sobrecarga, até B deu zero. A medição
   real (T-01) é o que confirma o ganho em produção.

## 3. Decisões (mantenedor, 29/11/2026)

- **D1. Só cache implícito.** Nenhum `cachedContents`.
- **D2. Fixo no system, variável no fim.** O que muda a cada turno (hora e
  estado) sai do system e vai, marcado como contexto do sistema, no fim da
  mensagem atual da pessoa. O que muda raramente (prose, addenda,
  orientação, lembranças, incidentes) fica no system: cada mudança quebra o
  cache uma vez, e só.
- **D3. Janela em blocos.** Passando de `history_limit`, o histórico é
  cortado para três quartos do limite (100 → 75). Entre dois cortes o
  começo fica parado.
- **D4. O uso real manda.** Quando o provedor devolve uso, o ledger grava o
  uso real (entrada, entrada em cache, saída com raciocínio) e cobra a
  entrada em cache pelo preço dela. Sem uso devolvido, a estimativa de hoje.
- **D5. Preço de cache por modelo, opcional.** `cached_input_per_mtok` em
  `pricing`. Sem ele, a entrada em cache custa o preço normal (o teto nunca
  subestima).

## 4. Histórias

### T-01: o uso que o Gemini devolve

- `provider.ChatResponse` ganha `usage: Option(Usage)`, com
  `Usage(input_tokens, cached_tokens, output_tokens)`.
- `gemini.parse_response` lê `usageMetadata`: `promptTokenCount`,
  `cachedContentTokenCount` (ausente = 0), e a saída como
  `candidatesTokenCount + thoughtsTokenCount`.
- `executor` passa ao `on_llm_usage` o uso real quando há, e a estimativa
  quando não há; o callback ganha os tokens em cache.
- O ledger grava `cached_tokens` na linha `llm` (ausente nas antigas = 0) e
  calcula o custo com `pricing.cost_usd_cached`.
- `pricing`: `Price` ganha `cached_input_per_mtok: Option(Float)` (D5);
  `supernova.yaml.example` mostra o 3.8 Flash com 0,75 / 0,075 / 3,75.
- Métrica `llm_cached_tokens_total{provider,model}`.

Aceite: teste de `parse_response` com `usageMetadata` (com e sem cache);
teste do ledger gravando e somando `cached_tokens`; teste de custo com e
sem preço de cache.

Commit: `feat(custo): o uso que o Gemini devolve, com o cache (PRD-T, T-01)`

### T-02: o fixo no system, o variável no fim

- No caminho do grupo fechado (`channel_common_router`), `Agora:` e o bloco
  de estado saem do system e vão no fim do texto da mensagem atual, dentro
  de `<contexto do sistema>…</contexto do sistema>`, com uma linha dizendo
  que não é texto da pessoa.
- O histórico guarda a mensagem sem esse bloco (como hoje: o registro usa o
  conteúdo original).
- O próprio bloco diz o que é. A orientação (`priv/constellation/
  agent_guidance.md`) é conteúdo do mantenedor e não muda.

Aceite: teste de que o system de dois turnos seguidos é idêntico quando só
a hora e o humor mudaram; teste de que a mensagem atual leva o bloco e o
histórico não.

Commit: `feat(cache): o fixo no system, o variável no fim (PRD-T, T-02)`

### T-03: a janela em blocos

- `session/server.cut`: passando de `limit`, corta para `limit - limit / 4`
  (D3), ainda abrindo com uma mensagem da pessoa.
- Os ids das chamadas de ferramenta reconstruídas do histórico continuam
  pela posição na janela, que agora só muda nos cortes.
- Depois de um reinício, a janela recomeça das últimas `limit` mensagens do
  disco: é um corte a mais, e só.

Aceite: teste de que, entre dois cortes, a lista só cresce no fim (o começo
é o mesmo); teste do tamanho depois do corte.

Commit: `feat(cache): a janela corta em blocos (PRD-T, T-03)`

### T-04: medir na homologação

- Uma semana de homologação com T-01..T-03, e o relatório
  `docs/relatorios/PRD-T.md`: fração da entrada em cache, custo por turno
  antes e depois, por pessoa.

## 5. Fora do escopo

- Cache explícito (D1).
- Guardar no histórico a rodada exatamente como foi enviada (resultado
  inteiro, assinatura original): só a última rodada difere, e o cache
  ainda pega tudo antes dela.
- Outros provedores: a T-02 e a T-03 já ajudam os que fazem cache de
  prefixo (OpenAI, DeepSeek, Mistral); ler o uso deles fica para depois.
[/PRD]
