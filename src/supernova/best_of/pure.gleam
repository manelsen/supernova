//// The judgement itself: how much each candidate risks
//// (docs/rfc/RFC-best-of-3.md, 4).
////
//// Pure: the answers arrive from `decision/client`, and everything that
//// decides between candidates happens here, where a test can hold it.

import gleam/dict.{type Dict}
import gleam/result
import supernova/best_of/types
import supernova/decision/types as decision

/// The weight of each fault, measured against the Opus
/// (docs/prd/PRD-best-of-3.md, 5). The keys are the ones
/// `decision/pure.fidelity_questions` asks.
pub fn fidelity_weights() -> Dict(String, Float) {
  dict.from_list([
    #("false_action", 4.0),
    #("invented_fact", 3.0),
    #("swapped_detail", 2.5),
    #("invented_mechanic", 2.0),
    #("bad_size_or_tone", 1.0),
  ])
}

/// What `answers` risk under `weights`: each fault's probability times its
/// weight, and the probability of each fault kept in `flags`.
///
/// A weighted question the judge did not answer counts as **certain** (1.0),
/// not as zero: a candidate that dodged a question must not come out cheaper.
/// An answer nobody weighted is ignored.
pub fn risk(
  answers: decision.Answers,
  weights: Dict(String, Float),
) -> types.Risk {
  dict.fold(
    weights,
    types.Risk(total: 0.0, flags: dict.new()),
    fn(acc: types.Risk, fault: String, weight: Float) {
      let probability = dict.get(answers.yes, fault) |> result.unwrap(1.0)
      types.Risk(
        total: acc.total +. weight *. probability,
        flags: dict.insert(acc.flags, fault, probability),
      )
    },
  )
}
