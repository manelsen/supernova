//// The four metrics of the Best-of-3 (docs/rfc/RFC-best-of-3.md, 7), in the
//// same shape as the rest of the panel: counters with a label that says what
//// happened, and the risk that won the turn as a histogram. No text, ever.

import gleam/option.{None, Some}
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global
import supernova/metrics/record

/// How the turn ended: `chosen`, `tie_break`, `single` (one generation
/// survived, so there was nothing to choose), `no_candidate` (no generation
/// came back) or `decider_failed` (both deciders failed and no candidate was
/// delivered).
pub fn turn(outcome: String) -> Nil {
  record.count("best_of_turns_total", [#("outcome", outcome)])
}

/// What each generation did: `ok`, `error`, `timeout` or `blocked`.
pub fn candidate(result: String) -> Nil {
  record.count("best_of_candidates_total", [#("result", result)])
}

/// A decider that failed to judge: `principal` or `reserva` (D9).
pub fn decider_failed(decider: String) -> Nil {
  record.count("best_of_decider_failed_total", [#("decisor", decider)])
}

/// The tool calls proposed by the candidates that lost, one count per tool
/// name. D4 says only the winner acts; the counter is what makes "the losers
/// proposed and nothing ran" something the panel can show, instead of a claim
/// a test once made.
pub fn discarded_tool(tool: String) -> Nil {
  record.count("best_of_discarded_tool_calls_total", [#("tool", tool)])
}

/// The risk of each judged candidate, `winner` being the one delivered.
pub fn risk(winner: Bool, total: Float) -> Nil {
  case metrics_global.get_metrics() {
    Some(metrics) ->
      metrics_actor.observe_histogram(metrics, "best_of_risk", total, [
        #("winner", bool_name(winner)),
      ])
    None -> Nil
  }
}

fn bool_name(value: Bool) -> String {
  case value {
    True -> "true"
    False -> "false"
  }
}
