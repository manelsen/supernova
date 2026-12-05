[RFC]
# RFC R: Protocolo Fênix, o como

> **Situação em 04/12/2026:** proposta, junto com a
> [PRD R](../prd/PRD-R-fenix.md). O PRD diz o quê e o porquê; aqui está o
> desenho técnico que os épicos seguem.

## 1. Princípios

1. **Todo processo de vida longa tem supervisor.** Nenhum
   `spawn_unlinked` para loop de vida longa (PRD R-I3).
2. **Formato de livro.** Loop de vida longa é ator `gleam/otp/actor`
   iniciado por `supervision.worker`. Periodicidade é
   `process.send_after(self, intervalo, Tick)`, nunca `process.sleep`.
3. **Travar é cair.** Toda operação bloqueante dentro de um handler tem
   timeout explícito, e o timeout de quem espera é sempre maior que o de
   quem é esperado (seção 4).
4. **Erro previsível é valor.** Rede, 5xx, 429, timeout de HTTP: `Error`,
   tratado no próprio ator com backoff via `send_after`. Não conta como
   reinício. Erro que não passa sozinho (401, token inválido, bot
   apagado) não é previsível nesse sentido: o ator cai (PRD D7).
5. **Queda é queda.** O handler não envolve a volta inteira em
   `exception.rescue`. Isolamento só onde é regra de negócio: uma pessoa
   com dados ruins não pode impedir a varredura das outras, então o guard
   por pessoa (por item) continua. O guard da volta inteira sai.
6. **Quem fala com um ator reiniciável fala pelo nome.** O ator se registra
   com `actor.named(nome)`, e quem o usa guarda
   `process.named_subject(nome)`. Os `Name` são criados uma vez no boot,
   com `process.new_name`, e passados para baixo. Assim um reinício não
   invalida closures nem assinaturas guardadas em outros processos.
7. **Mandar para um nome nunca derruba quem manda.** Em `gleam_erlang`
   1.3, `process.send` para um nome sem dono entra em pânico. Na janela de
   reinício isso derrubaria quem está fora da árvore (sessões respondendo
   por `registry.send`) ou o gateway mandando para a ponte. Um módulo
   pequeno (`envio_nomeado`) confere o nome com `process.named` e devolve
   `Error(Indisponivel)`; quem chama trata como hoje trata canal fora do
   ar. Chamada síncrona segue a seção 4 (`receive` com timeout).

## 2. A árvore

```
main  (trap_exit desde antes de iniciar a árvore)
 └─ fenix            one_for_one, tolerância 0
     ├─ canais       one_for_one, tolerância 0
     │   ├─ telegram     rest_for_one, 5 em 60 s: [poller, polling]
     │   ├─ discord      rest_for_one, 5 em 60 s: [rest, gateway, ponte]
     │   └─ webhook      one_for_one, 5 em 60 s: [mist.supervised]
     └─ relogios     one_for_one, 5 em 60 s
         ├─ proativa
         ├─ agenda
         ├─ aprovacoes
         ├─ reflexao
         ├─ esquecimento
         └─ medidores
```

- **Só as folhas têm orçamento.** Com filhos permanentes, cada nível
  reinicia a subárvore esgotada com orçamento novo, e o orçamento se
  multiplica (5 × 5 × 5). Por isso `fenix` e `canais` têm tolerância 0: a
  primeira subárvore que estoura derruba tudo. O contrato do PRD vale ao
  pé da letra: 5 quedas do mesmo grupo em 60 s encerram a VM. (Decisão do
  autor, depois da revisão.)
- `fenix` é iniciado em `start_services` e fica ligado ao `main`. Hoje
  `supernova_signal_ffi:wait_for_shutdown` devolve só o átomo `exit`,
  descarta pid e motivo, e liga `trap_exit` só depois do boot. **Muda:**
  o `main` liga `trap_exit` antes de iniciar `fenix`, e
  `wait_for_shutdown` devolve `Sigterm | Saida(pid, motivo)`. Uma queda
  de `fenix` durante o boot também deixa recado. Depois do recado, segue
  como hoje: `shutdown(services)` e a VM encerra.
- Cada filho só entra na árvore nas mesmas condições de hoje (fora do
  harness, com LLM configurado, com fuso válido, com o canal ligado).
- **Webhook sem porta.** Hoje uma porta ocupada é aviso e o boot segue.
  Continua assim no boot: se a subárvore `webhook` não inicia, o
  `start_services` avisa e segue sem ela (ela não entra em `canais`).
  Depois do boot, uma queda que não consegue reabrir a porta estoura a
  subárvore e é Fênix.
- `rest_for_one` nos canais: se o poller do Telegram reinicia, o polling
  reinicia depois dele; se o gateway do Discord reinicia, a ponte reinicia
  e assina de novo. O contrário não acontece.
- As duas `static_supervisor` atuais (infraestrutura e grupo fechado) e os
  atores já ligados ao `main` (sessões, mesas, MCP, inbox, tarefas, health)
  ficam como estão. Mudá-los está fora do escopo.
- **Onde montar os canais.** Hoje `registry.start_channels_with_handler`
  inicia os processos de cada canal. Passa a devolver, por canal, uma
  `ChildSpecification` e os handles nomeados; o `start_services` monta o
  `canais` com elas. O `ChannelRegistry` guarda `named_subject`s, então
  `registry.send`, `inject` e as closures de `stop` continuam valendo
  depois de reinícios. O executor decide a assinatura exata.

## 3. Os loops, um por um

| Loop | Estado e de onde vem depois de reiniciar | Observação |
|---|---|---|
| Telegram poller | nenhum que importe | já é ator; passa a ser filho e nomeado. Faz o HTTP com o offset que recebe, **não guarda offset** |
| Telegram polling | **o offset**, só avançado depois de despachar os updates; reinicia em 0 e o Telegram reentrega o que não foi confirmado | ator com mensagem `Poll`; ao fim de cada volta manda `Poll` a si mesmo, em erro usa `send_after(backoff)`. Uma resposta atrasada de um `getUpdates` que já deu timeout chega a um subject que ninguém lê e é descartada; como o offset não avançou, o próximo pedido traz os mesmos updates de novo. Nada se perde (decisão do autor, depois da revisão) |
| Discord REST, gateway | como hoje | viram filhos; o gateway já faz reconexão com backoff |
| Discord ponte | assinatura no gateway | `subject` nomeado; com `rest_for_one`, reinício do gateway refaz a assinatura |
| Discord conexão (`spawn_connection`) | do gateway | hoje é `spawn_unlinked` e só ela monitora o gateway; morta de forma anormal, não manda `ConnDown` e a recuperação depende do heartbeat perdido. **Muda:** o gateway a cria com link e trata o `EXIT` dela como `ConnDown` (reconecta com backoff). Não vira filho de supervisor: é dinâmica, uma por conexão, e o gateway é o supervisor dela. Entra no teste R-I1 pelo gateway |
| webhook | rotas num global separado, sobrevivem | `mist.supervised` no lugar do guardião com `sleep_forever` |
| proativa, agenda | `data_dir`, offset, `clock`, closures `decide`/`deliver` | closures montadas em `start_services` e capturadas pela função de start do filho, então o reinício as reaproveita |
| aprovações | `Context` já publicado em global | idem |
| reflexão, esquecimento, medidores | `data_dir`, `llm_config`, handle de sessões | idem |

Para testes, cada ator expõe o intervalo como parâmetro e aceita um `Tick`
enviado de fora. Nenhum teste espera um intervalo real.

## 4. Timeouts

- **A causa de 04/12.** O `getUpdates` não tinha timeout de recepção:
  o hackney 4.12 não lê timeouts do ambiente (`supernova_hackney_ffi:configure`
  nunca é chamado) e deixa `recv_timeout` em infinito. O `get_updates`
  esperava o poller só 60 s, com `actor.call`, e a espera estourou em pânico.
- **Regra.** Para cada chamada síncrona dentro dos atores da árvore:
  `timeout_do_chamador > timeout_do_chamado + margem`, com todo timeout do
  hackney passado explicitamente. No `getUpdates` (feito no R1, PR #133):
  - `recv_timeout = polling_timeout + 10 s`, `connect_timeout` e
    `checkout_timeout` de 10 s, num pool próprio
    (`supernova_telegram_poll`): o hackney guarda o `recv_timeout` na
    conexão do pool, e ele chegaria às outras chamadas;
  - a espera do loop é `4 × connect + recv + folga` (90 s): antes da
    resposta há quatro etapas limitadas pelo connect (regulação, checkout,
    conexão, TLS);
  - o timeout da espera vira `Error(TimeoutError)`. Em `gleam_otp` 1.x,
    `actor.call` e `process.call` entram em pânico no timeout; o código
    cria o subject de resposta, faz `process.send` e
    `process.receive(resposta, timeout)`, que devolve `Result`.
- **Chamadas ao LLM** feitas pelos relógios (proativa, reflexão) já têm
  timeout do cliente; o executor confere e registra o valor no código.
- **`shutdown` dos filhos.** O polling do Telegram pode estar dentro de um
  long poll; o `supervision.timeout` dele é o `recv_timeout`, ou `kill`,
  à escolha do executor, desde que a parada da Supernova não estoure o
  orçamento de parada atual.

## 4a. Parada ordenada

- **SIGTERM:** `shutdown/1` primeiro encerra `fenix` (`supervisor` com
  `shutdown` ordenado, filhos na ordem inversa), o que para a entrada dos
  canais; depois drena sessões, mesas e inbox como hoje. As closures de
  `stop` dos canais deixam de parar processos e não mandam nada para
  nomes (que já estão mortos).
- **Depois de uma Fênix:** a árvore já está morta. `shutdown/1` pula a
  parte dos canais e drena o resto. Nada no caminho de parada pode entrar
  em pânico por nome sem dono (princípio 7).

## 5. O recado da Fênix

- **Quem guarda o motivo.** Um handler do `logger` do Erlang
  (`supernova_fenix_logger.erl`), instalado no boot antes da árvore,
  recebe os relatórios de supervisor (`child_terminated`,
  `reached_max_restart_intensity`, `shutdown_error`) dos supervisores da
  árvore e guarda os últimos 20 numa tabela ETS pública. O mesmo handler
  incrementa `supervisor_restarts_total{filho}` (R2-03).
- **Quem escreve o arquivo.** O `main`, ao receber o `EXIT` de `fenix`
  com motivo diferente de `normal`, grava `data/fenix/ultima.json` antes
  de `shutdown(services)`: horário, filho que estourou, quantas quedas,
  e os últimos motivos (truncados, sem segredos: nada de URL com token,
  como já faz `describe_poll_error`). Se o `main` for morto antes de
  gravar, o arquivo não existe; o crash report fica no log, e isso é
  aceito.
- **Quem lê.** No boot, depois que os canais sobem e `set_alert_sender`
  está configurado: se `fenix/ultima.json` existe, cada admin
  (`access.admins`) recebe o recado em uma mensagem curta, e o arquivo vai
  para `fenix/arquivo/<horário>.json`. Se nenhum envio der certo, o
  arquivo fica e a tentativa se repete no próximo boot (R-I5: uma vez só
  quando der certo).

## 6. Os trabalhos curtos

Regra: quem dispara um trabalho curto ou o monitora, ou o liga a si
(`spawn` com link), ou justifica aqui por que a morte silenciosa é
aceitável.

| Ponto | Hoje | Fica |
|---|---|---|
| `self/tasks.gleam:613` entrega | solto; morte deixa o par em `delivering` | monitorado pelo registro; `Down` anormal tira de `delivering` e reagenda, até 3 tentativas; na terceira, marca como não entregue, loga e avisa os admins pelo `alert_sender` (R5-01; limite decidido pelo autor) |
| `closed_group/runtime.gleam:928` ledger | solto; morte perde o consumo | monitorado por quem dispara; morte conta como tentativa perdida e, na última, segue `ledger_write_lost` e alerta (R5-02) |
| `telegram_channel.gleam:419, 456` sair do grupo | solto | monitor ou `send_after` para um ator; o executor escolhe |
| `discord_channel.gleam:538` mídia | solto; mensagem some | morte vira log e a mensagem segue sem mídia, ou erro à pessoa |
| `channel_kit.gleam:276` nova tentativa | solto; mensagem fica no inbox até o boot | aceitável: o inbox durável é a rede; justificar |
| `memory/decision.gleam:449` | caller espera com timeout | ok; passar o motivo do crash em vez de `TimedOut` é melhoria, opcional |
| `llm/stream.gleam:368` | consumidor cai no fallback | ok; worker órfão continua, aceitável |
| `sondas/maos.gleam:120`, `syscall/actor.gleam:1044` vigias | se o vigia morre, sessão ou claim vazam | monitorar o vigia a partir do dono, ou ligar (`spawn`) |
| `channel_common_router.gleam:3696` histórico | solto | aceitável: perda de uma linha de histórico; justificar |
| `discord_channel.gleam:597, 658`, `registry.gleam:531`, `sim_adapter.gleam:380` | soltos, de boot ou de interação | aceitáveis; justificar |
| `core/tool_runner.gleam`, `channel_kit.gleam:563`, `self/tasks.gleam:570`, `channel_common_router.gleam:2426`, `recall.gleam:664` | já monitorados ou ligados | ficam |
| `stress/run.gleam` | ferramenta de teste | fora |

A lista justificada de R-I3 é uma constante no teste que varre `src/`, com
`arquivo:função` e o motivo em uma linha.

## 7. Testes

- Matar um filho: `process.monitor` no pid antigo, `process.kill`, esperar
  o `Down`, então esperar o novo pid aparecer pelo nome
  (`process.named`) com um laço de tentativas limitado e sem `sleep`
  fixo. Depois mandar um `Tick` e conferir o efeito da volta (R-I1).
- Estourar a tolerância: árvore de teste com tolerância baixa, matar o
  filho N+1 vezes, conferir que o supervisor morreu e que o processo de
  teste, ligado a ele com `trap_exit`, recebeu o `EXIT` (R-I2).
- R-I3: teste que lê `src/` e falha com `spawn_unlinked` fora da lista.
- R1: poller falso que demora mais que o timeout; o resultado é
  `Error(TimeoutError)` e o loop segue (R-I4). O relógio de teste
  (`supernova_mock_ffi:clock_set/1`) controla o backoff.
- Recado: grava `ultima.json`, sobe o boot de teste com um `alert_sender`
  falso, confere uma mensagem por admin e o arquivo movido; segundo boot
  não repete (R-I5).

## 8. O que fica com o executor

Nomes de módulos e de mensagens; se a árvore mora em
`src/supernova/fenix.gleam` ou em `core/`; a assinatura nova do
`registry`; `shutdown` por timeout ou `kill` no polling, dentro do
orçamento de parada; o texto do recado, curto e em português.
