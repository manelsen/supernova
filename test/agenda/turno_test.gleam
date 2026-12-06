//// An agenda turn that used no tool says so in the conversation, so the
//// model does not learn, from its own history, to tell what it never did
//// (06/12/2026: eleven nights of a notebook written in replies only).

import gleam/string
import gleeunit/should
import supernova/agenda/turno

pub fn an_agenda_turn_without_tools_is_marked_in_history_test() {
  turno.resposta_para_historico("agenda:2:1796623200000", False, "Fui ver.")
  |> should.equal("Fui ver.\n\n" <> turno.nota_sem_ferramenta)
}

pub fn an_agenda_turn_with_tools_is_kept_as_is_test() {
  turno.resposta_para_historico("agenda:2:1796623200000", True, "Fui ver.")
  |> should.equal("Fui ver.")
}

pub fn a_person_turn_is_kept_as_is_test() {
  turno.resposta_para_historico("1234", False, "Oi, Void.")
  |> should.equal("Oi, Void.")
}

pub fn the_note_says_nothing_was_done_test() {
  string.contains(turno.nota_sem_ferramenta, "nenhuma ferramenta")
  |> should.be_true
}
