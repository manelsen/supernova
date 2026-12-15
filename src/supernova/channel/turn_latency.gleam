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
