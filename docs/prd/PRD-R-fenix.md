[PRD]
# PRD R: Protocolo Fênix

> **Situação em 04/12/2026:** proposta. Desenho aprovado em conversa pelo
> mantenedor (jeito "A", formato de livro). O como está no
> [RFC R](../rfc/RFC-R-fenix.md).
>
> **Depende de:** nada. É pré-requisito de qualquer piloto longo.

> **Executor:** agente autônomo. Um épico por PR, na ordem, cada um
> fechando o seu issue. Um commit por história, com os quality gates
> verdes. **Não improvise decisões.**

## 1. Visão

Em 04/12/2026, às 22:14, o processo que busca as mensagens do Telegram
morreu. Ninguém o reergueu. A Selene tinha acabado de puxar assunto
sozinha e ficou surda por horas, enquanto o healthcheck dizia *healthy*.
Para quem está do outro lado, a agente parou de responder sem motivo.

Na BEAM, cair é normal; ficar caído é defeito. Todo processo que deveria
viver enquanto a Supernova vive passa a ter quem o reerga. Quem não
consegue se reerguer derruba quem o supervisiona, e assim por diante, até
o `main`: a VM encerra e o Docker a sobe de novo, limpa. **Let it crash
vale também para quem mandou let it crash.** Ninguém na árvore é isento.

## 2. Contexto (conferido em 04/12/2026)

- **36 pontos de `spawn` em `src/`; nenhum sob supervisor OTP.** As duas
  `static_supervisor` existentes (infraestrutura e grupo fechado, em
  `src/supernova.gleam`) só têm atores de infraestrutura.
- **Dez loops de vida longa soltos** (`spawn_unlinked`, ninguém os
  reinicia):
  1. polling do Telegram (`adapters/telegram_channel.gleam:172`), o que
     caiu;
  2. ponte do Discord (`adapters/discord_channel.gleam:411`): se morre, o
     gateway segue mandando para um subject morto e o `/health/ready`
     continua ok;
  3. conexão do Discord (`adapters/discord_gateway.gleam:886`): solta;
     morta de forma anormal, só se recupera quando o gateway nota o
     heartbeat perdido. Passa a ser ligada ao gateway, que a supervisiona;
  4. guardião do webhook (`channel/webhook_server.gleam:133`): se o
     listener do mist morre, o guardião não lê o EXIT e parece vivo;
  5. relógio da proativa (`proativa/relogio.gleam:192`);
  6. varredura da agenda (`agenda/sweeper.gleam:147`);
  7. relógio das aprovações (`aprovacao/servico.gleam:293`);
  8. varredura da reflexão (`self/reflection.gleam:169`);
  9. novas tentativas de esquecimento (`supernova.gleam:1197`);
  10. medidores do computador (`supernova.gleam:1169`).
- **Trabalhos curtos que somem em silêncio**, os mais graves:
  - entrega do resultado de uma tarefa (`self/tasks.gleam:613`): se cai,
    o par fica em `delivering` e o resultado nunca mais é entregue até o
    próximo boot;
  - nova tentativa de gravar consumo no ledger
    (`core/closed_group/runtime.gleam:928`): se cai, o consumo se perde
    sem `ledger_write_lost` e sem alerta, contra o *fail closed*.
- **O que já funciona:** depois do boot, `wait_for_shutdown` encerra a VM
  quando morre qualquer processo ligado ao `main`, e o compose tem
  `restart: unless-stopped`. A Fênix existe; só não alcança os soltos.
- **Healthcheck:** o compose usa `/health/live`, que sempre responde 200.
  No compose, *unhealthy* não reinicia nada; só a saída do processo.
- **A causa imediata de 04/12:** `get_updates` faz `actor.call` com 60 s;
  o timeout vira pânico dentro de `process.call` (`telegram.gleam:547`)
  em vez de `Error` para o backoff que o loop já tem. O HTTP desse pedido
  herda o `recv_timeout` global de 120 s (`supernova_hackney_ffi`), maior
  que a espera de 60 s.

## 3. Decisões (mantenedor, 04/12/2026)

- **D1. Jeito "A": a falha persistente sobe até o fim.** Cada loop tem
  supervisor. Se o supervisor estoura o limite de reinícios, ele morre, a
  morte chega ao `main`, a VM encerra e o Docker sobe tudo de novo. Nada
  fica no ar degradado.
- **D2. Formato de livro.** Os loops viram atores OTP com timer
  (`send_after`), não loops com `sleep`. Mais código para manter, menos
  peças móveis em execução, e o desenho da própria BEAM em ação.
- **D3. Sem vigia.** Travamento vira queda por timeout explícito em toda
  operação bloqueante. Não há processo vigia (quem vigiaria o vigia?).
- **D4. Erro previsível não é queda.** Timeout de rede, 5xx, limite de
  taxa: viram `Error` e entram em backoff. Só o imprevisto derruba.
- **D5. A queda deixa recado.** Quem derruba a árvore grava o motivo em
  disco antes de morrer. No boot seguinte, os admins recebem o recado.
- **D6. Processo: PRD, RFC, um issue por épico, uma PR por épico.**
- **D7. (aberta) Token revogado é queda ou backoff?** Erros passageiros
  (rede, timeout, 5xx, 429) são backoff (D4). Erros que não passam sozinhos
  (401, token inválido, bot apagado) podem: (a) derrubar o polling, levando
  à Fênix e ao recado, com sobe-e-cai até alguém trocar o token; ou (b)
  ficar em backoff longo, com um aviso aos admins por outro canal. A
  proposta é (a), coerente com D1. O cenário do token na seção 4 supõe (a).

## 4. O que o mantenedor vive

- O Telegram tem um soluço de rede às 22:14. O `getUpdates` devolve erro,
  o loop espera 1 s e tenta de novo. Nada cai. Nada a notar.
- O processo de polling cai por um bug. O supervisor o reergue em
  milissegundos, com o mesmo offset. A Selene responde a próxima
  mensagem normalmente. O log tem o crash report.
- O token do bot foi revogado e o polling cai em sequência. Depois de 5
  quedas em 60 s, a Supernova encerra e o Docker a sobe. Quando ela
  volta, cada admin recebe no privado: "Voltei de uma queda às 22:15. O
  que caiu: polling do Telegram, 5 vezes em 60 s. Último motivo: ...".
  Se o canal do admin for o que está quebrado, o recado fica no log e no
  arquivo, e sai no próximo boot em que o canal funcionar.

## 5. Épicos e histórias

Cada épico é um issue e uma PR. Os números dos issues entram aqui quando
o PRD for aprovado.

### Épico R1: o Telegram não cai por timeout (issue: #?)

Correção pontual, pequena e urgente, antes da árvore.

- **R1-01.** `get_updates` não entra em pânico: o timeout da chamada ao
  poller vira `Error(TimeoutError)` e segue o backoff. O pedido HTTP de
  `getUpdates` tem timeout explícito maior que o `polling_timeout`, e a
  chamada ao poller, maior que o do HTTP.
- **R1-02.** As demais chamadas do `polling_loop` ao poller
  (`GetState`, `StartPolling`) também devolvem `Error` em vez de pânico.

### Épico R2: a árvore e o recado (issue: #?)

- **R2-01.** Subárvore `vida_longa` sob uma raiz ligada ao `main`, com
  limite de reinícios. Estourou, morre e leva o `main` (D1).
- **R2-02.** O recado da Fênix (D5): o motivo é gravado em
  `data/fenix/ultima.json` antes da morte, e um boot que o encontra avisa
  os admins e o arquiva.
- **R2-03.** Métrica `supervisor_restarts_total{filho}` e uma linha de log
  por reinício.

### Épico R3: os canais (issue: #?)

- **R3-01.** Polling do Telegram como ator supervisionado, com o poller,
  sem `spawn_unlinked` e sem `sleep`.
- **R3-02.** Ponte e conexão do Discord sob supervisão, com o
  subject da ponte reencontrado depois de um reinício.
- **R3-03.** Webhook: o listener do mist é filho direto da árvore; o
  guardião some.

### Épico R4: os relógios (issue: #?)

- **R4-01.** Relógio da proativa como ator com timer.
- **R4-02.** Varredura da agenda.
- **R4-03.** Relógio das aprovações.
- **R4-04.** Varredura da reflexão.
- **R4-05.** Novas tentativas de esquecimento e medidores do computador.

### Épico R5: os trabalhos curtos (issue: #?)

- **R5-01.** Entrega de tarefa monitorada: se cai, sai de `delivering` e
  volta para a fila, até 3 vezes; depois fica como não entregue e os
  admins são avisados.
- **R5-02.** Nova tentativa do ledger monitorada: se cai, conta como
  tentativa perdida e segue o caminho de `ledger_write_lost` e alerta.
- **R5-03.** Os demais disparos soltos do inventário (RFC, seção 6)
  recebem quem os monitore ou uma linha no RFC dizendo por que não
  precisam.

## 6. Invariantes (cada uma com teste)

- **R-I1.** Matar qualquer um dos dez processos de vida longa: ele volta,
  e volta funcionando (o teste confere uma volta completa depois).
- **R-I2.** Matar o mesmo filho além do limite: a subárvore morre, e a
  morte chega a quem a supervisiona. Nenhum nível engole a queda.
- **R-I3.** Nenhum processo de vida longa usa `process.sleep` nem
  `spawn_unlinked`. Um teste varre `src/` e falha se aparecer um novo
  `spawn_unlinked` fora de uma lista com justificativa.
- **R-I4.** Uma falha de rede no `getUpdates` não derruba nada e não
  conta como reinício.
- **R-I5.** Uma queda que leva o `main` deixa `fenix/ultima.json`, e o boot
  seguinte avisa os admins uma vez só.
- **R-I6.** Nenhum consumo de LLM se perde sem `ledger_write_lost`.

## 7. Riscos

- **Ciclo de reinícios.** Uma falha persistente (token inválido) vira
  sobe-e-cai a cada minuto. Aceito em D1: é visível, e o recado diz o
  motivo. O backoff de D4 evita que erros previsíveis cheguem a isso.
- **Estado perdido no reinício.** Um ator reiniciado começa do zero. O
  RFC diz, loop por loop, de onde vem o estado (offset do Telegram no
  poller, assinatura do Discord, `data_dir`).
- **Testes lentos ou frágeis.** Matar e esperar reinício não pode usar
  `sleep` fixo (regra do repositório): os testes usam monitor e
  sincronização explícita.

## 8. Fora do escopo

Supervisão das sessões e das mesas (já têm atores próprios com
`trap_exit`); trocar o healthcheck do compose por um que reinicie (com a
Fênix, a saída do processo já basta); alertas fora dos canais (e-mail,
pager).
