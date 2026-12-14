//// What the Best-of-3 holds while it decides
//// (docs/rfc/RFC-best-of-3.md, 2 and 4).
////
//// The types and nothing else: the judgement lives in `best_of/pure`, and the
//// turn in `best_of/actor`.

import gleam/dict.{type Dict}

/// One of the answers the model wrote, as it would be delivered.
pub type Candidate {
  Candidate(
    /// Which of the three it is, 0-based: the order the generations started
    /// in. It decides exact ties, so it is never a list position.
    index: Int,
    /// The text the person would receive.
    text: String,
  )
}

/// What a candidate risks: the weighted sum of the faults a judge saw, and the
/// probability of each fault, for whoever has to explain the number.
pub type Risk {
  Risk(total: Float, flags: Dict(String, Float))
}

/// Why a turn with candidates had nothing to deliver.
pub type Failure {
  /// Not one candidate came back: each failure, in the order it was asked.
  NoCandidate(reasons: List(String))
}
