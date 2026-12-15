//// A medida do turno acontece onde o adaptador fala com o canal, não em volta
//// da chamada que entrega a resposta (PRD-best-of-3, D11). Estes testes olham
//// para o comportamento de `measured_send`: o que ele mede, quando mede e o que
//// ele devolve.

import gleam/float
import gleam/option.{type Option, None, Some}
import gleam/string
import gleeunit/should
import supernova/channel/channel_kit
import supernova/channel/port
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global

fn reply_with(inbound_at: Option(Int), typing: Bool) -> port.ChannelReply {
  port.ChannelReply(
    channel_id: "chat-1",
    content: "oi",
    reply_to_id: None,
    thread_id: None,
    typing: typing,
    edit_message_id: None,
    interactive: None,
    inbound_at: inbound_at,
    media: [],
  )
}

/// O valor observado de um segmento, lido do painel.
fn segment_sum(exposed: String, segment: String) -> Option(Float) {
  let prefix = "turn_latency_seconds_sum{segment=\"" <> segment <> "\"} "
  case string.split(exposed, prefix) {
    [_, rest] -> {
      let raw = first(string.split(rest, "\n"))
      case float.parse(string.trim(raw)) {
        Ok(value) -> Some(value)
        Error(_) -> None
      }
    }
    _ -> None
  }
}

fn first(parts: List(String)) -> String {
  case parts {
    [head, ..] -> head
    [] -> ""
  }
}

/// O turno inteiro: o carimbo da chegada vem do roteador, e a entrega termina
/// agora. A espera medida tem que ser essa distância — cinco segundos, não
/// zero.
pub fn a_landed_delivery_measures_from_the_arrival_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)

  let inbound = channel_kit.current_timestamp() - 5000
  let result =
    channel_kit.measured_send("telegram", reply_with(Some(inbound), True), fn() {
      Ok(Nil)
    })
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()

  result
  |> should.equal(Ok(Nil))
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"typing\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"total\"} 1")
  |> should.be_true()
  case segment_sum(exposed, "typing"), segment_sum(exposed, "total") {
    Some(typing), Some(total) -> {
      should.be_true(typing >. 4.0)
      should.be_true(total >. 4.0)
    }
    _, _ -> should.fail()
  }
  Nil
}

/// Uma entrega que falhou não mediu espera nenhuma: o conteúdo não chegou, e
/// registrar o instante da falha como resposta faria o pior turno parecer
/// rápido.
pub fn a_failed_delivery_measures_nothing_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)

  let inbound = channel_kit.current_timestamp() - 5000
  let result =
    channel_kit.measured_send("telegram", reply_with(Some(inbound), True), fn() {
      Error(port.SendFailed("boom"))
    })
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()

  result
  |> should.equal(Error(port.SendFailed("boom")))
  exposed
  |> string.contains("turn_latency_seconds")
  |> should.be_false()
}

/// Aviso de aprovação, recado da agenda: sem carimbo de chegada não há turno de
/// pessoa para medir, e medir assim mesmo misturaria esperas que ninguém teve
/// com as que a pessoa teve.
pub fn a_reply_outside_a_turn_measures_nothing_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)

  let _ =
    channel_kit.measured_send("telegram", reply_with(None, True), fn() {
      Ok(Nil)
    })
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()

  exposed
  |> string.contains("turn_latency_seconds")
  |> should.be_false()
}

/// Canal que não tem indicador mede só o total: o primeiro segmento ficaria com
/// a mesma label significando outra coisa, e o segundo não existe por definição
/// da D11.
pub fn a_channel_without_the_indicator_measures_only_the_total_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)

  let inbound = channel_kit.current_timestamp() - 5000
  let _ =
    channel_kit.measured_send("matrix", reply_with(Some(inbound), True), fn() {
      Ok(Nil)
    })
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()

  exposed
  |> string.contains("turn_latency_seconds_count{segment=\"total\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("segment=\"typing\"")
  |> should.be_false()
  exposed
  |> string.contains("segment=\"answer\"")
  |> should.be_false()
}
