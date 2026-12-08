import exception
import gleam/erlang/process
import gleam/string
import gleeunit/should
import supernova/agenda/store
import supernova/agenda/sweeper
import supernova/channel/catalog
import supernova/core/agent_identity
import supernova/self/epoch
import supernova/self/incidents
import test_workspace

// 2026-11-21 12:00 in São Paulo (a Saturday).
const now = 1_795_273_200_000

const sp = -180

const owner = "telegram:924255495"

fn with_data_dir(body: fn(String) -> a) -> a {
  let dir = test_workspace.create_temp_dir("agenda-sweeper")
  use <- exception.defer(fn() { test_workspace.remove_dir_recursive(dir) })
  body(dir)
}

/// The wake message asks for the act, not for its account: with tools at
/// hand, the agent once replied for eleven nights that it had written a
/// file it never wrote.
pub fn wake_text_asks_to_act_through_the_tools_test() {
  use dir <- with_data_dir
  let assert Ok(entry) =
    store.add(dir, owner, "0 3 * * *", "Escrever no caderno", now, sp)
  let text = sweeper.wake_text(entry, sp)
  string.contains(text, "chame a ferramenta") |> should.be_true
  string.contains(text, "Não conte como feito o que não fez.")
  |> should.be_true
}

pub fn due_entry_becomes_a_private_message_test() {
  use dir <- with_data_dir
  let assert Ok(entry) =
    store.add(dir, owner, "0 5 * * *", "Monte o radar de IA", now, sp)
  let inbox = process.new_subject()
  sweeper.sweep(dir, sp, entry.next_run_at, catalog.get, process.send(inbox, _))
  |> should.equal(1)
  let assert Ok(message) = process.receive(inbox, 100)
  message.channel |> should.equal("telegram")
  message.channel_id |> should.equal("924255495")
  message.user_id |> should.equal("924255495")
  message.is_bot |> should.be_false
  string.contains(message.content, "Monte o radar de IA") |> should.be_true
  // Never read as a command.
  string.starts_with(message.content, "/") |> should.be_false
}

pub fn nothing_due_sends_nothing_test() {
  use dir <- with_data_dir
  let assert Ok(entry) = store.add(dir, owner, "0 5 * * *", "radar", now, sp)
  let inbox = process.new_subject()
  sweeper.sweep(dir, sp, entry.next_run_at - 1, catalog.get, process.send(
    inbox,
    _,
  ))
  |> should.equal(0)
  process.receive(inbox, 10) |> should.be_error
}

pub fn a_tick_runs_an_entry_once_test() {
  use dir <- with_data_dir
  let assert Ok(entry) = store.add(dir, owner, "0 5 * * *", "radar", now, sp)
  let inbox = process.new_subject()
  sweeper.sweep(dir, sp, entry.next_run_at, catalog.get, process.send(inbox, _))
  |> should.equal(1)
  sweeper.sweep(dir, sp, entry.next_run_at + 30_000, catalog.get, process.send(
    inbox,
    _,
  ))
  |> should.equal(0)
}

// /esquecer between taking an entry and handing it over: the rest is
// dropped, never run after the person asked to forget.
pub fn forget_during_a_sweep_drops_the_rest_test() {
  use dir <- with_data_dir
  let assert Ok(first) = store.add(dir, owner, "0 5 * * *", "um", now, sp)
  let assert Ok(_) = store.add(dir, owner, "0 5 * * *", "dois", now, sp)
  let inbox = process.new_subject()
  sweeper.sweep(dir, sp, first.next_run_at, catalog.get, fn(message) {
    let _ = epoch.bump(dir, owner)
    process.send(inbox, message)
  })
  |> should.equal(1)
  let assert Ok(_) = process.receive(inbox, 100)
  process.receive(inbox, 10) |> should.be_error
}

pub fn unreadable_forget_epoch_runs_nothing_test() {
  use dir <- with_data_dir
  let assert Ok(entry) = store.add(dir, owner, "0 5 * * *", "radar", now, sp)
  let assert Ok(_) =
    write_file(
      agent_identity.self_dir(dir, owner) <> "/forget_epoch",
      "ilegível",
    )
  let inbox = process.new_subject()
  sweeper.sweep(dir, sp, entry.next_run_at, catalog.get, process.send(inbox, _))
  |> should.equal(0)
  process.receive(inbox, 10) |> should.be_error
}

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

// A skipped occurrence is something the agent can explain when asked.
pub fn skipped_occurrence_becomes_an_incident_test() {
  use dir <- with_data_dir
  let assert Ok(entry) = store.add(dir, owner, "0 5 * * *", "radar", now, sp)
  let late = entry.next_run_at + 3 * 3_600_000
  sweeper.sweep(dir, sp, late, catalog.get, fn(_) { Nil }) |> should.equal(0)
  let assert [incident] = incidents.recent(dir, owner, late, 5)
  string.contains(incident.text, "22/11/2026 05:00") |> should.be_true
  string.contains(incident.text, "fora do ar") |> should.be_true
}
