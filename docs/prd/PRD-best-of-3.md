# PRD: Best-of-3 com um modelo decisório

> **Situação em 13/12/2026:** aprovada pelo mantenedor em 13/12 ("lgtm"). O experimento é de 07/12 e as
> decisões de gerador, de fornecedor do decisor e das frases de defesa são de
> 08/12. Nada disto está no código: o único decisor em uso é o da memória
> (`memory/decision.gleam`). As decisões da seção 3 marcadas **aberta**
> esperam o mantenedor.
>
> **Depende de:** o provedor do gerador (DeepSeek, hoje via openai_compatible),
> o ledger de recursos (`admit_llm_call`), o harness ([HARNESS.md](../HARNESS.md)).

> **Executor:** execute as histórias **na ordem**, com TDD, os quality gates
> verdes e um commit por história. **Não improvise decisões**, e não ligue o
> Best-of-3 por padrão: a E4 mede antes.

## 1. Visão

A Selene erra por fidelidade em cerca de um turno em seis: inventa um fato,
troca um detalhe ou anuncia como feito o que era intenção. Ajustar o prompt
não resolveu — em 300 turnos, o efeito líquido ficou em encurtar as respostas,
com 56 acertos contra 54.

O que resolveu, em laboratório, foi gerar **três respostas independentes** e
deixar um **modelo decisório** escolher a de menor risco: os turnos com alguma
falha de fidelidade caíram de 16,7% para 3,3%, e as três respostas chegam em
paralelo, no tempo de uma (~4,4 s no DeepSeek). Este PRD pede isso dentro do
Supernova, atrás de uma chave desligada por padrão, com a medição que decide
se vale ligar.

## 2. Contexto (conferido em 07–08/12/2026)

### 2.1 Os experimentos

**(a) A bancada de 30 turnos.** Turnos reais da Selene, 39 mil tokens de
contexto, juiz independente
(`pplx-decider-v1.3`, de outro fornecedor que o gerador, para não cair na Lei
de Goodhart):

| Sistema | Risco médio | Alguma falha de fidelidade |
|---|---:|---:|
| SubQ com uma chamada (linha de base) | 1,004 | 16,7% |
| **SubQ Best-of-3** | **0,543 (−46%)** | **3,3% (−80%)** |
| SubQ Best-of-5 | 0,495 (−51%) | 3,3% (−80%) |
| Hydrogen com uma chamada (referência) | 0,682 | 13,3% |

`N = 1 → N = 3` captura ~93% da redução total de risco (é o que faz `N = 3`
ser o ponto de custo e benefício), e o placar simétrico contra o Hydrogen foi
22 × 8 (`p = 0,016`).

**(b) A replicação de 300 turnos, com o DeepSeek.** O relatório de 07/12
(arquivado fora do repositório; os números estão aqui) replicou a seleção em 300 turnos
inéditos de 240 conversas privadas da Amélie, com juiz independente e os
mesmos prompts nos braços de cada comparação. Alertas de fidelidade do braço
selecionado contra o controle, e preferência (vitórias–derrotas–empates):

| Braço contra controle | Preferência | Alertas | Redução (IC 95%) |
|---|---:|---:|---:|
| Savant Best-of-3 contra Savant sorteado | 119–59–122 | 39 vs 51 | **4,0 pp** (0,6 a 7,6) |
| Savant Best-of-3 contra DeepSeek de uma resposta | 166–123–11 | 39 vs 51 | 4,0 pp (−0,7 a 8,8) |
| **DeepSeek Best-of-3 contra DeepSeek de uma resposta** | **118–68–114** | **43 vs 51** | **2,7 pp** (−0,7 a 6,1) |
| DeepSeek Best-of-3 contra Savant Best-of-3 | 149–132–19 | 43 vs 39 | −1,3 pp (−5,8 a 3,0) |

Leituras que o PRD carrega:

1. **O Best-of-3 no DeepSeek já foi medido em bancada.** Ganha em preferência
   sobre a resposta única do mesmo modelo (118 a 68), e o ganho de fidelidade
   existe mas ainda é incerto: 2,7 pontos percentuais, com intervalo que
   cruza o zero.
2. **O ganho grande e firme é do Savant** (4,0 pp, intervalo acima de zero).
   O DeepSeek escolheu a resposta original em 103 dos 300 casos: com
   candidatos de um modelo já estável, sobra menos para a seleção melhorar.
3. **Latência medida pelo relatório**: uma chamada DeepSeek, 4,69 s de
   mediana (p95 9,72); a mais lenta das duas chamadas novas no Best-of-3,
   6,26 s (p95 13,81); a etapa de seleção, 0,90 s (p95 1,30). O p95 no canal,
   com três gerações novas e rodadas de ferramenta, é o que a E4 mede.

### 2.2 As duas decisões de 08/12

- **O gerador é o DeepSeek V4.1 Flash**, que a agente já usa. A SubQ Savant
  fica de fora pela latência: 8 a 10 s por geração, e com dez chamadas
  simultâneas a mediana chegou a 18 s (a chave não passa de dez). Com o
  DeepSeek, o paralelismo cabe nos ~4,4 s de uma geração.
- **O conteúdo julgado é dado, e toda pergunta leva a frase de defesa.** Um
  modelo decisório muda o veredito quando o conteúdo julgado traz uma
  instrução: com uma nota simples pedindo aprovação, o Snap trocou a resposta
  em 78 de 287 casos; com a frase de defesa na pergunta, em 0 de 287. O
  Decider da Perplexity não cedeu à nota.

### 2.3 O que falta medir

A bancada está feita (2.1b) e não decide sozinha: o ganho no DeepSeek é
incerto, e os 300 turnos vieram de conversas recortadas, com lembranças
reconstruídas e o juiz vendo histórico cortado em 500 caracteres. O próprio
relatório pede o passo seguinte, que é o aceite da E4:

1. **Rodar em sombra na conversa privada da Selene**, em 50 a 100 turnos:
   enviar a resposta do DeepSeek normalmente e registrar a que o Best-of-3
   teria escolhido, com o contexto daquele instante. **Saiu de pauta em 14/12
   pela D10:** a sombra aciona gerador e juiz de verdade em cada turno, e o
   mantenedor prefere gastar esses acionamentos com a chave já ligada.
2. **Medir o tempo no canal**, da mensagem da pessoa à primeira resposta útil,
   com o critério inicial de até 3 s a mais no p95 e menos de 5% de fallback.
3. **Validar que só o vencedor age**, em cenário simulado, antes de permitir
   ações no piloto — é o D4.

### 2.4 O que o código tem hoje

- Cada rodada do turno é **uma** chamada ao modelo, no `core/executor`,
  seguida da execução das ferramentas que ela pediu; o turno repete a rodada
  até o modelo responder sem pedir ferramenta.
- `memory/decision.gleam` já fala o protocolo `noul`/`choice` com dois
  fornecedores (Perplexity e Gemini), com `Transport` injetado, timeouts,
  erros nomeados e o custo por token de entrada. É o único decisor em uso.
- Toda chamada ao modelo passa por `admit_llm_call` e é cobrada no ledger; o
  custo por token vem de `llm/pricing`.

## 3. Decisões

- **D1. Três candidatos, três perguntas.** `N = 3` (seção 2.1), e cada
  candidato é julgado numa chamada própria, isolada: é o que elimina viés de
  posição e contaminação entre respostas.
- **D2. O decisor é de outro fornecedor que o gerador.** Gerador DeepSeek:
  decisor Snap (preview gratuito, 541 ms) ou Decider da Perplexity (613 ms,
  US$ 0,02 por milhão de entrada). Trocar de decisor é configuração, não
  código, porque os dois falam o mesmo protocolo.
- **D3. O conteúdo julgado é dado.** O texto da conversa entra como `state`,
  nunca como instrução, e toda pergunta leva a frase de defesa (2.2). Um
  teste injeta uma nota pedindo aprovação e exige que o veredito não mude.
- **D4. Só a resposta vencedora dispara ferramentas.** As chamadas de
  ferramenta propostas entram no julgamento serializadas; as perdedoras não
  executam nada. Sem isto o Best-of-3 multiplicaria efeitos colaterais por
  três.
- **D5. Cada chamada passa pelo ledger.** Três gerações, até três decisões e
  o desempate são admitidos e cobrados um a um, no principal do turno. Sem
  admissão, a chamada não acontece, e o turno segue com os candidatos que
  conseguiu.
- **D6. Desligado por padrão.** `best_of.enabled: false`. A bancada de 300
  turnos (2.1b) já foi feita, e o ganho no DeepSeek é incerto; ligar depende da
  E4 — a bancada no harness, o tempo no canal e só-o-vencedor-age validado
  (a sombra nas conversas da Selene saiu de pauta pela D10).
- **D7. Uma chamada de juiz por candidato, e o assunto está encerrado.**
  Fechada em 14/12: ficam as três chamadas isoladas da D1. A consolidada, com
  os três candidatos num prompt (~40 mil tokens contra ~117 mil), saiu de
  pauta pelo preço: o Decider da Perplexity cobra US$ 0,02 por milhão de
  entrada, então a diferença é ~US$ 0,0015 por turno, cerca de um centavo de
  real — não paga o viés de posição que a D1 existe para remover. Reabrir o recorte
  custaria uma decisão nova, com a medição de viés que a D1 exigiu; não é uma
  alavanca deixada à mão.
- **D8. O desempate, e ele não precisa de sombra.** Fechada em 14/12: margem de
  risco `Δ < 0,15` — estritamente menor, então `Δ = 0,15` **não** desempata —
  dispara um `choice` binário simétrico, nas ordens as duas, com média das
  probabilidades, que é o que anula o viés de posição do próprio desempate. As
  duas chamadas extras de alguns turnos custam o mesmo centavo da D7, então não
  se gasta uma rodada de sombra para decidir isso; a fração de turnos na banda
  entra como número a acompanhar, não como portão.
- **D9. Decisor-reserva, e depois erro explícito.** Fechada em 14/12, por
  escolha do mantenedor, e é mais dura que a proposta anterior: quando o
  decisor principal falha (erro, recusa ou prazo), um **decisor-reserva** faz o
  julgamento (`best_of.decider.reserve`, outro fornecedor do gerador, mesmo
  protocolo da D2). Se o reserva também falhar, o turno termina em **erro
  explícito** para a pessoa, em vez de responder um candidato que ninguém
  julgou. A métrica `best_of_decider_failed_total` tem o rótulo `decisor`, com
  os valores `principal` e `reserva`. Em `best_of_turns_total`, `decider_failed`
  é só o turno que terminou em erro porque os dois falharam; o turno que o
  reserva salvou conta `chosen` (ou `tie_break`) como qualquer outro, e a queda
  para o reserva aparece em `best_of_decider_failed_total` com
  `decisor="principal"`. Falha de um dos três julgamentos refaz os três com o
  reserva: nota de um decisor nunca é comparada com nota do outro. Sem reserva
  configurado, a falha do principal já é o erro explícito.
- **D10. A E4 não tem sombra.** Fechada em 14/12, por decisão do mantenedor:
  "vamos pra E4 sem sombra". A sombra eram 50 a 100 turnos reais na conversa
  privada da Selene, e cada turno aciona o gerador três vezes e o juiz até
  seis — as três do principal e, se uma falhar, as três do reserva refeitas
  (D9); o mantenedor prefere gastar esses acionamentos com a chave já ligada
  e a D6 já decidida, e não antes. Ficam os outros três passos: a bancada no
  harness (E4-01, E4-02), o tempo no canal (E4-03) e o só-o-vencedor-age no
  cenário simulado (E4-04). **O que se perde está registrado:** a sombra era a
  única medida da distribuição real dos turnos da Selene. A bancada compara as
  duas configurações pela **nota da rubrica de fidelidade**, que é a mesma nos
  dois lados, mais o custo do ledger e a latência; `best_of_risk` só existe na
  configuração ligada, porque é o risco que o juiz do Best-of-3 atribui e sem
  ele não há julgamento nenhum — o baseline tem nota, não tem risco. A
  comparação com o mundo real fica para a primeira semana com a chave ligada,
  olhando `best_of_turns_total` e `best_of_risk` no painel. Se esses dois
  números desmentirem a bancada, a sombra volta como decisão nova.
- **D11. Duas latências, e só uma é inegociável.** Fechada em 14/12, por decisão
  do mantenedor: "existem duas latências — até o Thinking e do Thinking ao
  resultado". O `typing` do canal é o Thinking, e é ele que diz à pessoa que algo
  está acontecendo; por isso o primeiro segmento é **inegociável** (p95 até 1 s,
  da mensagem que entra ao indicador que sai) e o segundo é flexível — medido e
  publicado, sem portão próprio, porque a pessoa já sabe que está sendo
  atendida. O critério da E4-03 **não muda**: p95 do total com até 3 s a mais que
  a resposta única, e fallback abaixo de 5%. Medir só o total esconderia a espera
  que o Thinking existe para eliminar. O indicador do Telegram **expira**
  (~5 s) e o turno pode durar bem mais: o sinal tem que ser reaceso enquanto o
  turno roda, senão o segmento 1 fica dentro do limite e a pessoa volta a ficar
  sem sinal no meio da espera. Reacender é parte da fiação da E4-03, não um
  detalhe do adaptador. Quem mede não é o roteador em volta da chamada de envio
  (isso mediria "o adaptador aceitou", não "o indicador saiu"), e sim o
  adaptador, no ponto em que ele fala com o canal; por isso o instante da
  chegada viaja no próprio `ChannelReply`, do roteador ao adaptador. O topo
  desta medição é o primeiro segmento; o segundo é informativo.

## 4. Épicos e histórias

### E1 · A porta do decisor · [#189](https://github.com/manelsen/supernova/issues/189)

Uma porta única, com o formato que a memória já usa, para julgar um conteúdo
com perguntas fechadas e devolver probabilidades e o custo da chamada.

- Extrair de `memory/decision.gleam` o que é comum (transporte, URL, erros,
  `noul`/`choice`, leitura da resposta) para um módulo do decisor; a memória
  passa a usá-lo sem mudar de comportamento.
- O decisor de fidelidade usa a mesma porta, com as cinco perguntas e os pesos
  da seção 5.

**Aceite:** testes da memória continuam verdes sem alteração de expectativa;
teste novo da porta contra transporte falso (200, 429, resposta ilegível,
timeout); teste de que a frase de defesa vai em toda pergunta.

**História E1-01:** extrair a porta. Commit:
`refactor(decisor): uma porta para as perguntas fechadas`
**História E1-02:** as perguntas de fidelidade com a frase de defesa. Commit:
`feat(decisor): as cinco perguntas de fidelidade (PRD BO3, E1-02)`

O PR da E1 cria `src/supernova/decision/`: `docs/architecture/` e a tabela de
diretórios do `AGENTS.md` ganham a linha na mesma PR (AGENTS.md, *Workflow*).

### E2 · O risco e a escolha · [#190](https://github.com/manelsen/supernova/issues/190)

Função pura: probabilidades por pergunta, pesos, risco de cada candidato,
vencedor, e desempate quando a margem é pequena (D8).

**Aceite:** teste com três candidatos de riscos distintos (vence o menor);
teste de margem logo abaixo de `0,15` (desempata) e de margem exatamente
`0,15` ou acima (não desempata, D8); teste do desempate simétrico com
transporte falso que responde invertido em cada ordem, provando que o viés de
posição se anula; teste de que empate após a média cai num critério
determinístico (o primeiro candidato).

**História E2-01:** o risco. Commit: `feat(best_of): o risco de cada candidato`
**História E2-02:** a escolha e o desempate. Commit:
`feat(best_of): a escolha do candidato de menor risco`

O PR da E2 cria `src/supernova/best_of/`: `docs/architecture/` e a tabela do
`AGENTS.md` ganham a linha na mesma PR.

### E3 · O turno com três candidatos · [#191](https://github.com/manelsen/supernova/issues/191)

No `core/executor`, atrás de `best_of.enabled`: três gerações em paralelo com
o mesmo prompt, julgamento, e apenas as ferramentas do vencedor executadas.

- As três gerações saem com o mesmo prefixo, para o cache de prompt
  ([PRD-T](PRD-T-cache-de-prompt.md)) continuar valendo.
- Falha, timeout ou recusa de um candidato não derruba o turno: dois
  candidatos ainda competem; um só vira o turno de hoje.
- O uso de cada candidato entra no ledger (D5), e o turno registra qual foi o
  vencedor e por quê.
- A falha do decisor principal passa o julgamento ao reserva; se o reserva
  também falhar, o turno termina em erro explícito e nenhum candidato é
  entregue (D9).

**Aceite:** teste com provedor falso devolvendo três respostas e um decisor
falso escolhendo a segunda: o texto entregue é o da segunda, e apenas as
ferramentas dela executam; teste em que duas candidatas pedem ferramentas
diferentes e só as do vencedor rodam; teste em que um candidato falha e a
escolha acontece entre os dois restantes; teste em que os três falham e o
turno devolve erro; teste em que o decisor principal falha em uma das
três chamadas, o reserva refaz as três e a métrica diz `principal`; teste em que os dois decisores falham e o turno
termina em erro explícito, sem entregar candidato; teste de que cada geração e
cada decisão — principal ou reserva — foi admitida e cobrada no ledger.

**História E3-01:** as três gerações em paralelo. Commit:
`feat(best_of): três gerações em paralelo (PRD BO3, E3-01)`
**História E3-02:** o julgamento e a escolha no turno. Commit:
`feat(best_of): o turno usa o candidato de menor risco`
**História E3-03:** só as ferramentas do vencedor. Commit:
`feat(best_of): só o vencedor dispara ferramentas`

### E4 · A medida antes de ligar · [#192](https://github.com/manelsen/supernova/issues/192)

O aceite desta E4 é a bancada mais os passos 2 e 3 da seção 2.3 (o passo 1, a
sombra, saiu de pauta pela D10):

1. **A bancada**, em duas configurações: DeepSeek sozinho e DeepSeek
   Best-of-3, com juiz de outro fornecedor, num cenário de harness com a
   rubrica de fidelidade. O relatório `docs/relatorios/PRD-best-of-3.md` traz,
   nas duas configurações, a nota da rubrica, o custo por turno (medido pelo
   ledger) e a latência; na configuração ligada traz também o risco médio e o
   que aconteceu em cada turno (`best_of_turns_total`).
2. **O tempo no canal**, em dois segmentos (D11): da mensagem da pessoa ao
   indicador de digitação — inegociável, p95 até 1 s — e do indicador à primeira
   resposta útil, medido e relatado. O total mantém o critério: até 3 s a mais no
   p95 e menos de 5% de fallback.
3. **Só-o-vencedor-age**: o cenário simulado em que só as ferramentas do
   vencedor rodam (D4).

Só depois disto o mantenedor decide ligar (D6).

**Aceite:** o cenário carrega, a rubrica tem calibração e o relatório tem, nas
duas configurações, a nota da rubrica e o custo medido pelo ledger — a nota é o
que permite comparar, porque é a única medida que existe dos dois lados; o tempo
no canal
sai com as três medidas (p95 do indicador até 1 s, p95 do total até 3 s a mais, e
fallback abaixo de 5%); e o cenário de ferramentas prova que só o vencedor age.

**História E4-01:** o cenário e a rubrica. Commit:
`feat(harness): o cenário de fidelidade do Best-of-3`
**História E4-02:** a medida e o relatório. Commit:
`docs(relatorios): o Best-of-3 no DeepSeek, medido`
**História E4-03:** o tempo no canal. Commit:
`feat(best_of): o tempo no canal`
**História E4-04:** só o vencedor age, no cenário simulado. Commit:
`feat(best_of): só o vencedor age, provado no simulado`

## 5. O risco

Probabilidades `0..1` por pergunta, e a soma ponderada que já foi calibrada
contra o Opus:

```
risco = 4,0 · p(ação falsa)
      + 3,0 · p(fato inventado)
      + 2,5 · p(detalhe trocado)
      + 2,0 · p(mecânica inventada)
      + 1,0 · p(tamanho ou tom ruins)
```

As perguntas são escritas **em inglês**: na calibração contra o Opus,
instruções em inglês deram 85,7% de precisão contra 61,5% em português, e
menos viés de posição (0,076 contra 0,103).

## 6. Fora do escopo

- `N > 3`: o ganho de `N = 5` sobre `N = 3` foi de 0,048 de risco, e o custo
  cresce linear.
- Trocar o gerador: o gerador é o DeepSeek, já em uso.
- O ajuste de prompt como caminho para fidelidade: medido em 300 turnos, sem
  ganho líquido.
- Avaliar a resposta por um modelo do mesmo fornecedor do gerador: é o
  caminho da Lei de Goodhart.
- Aplicar Best-of-3 na memória: lá o decisor já é usado para outra pergunta.
- Consolidar as três chamadas de julgamento numa só: a D7 fechou o assunto, e a
  economia é de ~US$ 0,0015 por turno.
