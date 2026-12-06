//// An agenda turn, as the conversation keeps it and as it is counted.
////
//// The conversation stores what was said, and the tool calls of the turn
//// between the message and the reply. An agenda turn that called no tool
//// left only its reply, and a reply that tells of opening a file reads, on
//// the next nights, exactly like one that did: the model then learns from
//// its own history to tell instead of doing. On 06/12/2026 Selene had told
//// for eleven nights of notebook entries she never wrote. The kernel's note
//// below keeps that difference in the history; the person never sees it.

import gleam/list
import gleam/string
import supernova/metrics/record

/// What the history keeps after the reply of an agenda turn that called no
/// tool.
pub const nota_sem_ferramenta =
  "[Nota do sistema: nenhuma ferramenta foi usada neste turno; nada foi aberto, lido ou gravado.]"

/// Whether the message is the agenda waking the agent (see
/// `sweeper.wake_message`).
pub fn e_da_agenda(message_id: String) -> Bool {
  string.starts_with(message_id, "agenda:")
}

/// The reply as the history keeps it: an agenda turn that called no tool
/// carries the kernel's note; any other turn is kept as it was said.
pub fn resposta_para_historico(
  message_id: String,
  usou_ferramenta: Bool,
  resposta: String,
) -> String {
  case e_da_agenda(message_id) && !usou_ferramenta {
    True -> resposta <> "\n\n" <> nota_sem_ferramenta
    False -> resposta
  }
}

/// What the wake message says after the task (see `sweeper.wake_text`).
pub const instrucao =
  "\nSua pessoa não escreveu agora. Faça o que foi pedido e escreva para ela. Para agir (abrir o computador, ler, gravar um arquivo), chame a ferramenta. Não conte como feito o que não fez."

/// Whether the task in a wake message names the computer or a path in its
/// home. Only the task counts: the instruction after it names the computer
/// for every entry.
pub fn pede_computador(content: String) -> Bool {
  let tarefa = case string.split_once(content, instrucao) {
    Ok(#(tarefa, _)) -> tarefa
    Error(Nil) -> content
  }
  let tarefa = string.lowercase(tarefa)
  string.contains(tarefa, "computador") || string.contains(tarefa, "~/")
}

/// Publish every agenda turn series at zero (see `record.declare`).
pub fn declare_metrics() -> Nil {
  list.each(["true", "false"], fn(asks) {
    list.each(["used", "none"], fn(tools) {
      record.declare("agenda_turns_total", labels(asks, tools))
    })
  })
}

/// Count an agenda turn by whether its task asks for the computer and
/// whether a tool was called. A person's message is not counted.
pub fn contar(
  message_id: String,
  content: String,
  usou_ferramenta: Bool,
) -> Nil {
  case e_da_agenda(message_id) {
    False -> Nil
    True ->
      record.count(
        "agenda_turns_total",
        labels(bool_label(pede_computador(content)), case usou_ferramenta {
          True -> "used"
          False -> "none"
        }),
      )
  }
}

fn labels(asks: String, tools: String) -> List(#(String, String)) {
  [#("asks_computer", asks), #("tools", tools)]
}

fn bool_label(value: Bool) -> String {
  case value {
    True -> "true"
    False -> "false"
  }
}
