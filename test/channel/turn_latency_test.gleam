//// The two waits of a turn (PRD-best-of-3, D11). The first is what tells the
//// person that someone heard her; the second she tolerates. They are measured
//// apart because the total hides the first.

import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/channel/turn_latency
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global

pub fn the_two_waits_are_measured_apart_test() {
  let marks =
    turn_latency.Marks(inbound: 1000, typing: Some(1400), answer: Some(6600))
  turn_latency.segments(marks)
  |> should.equal([
    turn_latency.Segment("typing", 400),
    turn_latency.Segment("answer", 5200),
    turn_latency.Segment("total", 5600),
  ])
}

/// Um turno que travou antes de dar sinal de vida não tem primeiro segmento:
/// reportá-lo como zero milissegundos faria o turno travado parecer rápido, que
/// é o contrário do que a métrica existe para contar. E também não tem segundo:
/// "do indicador à resposta" sem indicador é outra coisa, e a mesma label não
/// pode significar duas.
pub fn a_turn_without_the_indicator_reports_no_typing_segment_test() {
  let marks =
    turn_latency.Marks(inbound: 1000, typing: None, answer: Some(9000))
  turn_latency.segments(marks)
  |> should.equal([turn_latency.Segment("total", 8000)])
}

/// E um turno que ainda não entregou nada não tem total: medir o que não
/// terminou transformaria espera em resultado.
pub fn a_turn_still_waiting_reports_only_what_happened_test() {
  let marks =
    turn_latency.Marks(inbound: 1000, typing: Some(1200), answer: None)
  turn_latency.segments(marks)
  |> should.equal([turn_latency.Segment("typing", 200)])
}

/// O que sai no painel: um histograma, uma label por segmento. É o que a E4-03
/// lê para dizer o p95 do indicador separado do p95 do total.
pub fn the_segments_reach_the_panel_with_their_names_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)
  turn_latency.record_segments(turn_latency.Marks(
    inbound: 0,
    typing: Some(300),
    answer: Some(2300),
  ))
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"typing\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"total\"} 1")
  |> should.be_true()
}

// ---------------------------------------------------------------------------
// O que uma entrega diz ao medidor (E4-03)
// ---------------------------------------------------------------------------

/// Uma resposta que não pertence a um turno de pessoa — o pedido de aprovação,
/// o recado da agenda — não tem espera para medir. E "não medido" não é o mesmo
/// que "zero": se ela observasse algo, o p95 do indicador misturaria turnos com
/// coisas que ninguém esperou.
pub fn a_send_outside_a_turn_measures_nothing_test() {
  turn_latency.marks_for_send(
    inbound_at: None,
    typing: Some(1400),
    answer: 6600,
  )
  |> should.equal(None)
}

/// No Telegram e no Discord o indicador sai antes do conteúdo, na mesma
/// entrega: os três instantes chegam juntos, e o segundo segmento é a espera
/// que o Thinking existe para cobrir.
pub fn a_send_with_the_indicator_carries_the_three_instants_test() {
  turn_latency.marks_for_send(
    inbound_at: Some(1000),
    typing: Some(1400),
    answer: 6600,
  )
  |> should.equal(
    Some(turn_latency.Marks(
      inbound: 1000,
      typing: Some(1400),
      answer: Some(6600),
    )),
  )
}

/// Canal sem indicador: só existe o total. O primeiro segmento não vira zero
/// porque não houve indicador nenhum, e o segundo não existe por definição.
pub fn a_send_without_the_indicator_measures_only_the_total_test() {
  turn_latency.marks_for_send(
    inbound_at: Some(1000),
    typing: None,
    answer: 4000,
  )
  |> should.equal(
    Some(turn_latency.Marks(inbound: 1000, typing: None, answer: Some(4000))),
  )
}

/// A entrega de um turno medido chega ao painel; a de fora dele não cria série.
pub fn only_a_measured_turn_reaches_the_panel_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)

  turn_latency.record_delivery(
    inbound_at: None,
    typing: Some(1400),
    answer: 6600,
  )
  metrics_actor.get_metrics(metrics)
  |> string.contains("turn_latency_seconds")
  |> should.be_false()

  turn_latency.record_delivery(
    inbound_at: Some(1000),
    typing: Some(1400),
    answer: 6600,
  )
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"typing\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"answer\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"total\"} 1")
  |> should.be_true()
}
