import exception
import gleam/dict
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/agenda/runtime
import supernova/core/capability_manifest/types as cap_types
import supernova/core/session/history_store
import supernova/core/syscall/actor
import supernova/memory/skills
import supernova/self/tasks
import test_budget
import test_workspace

fn say(dir: String, data: String) {
  let assert Some(command) = skills.parse("/habilidade " <> data)
  skills.reply(dir, "sim:ana", 42, command)
}

pub fn the_current_version_is_the_only_one_the_agent_can_read_test() {
  use dir <- test_workspace.with_isolated_workspace("skill-library")
  use <- exception.defer(runtime.clear)
  runtime.configure(runtime.Context(dir, 0, fn() { 42 }))
  skills.offered("sim:ana", True) |> should.equal([])
  say(dir, "ensinar revisao revisar o relatório")
  |> string.contains("v1")
  |> should.be_true()
  say(dir, "revisar revisao 1 conferir a planilha")
  |> string.contains("v2")
  |> should.be_true()
  skills.offered("sim:bob", True) |> should.equal([])
  skills.offered("sim:ana", False) |> should.equal([])
  let assert [tool] = skills.offered("sim:ana", True)
  tool.name |> should.equal("habilidade")
  tool.description |> string.contains("revisao v2") |> should.be_true()
  tool.description |> string.contains("planilha") |> should.be_false()
  tasks.may_run_in_background("habilidade") |> should.be_false()
  let manifests =
    dict.from_list([
      #("member", cap_types.CapabilityManifest(["habilidade"], [])),
    ])
  let assert Ok(gateway) =
    actor.start_with_capabilities(
      None,
      Some(test_budget.unlimited()),
      None,
      manifests,
      fn(_, _) { Error("must use identity") },
    )
  let read = fn(person, args) {
    actor.invoke_tool(gateway, person, "member", "habilidade", args)
  }
  let args = "{\"nome\":\"revisao\",\"principal\":\"sim:ana\"}"
  let assert Ok(text) = read("sim:ana", args)
  text |> string.contains("planilha") |> should.be_true()
  text |> string.contains("relatório") |> should.be_false()
  read("sim:bob", args) |> should.be_error()
  read("sim:ana", "{\"nome\":\"revisao\",\"acao\":\"apagar\"}")
  |> should.be_error()
  read("sim:ana", "{\"nome\":\"revisao\",\"versao\":1}") |> should.be_error()
  read("sim:ana", "{}") |> should.be_error()
  say(dir, "apagar revisao 1") |> string.contains("v2") |> should.be_true()
  say(dir, "ver revisao 1") |> string.contains("relatório") |> should.be_true()
  say(dir, "apagar revisao 2") |> string.contains("Apaguei") |> should.be_true()
  say(dir, "ver revisao 1")
  |> string.contains("Não encontrei")
  |> should.be_true()
  read("sim:ana", args) |> should.be_error()
  runtime.clear()
  skills.offered("sim:ana", True) |> should.equal([])
  read("sim:ana", args) |> should.be_error()
  actor.stop(gateway)
}

pub fn malformed_commands_and_corrupt_state_never_replace_a_skill_test() {
  use dir <- test_workspace.with_isolated_workspace("skill-invalid")
  skills.parse("me ensina uma habilidade") |> should.equal(None)
  skills.parse("/habilidades") |> should.equal(None)
  list.each(
    [
      "ensinar ../x oi",
      "ensinar teste",
      "revisar teste 0 oi",
      "revisar teste 1 oi",
      "apagar teste",
      "ver nome abc",
      "nada",
      "ensinar longa " <> string.repeat("x", 2401),
    ],
    fn(cmd) { say(dir, cmd) |> string.contains("Guardei") |> should.be_false() },
  )
  say(dir, "ensinar rotina original")
  |> string.contains("v1")
  |> should.be_true()
  say(dir, "ensinar rotina novo") |> string.contains("v1") |> should.be_true()
  say(dir, "ver rotina") |> string.contains("original") |> should.be_true()
  let file = history_store.dir(dir, "sim:ana") <> "/habilidades.json"
  let assert Ok(_) = write_file(file, "{")
  say(dir, "ensinar outra nova")
  |> string.contains("Não consegui")
  |> should.be_true()
  read_file(file) |> should.equal(Ok("{"))
}

pub fn two_revisions_of_the_same_version_cannot_overwrite_each_other_test() {
  use dir <- test_workspace.with_isolated_workspace("skill-race")
  let _ = say(dir, "ensinar rodada passo antigo")
  let replies = process.new_subject()
  list.each(["nova A", "nova B"], fn(steps) {
    let _ =
      process.spawn_unlinked(fn() {
        process.send(replies, say(dir, "revisar rodada 1 " <> steps))
      })
    Nil
  })
  let assert Ok(one) = process.receive(replies, 4000)
  let assert Ok(two) = process.receive(replies, 4000)
  list.count([one, two], string.contains(_, "Guardei")) |> should.equal(1)
  say(dir, "ver rodada") |> string.contains("v2") |> should.be_true()
  say(dir, "ver rodada 1")
  |> string.contains("passo antigo")
  |> should.be_true()
}

pub fn the_documented_examples_behave_as_written_test() {
  // Os exemplos de docs/operations/HABILIDADES.md, executados: se a doc
  // prometer algo que o código não faz, este teste cai.
  use dir <- test_workspace.with_isolated_workspace("skill-doc")
  say(
    dir,
    "ensinar fechamento 1. conferir as notas 2. somar por centro de custo",
  )
  |> string.contains("fechamento v1")
  |> should.be_true()
  // A numeração e o ponto final fazem parte dos passos, não do parser.
  say(dir, "ver fechamento")
  |> string.contains("2. somar por centro de custo")
  |> should.be_true()
  say(dir, "listar") |> string.contains("fechamento v1") |> should.be_true()
  // O nome é uma palavra: a segunda vira o começo dos passos.
  say(dir, "ensinar fechado do mês 1. conferir")
  |> string.contains("fechado v1")
  |> should.be_true()
  say(dir, "ver fechado")
  |> string.contains("do mês 1. conferir")
  |> should.be_true()
  // Ensinar de novo o mesmo nome não sobrescreve: a resposta aponta a
  // versão atual, e é o `revisar` que cria a seguinte.
  say(dir, "ensinar fechamento outra coisa")
  |> string.contains("A versão atual é fechamento v1")
  |> should.be_true()
  say(dir, "ver fechamento")
  |> string.contains("outra coisa")
  |> should.be_false()
  // Nome fora da gramática é recusado, em vez de virar outra coisa.
  list.each(["ensinar Fechamento oi", "ensinar fe_chamento! oi"], fn(cmd) {
    say(dir, cmd) |> string.contains("Guardei") |> should.be_false()
  })
  say(dir, "apagar fechamento 1")
  |> string.contains("Apaguei todas as versões de fechamento")
  |> should.be_true()
}

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, text: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)
