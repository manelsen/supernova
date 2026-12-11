//// The Fênix tree (PRD Fênix, E2-01 and E2-03): a child that falls comes
//// back, a child that falls past the limit takes the whole tree and the
//// death reaches whoever is linked to it (I2), and each fall is kept and
//// counted.

import exception
import gleam/dict
import gleam/erlang/atom
import gleam/erlang/process.{type Pid, type Subject}
import gleam/list
import gleam/otp/actor
import gleam/otp/static_supervisor
import gleam/otp/supervision
import gleam/string
import gleeunit/should
import supernova/casca/fenix.{Queda, Saida, Sigterm, Tolerancia}

/// A child that tells the test its pid every time it starts.
fn filho(started: Subject(#(String, Pid)), nome: String) -> fenix.No {
  fenix.folha(
    nome,
    supervision.worker(fn() {
      actor.new_with_initialiser(1000, fn(_subject) {
        process.send(started, #(nome, process.self()))
        Ok(actor.initialised(Nil))
      })
      |> actor.on_message(fn(state, _message: Nil) { actor.continue(state) })
      |> actor.start
    }),
  )
}

fn nasceu(started: Subject(#(String, Pid)), nome: String) -> Pid {
  let assert Ok(#(quem, pid)) = process.receive(started, 2000)
  quem |> should.equal(nome)
  pid
}

/// Kill a process and wait until it is gone.
fn matar(pid: Pid) -> Nil {
  let monitor = process.monitor(pid)
  process.kill(pid)
  let assert Ok(_) =
    process.new_selector()
    |> process.select_specific_monitor(monitor, fn(down) { down })
    |> process.selector_receive(2000)
  Nil
}

/// Run a test that receives the exits of the processes linked to it.
fn com_trap_exit(test_body: fn() -> Nil) -> Nil {
  process.trap_exits(True)
  use <- exception.defer(fn() {
    process.trap_exits(False)
    esvaziar_exits()
  })
  test_body()
}

fn esvaziar_exits() -> Nil {
  case proxima_saida(0) {
    Ok(_) -> esvaziar_exits()
    Error(Nil) -> Nil
  }
}

fn proxima_saida(within: Int) -> Result(process.ExitMessage, Nil) {
  process.new_selector()
  |> process.select_trapped_exits(fn(exit) { exit })
  |> process.selector_receive(within)
}

pub fn a_child_that_falls_comes_back_and_the_fall_is_kept_test() {
  use <- com_trap_exit
  let started = process.new_subject()
  let caiu = process.new_subject()
  fenix.limpar()
  fenix.preparar(fn(queda) { process.send(caiu, queda) })

  let assert Ok(arvore) =
    fenix.iniciar(fenix.arvore([], [filho(started, "tique")]))
  let primeiro = nasceu(started, "tique")

  matar(primeiro)
  let segundo = nasceu(started, "tique")

  { segundo != primeiro } |> should.be_true
  process.is_alive(fenix.pid(arvore)) |> should.be_true

  let assert Ok(Queda(_, supervisor, quem, contexto, motivo)) =
    process.receive(caiu, 2000)
  supervisor |> should.equal("relogios")
  quem |> should.equal("tique")
  contexto |> should.equal("child_terminated")
  motivo |> should.equal("killed")

  fenix.quedas()
  |> list.map(fn(queda) { #(queda.supervisor, queda.filho, queda.contexto) })
  |> should.equal([#("relogios", "tique", "child_terminated")])

  fenix.parar(arvore)
}

pub fn past_the_limit_the_tree_dies_and_takes_whoever_is_linked_test() {
  use <- com_trap_exit
  let started = process.new_subject()
  fenix.limpar()
  fenix.preparar(fn(_) { Nil })

  let assert Ok(arvore) =
    fenix.iniciar(
      fenix.arvore_com(Tolerancia(quedas: 1, segundos: 60), [], [
        filho(started, "tique"),
      ]),
    )

  matar(nasceu(started, "tique"))
  matar(nasceu(started, "tique"))

  let assert Ok(saida) = proxima_saida(5000)
  saida.pid |> should.equal(fenix.pid(arvore))
  process.is_alive(fenix.pid(arvore)) |> should.be_false

  // No level swallowed the fall: the leaf group gave up, and the root
  // reported the group as its own fallen child.
  let contadas =
    fenix.quedas()
    |> list.map(fn(queda) { #(queda.supervisor, queda.filho, queda.contexto) })
  list.contains(contadas, #("relogios", "tique", "shutdown")) |> should.be_true
  list.contains(contadas, #("fenix", "relogios", "child_terminated"))
  |> should.be_true
}

pub fn a_channel_group_restarts_the_children_after_the_fallen_one_test() {
  use <- com_trap_exit
  let started = process.new_subject()
  let caiu = process.new_subject()
  fenix.limpar()
  fenix.preparar(fn(queda) { process.send(caiu, queda) })

  let assert Ok(arvore) =
    fenix.iniciar(
      fenix.arvore(
        [
          fenix.grupo_de_canal("telegram", static_supervisor.RestForOne, [
            filho(started, "poller"),
            filho(started, "polling"),
          ]),
        ],
        [],
      ),
    )
  let poller = nasceu(started, "poller")
  let polling = nasceu(started, "polling")

  matar(poller)

  // rest_for_one: the poller comes back, and the polling after it.
  nasceu(started, "poller")
  let novo_polling = nasceu(started, "polling")
  { novo_polling != polling } |> should.be_true

  let assert Ok(queda) = process.receive(caiu, 2000)
  queda.supervisor |> should.equal("telegram")
  queda.filho |> should.equal("poller")

  fenix.parar(arvore)
}

pub fn stopping_the_tree_does_not_reach_the_caller_test() {
  use <- com_trap_exit
  let started = process.new_subject()
  fenix.limpar()
  fenix.preparar(fn(_) { Nil })
  let assert Ok(arvore) =
    fenix.iniciar(fenix.arvore([], [filho(started, "tique")]))
  let tique = nasceu(started, "tique")

  fenix.parar(arvore)

  process.is_alive(fenix.pid(arvore)) |> should.be_false
  process.is_alive(tique) |> should.be_false
  proxima_saida(0) |> should.equal(Error(Nil))
  fenix.quedas() |> should.equal([])
}

pub fn the_empty_tree_starts_test() {
  let assert Ok(arvore) = fenix.iniciar(fenix.arvore([], []))

  process.is_alive(fenix.pid(arvore)) |> should.be_true

  fenix.parar(arvore)
}

pub fn the_wait_says_who_left_and_why_test() {
  use <- exception.defer(restore_default)
  let installed = process.new_subject()
  let result = process.new_subject()
  let waiting =
    process.spawn_unlinked(fn() {
      process.send(
        result,
        fenix.esperar_parada(5000, fn() { process.send(installed, Nil) }),
      )
    })
  let assert Ok(Nil) = process.receive(installed, 2000)

  // A linked process that ends normally is not a reason to stop.
  process.send_exit(waiting)
  process.receive(result, 50) |> should.equal(Error(Nil))

  process.send_abnormal_exit(waiting, "boom")
  let assert Ok(Saida(pid, motivo)) = process.receive(result, 2000)
  pid |> should.equal(process.self())
  string.contains(motivo, "boom") |> should.be_true
}

pub fn the_wait_still_answers_sigterm_test() {
  use <- exception.defer(restore_default)
  let installed = process.new_subject()
  let result = process.new_subject()
  process.spawn_unlinked(fn() {
    process.send(
      result,
      fenix.esperar_parada(5000, fn() { process.send(installed, Nil) }),
    )
  })
  let assert Ok(Nil) = process.receive(installed, 2000)

  notify_sigterm()

  process.receive(result, 2000) |> should.equal(Ok(Sigterm))
}

pub fn a_reason_is_kept_without_credentials_test() {
  let motivo =
    fenix.motivo(#(
      "failed",
      "https://api.telegram.org/bot123456789:AAHfiqksKZ8WmR2zSjiQ7_v4TMAKdiHm9T0/getUpdates",
      "https://example.com/hook?token=abc123&x=1",
      "api_key=sk-live-123456",
    ))

  string.contains(motivo, "AAHfiqksKZ8WmR2zSjiQ7") |> should.be_false
  string.contains(motivo, "abc123") |> should.be_false
  string.contains(motivo, "sk-live-123456") |> should.be_false
  string.contains(motivo, "api.telegram.org") |> should.be_true
}

pub fn a_credential_printed_as_an_erlang_binary_is_taken_out_test() {
  let motivo =
    fenix.motivo(#(
      #(atom.create("token"), "abc123secret"),
      dict.from_list([#(atom.create("api_key"), "sk-live-123456")]),
      #("password", "hunter2hunter2"),
    ))

  string.contains(motivo, "abc123secret") |> should.be_false
  string.contains(motivo, "sk-live-123456") |> should.be_false
  string.contains(motivo, "hunter2hunter2") |> should.be_false
}

pub fn a_credential_at_the_cut_does_not_leave_a_piece_test() {
  // The token starts a few characters before the 300th: cutting first
  // would leave a piece too short to be recognized.
  let motivo =
    fenix.motivo(
      string.repeat("x", 270)
      <> " 123456789:AAHfiqksKZ8WmR2zSjiQ7_v4TMAKdiHm9T0 fim",
    )

  string.contains(motivo, "AAHfiq") |> should.be_false
  string.contains(motivo, "123456789:") |> should.be_false
}

pub fn a_long_reason_is_cut_short_test() {
  let motivo = fenix.motivo(string.repeat("x", 5000))

  { string.length(motivo) < 400 } |> should.be_true
}

@external(erlang, "supernova_signal_ffi", "notify_sigterm")
fn notify_sigterm() -> Nil

@external(erlang, "supernova_signal_ffi", "restore_default")
fn restore_default() -> Nil
