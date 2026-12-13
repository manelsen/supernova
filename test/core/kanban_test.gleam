import exception
import gleam/dict
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/agenda/runtime
import supernova/core/capability_manifest/types as caps
import supernova/core/session/history_store
import supernova/core/syscall/actor
import supernova/self/kanban
import supernova/self/tasks
import test_budget
import test_workspace

fn run(dir, cmd) {
  kanban.run(dir, "sim:ana", 1_700_000_000_000, kanban.Person, cmd)
}

pub fn dependencies_cycles_and_reopening_test() {
  use dir <- test_workspace.with_isolated_workspace("kanban-deps")
  list.each(["A", "B", "C"], fn(title) {
    run(dir, "criar " <> title) |> should.be_ok()
  })
  run(dir, "depender 2 1") |> should.be_ok()
  run(dir, "depender 3 2") |> should.be_ok()
  list.each(
    [
      "depender 1 3",
      "depender 1 1",
      "depender 3 9",
      "depender 2 1",
      "concluir 3",
      "iniciar 2",
      "arquivar 1",
      "criar ",
      "iniciar 1 lixo",
      "apagar 1",
    ],
    fn(cmd) { run(dir, cmd) |> should.be_error() },
  )
  let assert Ok(first) = run(dir, "proxima")
  first |> string.contains("#1") |> should.be_true()
  run(dir, "concluir 1") |> should.be_ok()
  run(dir, "iniciar 2") |> should.be_ok()
  run(dir, "reabrir 1") |> should.be_error()
  run(dir, "pausar 2") |> should.be_ok()
  run(dir, "reabrir 1") |> should.be_ok()
  run(dir, "iniciar 2") |> should.be_error()
  run(dir, "liberar 2 1") |> should.be_ok()
  run(dir, "iniciar 2") |> should.be_ok()
  run(dir, "renomear 2 Enviar relatório") |> should.be_ok()
  run(dir, "comentar 2 já revisado") |> should.be_ok()
  let assert Ok(info) = run(dir, "ver 2")
  list.each(["Enviar relatório", "já revisado", "pessoa", "pausar"], fn(text) {
    info |> string.contains(text) |> should.be_true()
  })
  run(dir, "concluir 2") |> should.be_ok()
  run(dir, "arquivar 2") |> should.be_ok()
  let assert Ok(view) = run(dir, "listar")
  view |> string.contains("Enviar relatório") |> should.be_false()
  run(dir, "iniciar 3") |> should.be_ok()
  run(dir, "ver 2") |> should.be_ok()
}

pub fn claims_are_serialized_and_corrupt_state_is_preserved_test() {
  use dir <- test_workspace.with_isolated_workspace("kanban-race")
  let assert Ok(_) = run(dir, "criar Primeira")
  let responses = process.new_subject()
  list.each([1, 2], fn(_) {
    let _ =
      process.spawn_unlinked(fn() {
        process.send(responses, run(dir, "assumir"))
      })
    Nil
  })
  let assert Ok(one) = process.receive(responses, 4000)
  let assert Ok(two) = process.receive(responses, 4000)
  list.count([one, two], fn(r) {
    case r {
      Ok(_) -> True
      _ -> False
    }
  })
  |> should.equal(1)
  let file = history_store.dir(dir, "sim:ana") <> "/kanban.json"
  let assert Ok(_) = write_file(file, "{")
  run(dir, "criar Nova") |> should.be_error()
  read_file(file) |> should.equal(Ok("{"))
}

pub fn tool_runs_for_the_caller_only_and_requires_permission_test() {
  use dir <- test_workspace.with_isolated_workspace("kanban-tool")
  use <- exception.defer(runtime.clear)
  runtime.configure(runtime.Context(dir, 0, fn() { 1_700_000_000_000 }))
  kanban.offered(False) |> should.equal([])
  let assert [tool] = kanban.offered(True)
  tool.name |> should.equal("kanban")
  tasks.may_run_in_background("kanban") |> should.be_false()
  let manifests =
    dict.from_list([
      #("member", caps.CapabilityManifest(["kanban"], [])),
      #("limited", caps.CapabilityManifest([], ["kanban"])),
    ])
  let assert Ok(gw) =
    actor.start_with_capabilities(
      None,
      Some(test_budget.unlimited()),
      None,
      manifests,
      fn(_, _) { Error("wrong executor") },
    )
  let args = "{\"comando\":\"criar Segredo\",\"principal\":\"sim:beto\"}"
  actor.invoke_tool(gw, "sim:ana", "limited", "kanban", args)
  |> should.be_error()
  actor.invoke_tool(gw, "sim:ana", "member", "kanban", args) |> should.be_ok()
  let assert Ok(own) = run(dir, "ver 1")
  own |> string.contains("agente") |> should.be_true()
  let assert Ok(other) =
    actor.invoke_tool(
      gw,
      "sim:beto",
      "member",
      "kanban",
      "{\"comando\":\"listar\"}",
    )
  other |> string.contains("Segredo") |> should.be_false()
  runtime.clear()
  kanban.offered(True) |> should.equal([])
  actor.invoke_tool(gw, "sim:ana", "member", "kanban", args)
  |> should.be_error()
  actor.stop(gw)
}

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, text: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)

pub fn board_pages_and_archived_cards_are_reachable_test() {
  use dir <- test_workspace.with_isolated_workspace("kanban-pages")
  list.each(["A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K"], fn(title) {
    run(dir, "criar " <> title) |> should.be_ok()
  })
  let assert Ok(page) = run(dir, "listar")
  page |> string.contains("/kanban listar 10") |> should.be_true()
  let assert Ok(last) = run(dir, "listar 10")
  last |> string.contains("#11 K") |> should.be_true()
  run(dir, "concluir 1") |> should.be_ok()
  run(dir, "arquivar 1") |> should.be_ok()
  let assert Ok(archive) = run(dir, "arquivados")
  archive |> string.contains("#1 A") |> should.be_true()
  archive |> string.contains("#2 B") |> should.be_false()
  run(dir, "listar -1") |> should.be_error()
  run(dir, "criar título\noutra linha") |> should.be_error()
}

pub fn dispatch_respects_dependencies_failure_and_intervention_test() {
  use dir <- test_workspace.with_isolated_workspace("dispatch")
  let plan = fn(ids) { kanban.plan(dir, "sim:ana", 0, ids) }
  let now = fn() { 1_700_000_000_000 }
  let assert Ok(_) = run(dir, "criar resumo")
  let assert Ok(_) = run(dir, "criar traduzir")
  let assert Ok(_) = run(dir, "depender 1 2")
  plan("1") |> should.be_error()
  plan("2 2") |> should.be_error()
  let assert Ok(batch) = plan("1 2")
  let assert Ok(output) =
    kanban.dispatch(batch, now, fn(title, previous) {
      case title {
        "traduzir" -> Ok("tradução")
        "resumo" -> {
          previous |> string.contains("tradução") |> should.be_true()
          Error("indisponível")
        }
        _ -> panic
      }
    })
  output |> string.contains("tradução") |> should.be_true()
  run(dir, "proxima")
  |> should.be_ok()
  |> string.contains("#1")
  |> should.be_true()
  kanban.dispatch(batch, now, fn(_, _) { panic }) |> should.be_error()
  let assert Ok(batch) = plan("1")
  kanban.dispatch(batch, now, fn(_, _) {
    let assert Ok(_) = run(dir, "pausar 1")
    Ok("atrasado")
  })
  |> should.be_error()
  let assert Ok(batch) = plan("1")
  kanban.dispatch(batch, now, fn(_, _) { Ok("feito") }) |> should.be_ok()
  run(dir, "proxima") |> should.be_error()
}
