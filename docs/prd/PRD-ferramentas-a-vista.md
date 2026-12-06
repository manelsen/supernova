# Ferramentas à vista: o quê e o porquê

> **Situação em 06/12/2026:** proposta. O como fica com o executor: este
> PRD não tem RFC, porque vai ser executado duas vezes, por dois agentes,
> para comparar um jeito ingênuo com o do Ponytail (seção 7).
>
> **Depende de:** nada.

> **Executor:** agente autônomo. Um épico, um PR, um commit por história,
> com os quality gates verdes e TDD como manda o `AGENTS.md`. **Não
> improvise decisões:** o que este PRD não decide, decida do jeito mais
> simples e registre no corpo do PR.

## 1. Visão

Quando a agente trabalha com ferramentas, a pessoa só vê "Thinking..." até
a resposta chegar. Um turno com o computador pode levar um minuto, e nesse
minuto não há sinal de que algo acontece, nem do quê. Em 06/12 a Selene
passou onze noites dizendo ter gravado um caderno sem chamar ferramenta
nenhuma; se cada chamada aparecesse no chat, a ausência delas também
apareceria.

O Pincer resolveu isso em março: uma única mensagem por turno, editada no
lugar, lista as chamadas de ferramenta enquanto elas acontecem, e fica no
chat como registro quando o turno acaba. A Supernova passa a fazer igual
no Telegram.

## 2. Contexto (conferido em 06/12/2026)

**Hoje, na Supernova.** O turno com contexto do grupo fechado manda o
placeholder "Thinking..." (`adapters/telegram_channel.gleam`,
`stream_telegram_reply`) e, no fim, edita essa mensagem com a resposta
final. As chamadas de ferramenta do turno são coletadas em `ToolRound`
(`adapters/channel_common_router.gleam`, `run_executor_for_context`), mas
só para o histórico: nada chega ao canal enquanto o turno roda. O canal
recebe do núcleo `port.ChannelStreamEvent` (`StreamUpdate`,
`StreamComplete`, `StreamFailure`).

**No Pincer** (`/home/micelio/git/Pincer`, para consulta):

- `Pincer.Core.Executor.ToolCall.describe/1`
  (`lib/pincer/core/executor/tool_call.ex:80-137`): a descrição de cada
  chamada;
- `Pincer.Channels.Telegram.Session.render_tool_window/2`
  (`packages/pincer_telegram/lib/pincer/channels/telegram/session.ex:292-312`):
  a janela;
- `Pincer.Core.StatusMessagePolicy.next_action/2` e
  `Pincer.Core.StatusDelivery.deliver/3`: enviar, editar ou não fazer nada;
- commits `38ae385`, `477feee` e `4a5205a`.

A seção 4 é a referência: onde ela e o código do Pincer divergirem, vale
este PRD.

## 3. Metas

1. A pessoa vê, no Telegram, cada chamada de ferramenta do turno, na hora
   em que acontece, numa única mensagem editada no lugar.
2. Quando o turno acaba, essa mensagem fica como registro e a resposta vem
   em mensagem própria.
3. Turno sem ferramenta continua exatamente como hoje.

## 4. Comportamento

### 4.1 A descrição de uma chamada

Uma linha por chamada: o nome da ferramenta e, quando houver, uma prévia do
argumento principal.

| Ferramenta e argumentos | Linha |
|---|---|
| `computador` com `command` | `computador: <command, até 70>` |
| `computador` com `action` e `path` (ou, sem `path`, `url`) | `computador <action>: <path ou url, até 60>` |
| `computador` com `action` só | `computador: <action>` |
| `safe_shell` com `command` | `safe_shell: <command, até 70>` |
| `file_system` com `action` e `path` | `file_system <action>: <path, até 60>` |
| `file_system` com `action` só | `file_system: <action>` |
| sem argumentos (ou objeto vazio) | `<nome>` |
| qualquer outra | `<nome>: <primeiro valor de texto ou número dos argumentos, até 60>` |
| argumentos que não são JSON válido | `<nome>` |

- **Corte:** `command` até 70 grafemas; `path`, `url` e o primeiro valor
  genérico até 60. Conta-se por grafema, e `…` vai no fim só quando cortou
  (o `…` não entra na conta). Quebras de linha dentro da prévia viram
  espaço antes do corte.
- **Nunca mostrar** o valor de um campo sensível. O nome do campo, em
  minúsculas, é partido em `_`, `-` e `.`; ele é sensível se alguma parte
  for `senha`, `password`, `token`, `secret`, `segredo`, `credencial`,
  `credential`, `key`, `apikey` ou `chave`. Assim `api_key` e `token` são
  sensíveis, e `keyboard` ou `monkey` não. (O `key` do `computador`, a
  tecla, também fica de fora: é um custo aceito.) Se o campo sensível for
  o "primeiro valor", pule para o próximo; se não sobrar nenhum, só o
  nome.
- O texto da prévia é escapado para o modo de formatação em que a mensagem
  vai (HTML no Telegram): um `<` num comando não pode quebrar a mensagem
  nem virar tag.

### 4.2 A janela

O placeholder "Thinking..." vira a janela na primeira rodada de
ferramentas do turno:

```
Aguarde…
┃ ⚙️ computador: ls -la ~/trabalho ×3
┃ → web_fetch: https://exemplo.org
```

- A janela guarda as **8 últimas chamadas** do turno, na ordem em que
  aconteceram (contadas antes de agrupar).
- **Chamadas seguidas com a mesma linha** viram uma só, com ` ×N`.
- A primeira linha leva `⚙️ `; as seguintes, `→ `.
- Em HTML: `Aguarde…\n<blockquote>…</blockquote>`, uma linha por entrada.
- **Rodada com mais de uma chamada** (execução paralela): acima da lista, a
  nota `⚡ Orquestração Paralela: Executando N tarefas simultâneas
  (<nomes separados por vírgula>).` e uma linha `─────────────────────`. A
  nota é a da rodada mais recente com mais de uma chamada, mesmo que as
  chamadas dela já tenham saído da janela das 8. `N` é o número de chamadas
  daquela rodada; os nomes são os das ferramentas (só o nome, sem prévia),
  na ordem das chamadas, sem repetir.

### 4.3 Entrega

- A cada rodada de ferramentas, a janela é editada no lugar.
- **Texto igual ao último enviado:** não edita.
- **"message is not modified"** do Telegram conta como sucesso.
- **Edição que falha** por outro motivo: manda uma mensagem nova com a
  janela, e as edições seguintes vão para ela.
- **Texto longo demais:** nunca acontece com 8 linhas cortadas, mas, se o
  Telegram recusar por tamanho, corte a janela e tente de novo uma vez.
- Uma falha da janela **nunca** derruba o turno nem impede a resposta
  final.

### 4.4 Fim do turno

- **Turno com ferramentas:** a janela fica como está, congelada no chat. A
  resposta final vai numa **mensagem nova**, abaixo dela. A notificação ao
  celular vem da resposta, não das edições.
- **Turno sem ferramentas:** igual a hoje ("Thinking..." editado com a
  resposta).
- **Turno que falha depois de usar ferramentas:** a janela fica intacta,
  e o erro vai numa **mensagem nova**, com o mesmo texto de hoje. A janela
  nunca é editada com o erro.
- Vale para todo turno com contexto do grupo fechado: mensagem da pessoa,
  agenda, proativa.

### 4.5 Outros canais

O núcleo não sabe de Telegram: o que ele entrega ao canal é a sequência de
chamadas do turno (ou as linhas já descritas), por um evento do
`port.ChannelStreamEvent` ou equivalente. A janela, o HTML e as edições são
do adaptador do Telegram. Discord, WhatsApp e os demais ignoram o evento
novo e continuam como hoje.

## 5. Fora do escopo

- Mostrar **resultados** de ferramentas (o Pincer também não mostra).
- Limitar a frequência de edições (o Pincer não limita; a regra de "texto
  igual não edita" basta por ora).
- Configurar por pessoa ou comando (`/verbose`).
- Painel de subagentes e tarefas em segundo plano.
- Outros canais.

## 6. Épico

### E1: A janela de ferramentas no Telegram (#ISSUE)

| História | Entrega | Aceite |
|---|---|---|
| E1-01 | A descrição de uma chamada (4.1), pura | Testes de cada linha da tabela; do corte em 70 e em 60 com `…` por grafema (inclusive com acento e emoji), e de um texto com exatamente o limite, que não leva `…`; de quebra de linha virando espaço; dos campos sensíveis pulados (`api_key` sim, `keyboard` não) e dos argumentos inválidos. |
| E1-02 | A janela (4.2), pura | Testes: 1 chamada; agrupamento `×N` só de seguidas iguais; janela das 8 últimas; nota de rodada paralela; escape de HTML. |
| E1-03 | O núcleo avisa o canal a cada rodada, e o Telegram entrega (4.3, 4.4, 4.5) | Teste de ponta a ponta com `test/telegram_fake.gleam` e o provedor mock: turno com ferramentas faz `sendMessage` ("Thinking..."), `editMessageText` com a janela, e a resposta final num `sendMessage`/`sendRichMessage` **novo**; turno sem ferramentas faz o mesmo que hoje; edição que falha manda janela nova; janela igual não edita; falha da janela não impede a resposta; turno que falha depois de usar ferramentas manda o erro numa mensagem nova e não edita a janela. Os testes existentes do Telegram continuam passando. |

Commit de cada história com a execução que falhou, como manda o
`AGENTS.md`. O PR fecha o issue do E1.

## 7. Execução dupla (benchmark do mantenedor)

O E1 vai ser executado duas vezes, a partir do mesmo commit, por dois
agentes com o mesmo modelo e a mesma instrução: um do jeito de sempre, o
outro com as regras do [Ponytail](https://ponytail.dev) (escrever o mínimo
que funciona). As regras do `AGENTS.md` (TDD, testes, gates) valem para os
dois e têm precedência. Mede-se: linhas de produção e de teste, tokens,
ferramentas, tempo, gates, e uma revisão cega dos dois PRs contra a seção
6. Só um dos dois entra na `master`.
