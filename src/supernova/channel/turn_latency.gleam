//// The two waits of a turn, measured apart (PRD-best-of-3, D11).
////
//// The first goes from the message that arrives to the typing indicator going
//// out: it is what tells the person that someone heard her, and it is the one
//// that has a limit. The second goes from the indicator to the answer, and it
//// is only reported. The total is the sum, and it keeps the criterion the PRD
//// already had.
////
//// Nothing here reads a clock: the three instants come in, and a test hands
//// them.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import supernova/metrics/record

pub type Marks {
  /// When the message from the person arrived.
  Marks(
    inbound: Int,
    /// When the typing indicator went out. The Thinking, for whoever is
    /// waiting.
    typing: Option(Int),
    /// When the answer was delivered.
    answer: Option(Int),
  )
}

/// The name of each segment in the histogram, and the segment itself.
pub type Segment {
  Segment(name: String, milliseconds: Int)
}

/// What can be measured from these marks. A segment whose second instant never
/// happened is not zero milliseconds — it did not happen, and reporting it as
/// zero would make a stuck turn look fast.
pub fn segments(marks: Marks) -> List(Segment) {
  let typing = case marks.typing {
    None -> []
    Some(typing) -> [Segment("typing", typing - marks.inbound)]
  }
  // O segundo segmento é, por definição da D11, do indicador à resposta. Sem
  // indicador ele não existe: medi-lo desde a mensagem daria a mesma label dois
  // significados, e comparar p95 de coisas diferentes não diz nada.
  let answer = case marks.typing, marks.answer {
    Some(typing), Some(answer) -> [Segment("answer", answer - typing)]
    _, _ -> []
  }
  let total = case marks.answer {
    None -> []
    Some(answer) -> [Segment("total", answer - marks.inbound)]
  }
  list.append(list.append(typing, answer), total)
}

/// What one delivery tells the meter about a turn.
///
/// A reply that carries no `inbound_at` does not belong to a turn of a person:
/// an approval request, an agenda notice or a system note has no wait to
/// measure. Reporting nothing is not the same as reporting zero — a turn that
/// never began must not make the p95 look fast.
///
/// `typing` is the instant the indicator went out, and it exists only for the
/// channels that have one: where there is no indicator there is no first
/// segment, and "indicator to answer" would be a different wait wearing the
/// same label.
pub fn marks_for_send(
  inbound_at inbound_at: Option(Int),
  typing typing: Option(Int),
  answer answer: Int,
) -> Option(Marks) {
  case inbound_at {
    None -> None
    Some(inbound) ->
      Some(Marks(inbound: inbound, typing: typing, answer: Some(answer)))
  }
}

/// Record what a delivery measured, when it measured anything.
pub fn record_delivery(
  inbound_at inbound_at: Option(Int),
  typing typing: Option(Int),
  answer answer: Int,
) -> Nil {
  case marks_for_send(inbound_at:, typing:, answer:) {
    Some(marks) -> record_segments(marks)
    None -> Nil
  }
}

/// Record every segment this turn produced.
pub fn record_segments(marks: Marks) -> Nil {
  list.each(segments(marks), fn(segment) {
    record.duration_ms(
      "turn_latency_seconds",
      int.max(segment.milliseconds, 0),
      [
        #("segment", segment.name),
      ],
    )
  })
}
