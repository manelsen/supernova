//// An agenda turn, as the conversation keeps it and as it is counted.
////
//// The conversation stores what was said, and the tool calls of the turn
//// between the message and the reply. An agenda turn that called no tool
//// left only its reply, and a reply that tells of opening a file reads, on
//// the next nights, exactly like one that did: the model then learns from
//// its own history to tell instead of doing. On 06/12/2026 Selene had told
//// for eleven nights of notebook entries she never wrote. The kernel's note
//// below keeps that difference in the history; the person never sees it.

import gleam/string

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
