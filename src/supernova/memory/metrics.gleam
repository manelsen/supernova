//// What the memory did, for /metrics (docs/prd/PRD-M-memoria.md, 6.6).
////
//// Counters and histograms only: no label carries text, a principal or a
//// chat (I7). The series are computed by pure functions, so tests check
//// them without a metrics actor.

import gleam/list
import gleam/option.{type Option, None, Some}
import supernova/decision/types
import supernova/memory/correction
import supernova/memory/gate
import supernova/memory/recall
import supernova/metrics/record

pub type Series {
  Count(name: String, amount: Int, labels: List(#(String, String)))
  Duration(name: String, ms: Int, labels: List(#(String, String)))
}

pub const gate_total = "supernova_memory_gate_total"

pub const gate_seconds = "supernova_memory_gate_seconds"

pub const recall_total = "supernova_memory_recall_total"

pub const recall_seconds = "supernova_memory_recall_seconds"

pub const decision_tokens_total = "supernova_memory_decision_tokens_total"

pub const embed_tokens_total = "supernova_memory_embed_tokens_total"

pub const cost_microusd_total = "supernova_memory_cost_microusd_total"

pub const correction_total = "supernova_memory_correction_total"

pub const warm_total = "supernova_memory_warm_total"

pub const warm_embedded_total = "supernova_memory_warm_embedded_total"

/// One turn's gate and pre-search.
pub fn turn_series(report: gate.Report) -> List(Series) {
  let #(result, reason) = case report.verdict {
    gate.Fired(_) -> #("fired", "none")
    gate.Quiet(_) -> #("quiet", "none")
    gate.Skipped -> #("skipped", "none")
    gate.OverBudget -> #("skipped", "budget")
    gate.Failed(error) -> #("failed", failure(error))
  }
  let gate = case report.verdict {
    gate.Skipped | gate.OverBudget -> [
      Count(gate_total, 1, [#("result", result), #("reason", reason)]),
    ]
    _ -> [
      Count(gate_total, 1, [#("result", result), #("reason", reason)]),
      Duration(gate_seconds, report.gate_ms, []),
    ]
  }
  let recalled = case report.recall {
    Some(outcome) -> recall_series(outcome, "prefetch", report.recall_ms)
    None -> []
  }
  // The gate's own tokens go to the ledger with its answer; the metrics
  // count its calls and times.
  let corrected = case report.correction {
    None -> []
    Some(correction.Corrected) -> [
      Count(correction_total, 1, [#("result", "corrected"), #("reason", "none")]),
    ]
    Some(correction.NotCorrected) -> [
      Count(correction_total, 1, [
        #("result", "not_corrected"),
        #("reason", "none"),
      ]),
    ]
    Some(correction.NotChecked) -> [
      Count(correction_total, 1, [#("result", "skipped"), #("reason", "budget")]),
    ]
    Some(correction.Unknown(error)) -> [
      Count(correction_total, 1, [
        #("result", "failed"),
        #("reason", failure(error)),
      ]),
    ]
  }
  list.flatten([gate, recalled, corrected])
}

/// One `lembrar`, by the pre-search or by the agent.
pub fn recall_series(
  outcome: recall.Outcome,
  origin: String,
  elapsed_ms: Int,
) -> List(Series) {
  let failed = case outcome.failure {
    None -> "none"
    Some(error) -> failure(error)
  }
  [
    Count(recall_total, 1, [
      #("origin", origin),
      #("band", outcome.band),
      #("failure", failed),
    ]),
    Duration(recall_seconds, elapsed_ms, [#("origin", origin)]),
    Count(decision_tokens_total, outcome.decision_tokens, []),
    Count(embed_tokens_total, outcome.embed_tokens, []),
    Count(cost_microusd_total, outcome.cost_microusd, []),
  ]
}

fn failure(error: types.DecisionError) -> String {
  case error {
    types.TimedOut -> "timeout"
    types.Denied(_) -> "denied"
    types.Blocked(_) -> "blocked"
    types.HttpError(..) -> "http"
    types.Unreachable(_) -> "unreachable"
    types.BadResponse(_) -> "bad_response"
  }
}

pub fn record_turn(report: Option(gate.Report)) -> Nil {
  case report {
    Some(r) -> emit(turn_series(r))
    None -> Nil
  }
}

pub fn record_recall(outcome: recall.Outcome, origin: String, ms: Int) -> Nil {
  emit(recall_series(outcome, origin, ms))
}

/// The index warmed between turns: how it went, how many excerpts got a
/// vector and what those embeddings cost.
pub fn warm_series(
  outcome: String,
  embedded: Int,
  tokens: Int,
) -> List(Series) {
  [
    Count(warm_total, 1, [#("outcome", outcome)]),
    Count(warm_embedded_total, embedded, []),
    Count(embed_tokens_total, tokens, []),
  ]
}

pub fn record_warm(outcome: String, embedded: Int, tokens: Int) -> Nil {
  emit(warm_series(outcome, embedded, tokens))
}

fn emit(series: List(Series)) -> Nil {
  list.each(series, fn(s) {
    case s {
      Count(name, amount, labels) -> record.count_by(name, amount, labels)
      Duration(name, ms, labels) -> record.duration_ms(name, ms, labels)
    }
  })
}
