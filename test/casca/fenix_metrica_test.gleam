//// Each restart in the Fênix tree is counted and said (PRD Fênix, E2-03).

import exception
import gleam/erlang/process.{type Pid, type Subject}
import gleam/option.{Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/string
import gleeunit/should
import supernova/casca/fenix.{Queda}
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global

fn with_metrics(body: fn(metrics_actor.Metrics) -> a) -> a {
  let previous = metrics_global.get_metrics()
  let assert Ok(metrics) = metrics_actor.start()
  use <- exception.defer(fn() {
    case previous {
      Some(previous) -> metrics_global.set_metrics(previous)
      option.None -> metrics_global.clear_metrics()
    }
  })
  metrics_global.set_metrics(metrics)
  body(metrics)
}

fn filho(started: Subject(Pid), nome: String) -> fenix.No {
  fenix.folha(
    nome,
    supervision.worker(fn() {
      actor.new_with_initialiser(1000, fn(_subject) {
        process.send(started, process.self())
        Ok(actor.initialised(Nil))
      })
      |> actor.on_message(fn(state, _message: Nil) { actor.continue(state) })
      |> actor.start
    }),
  )
}

fn matar(pid: Pid) -> Nil {
  let monitor = process.monitor(pid)
  process.kill(pid)
  let assert Ok(_) =
    process.new_selector()
    |> process.select_specific_monitor(monitor, fn(down) { down })
    |> process.selector_receive(2000)
  Nil
}

pub fn a_restart_is_counted_by_child_test() {
  use metrics <- with_metrics
  let started = process.new_subject()
  fenix.limpar()
  fenix.preparar(fenix.registrar_reinicio)
  let raiz =
    fenix.arvore([], [filho(started, "tique"), filho(started, "taque")])
  fenix.declarar_metricas(raiz)
  let assert Ok(arvore) = fenix.iniciar(raiz)
  let assert Ok(tique) = process.receive(started, 2000)
  let assert Ok(_taque) = process.receive(started, 2000)

  // Declared at zero, so the first restart is not lost to `increase`.
  let antes = metrics_actor.get_metrics(metrics)
  string.contains(antes, "supervisor_restarts_total{filho=\"tique\"} 0")
  |> should.be_true
  string.contains(antes, "supervisor_restarts_total{filho=\"taque\"} 0")
  |> should.be_true

  matar(tique)
  let assert Ok(_) = process.receive(started, 2000)

  let depois = metrics_actor.get_metrics(metrics)
  string.contains(depois, "supervisor_restarts_total{filho=\"tique\"} 1")
  |> should.be_true
  string.contains(depois, "supervisor_restarts_total{filho=\"taque\"} 0")
  |> should.be_true

  fenix.parar(arvore)
}

pub fn the_log_line_of_a_restart_test() {
  fenix.linha_de_reinicio(Queda(
    quando: 1,
    supervisor: "telegram",
    filho: "polling",
    contexto: "child_terminated",
    motivo: "killed",
  ))
  |> should.equal(
    "fenix: restart filho=polling supervisor=telegram motivo=killed",
  )
}
