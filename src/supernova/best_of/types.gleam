//// What the Best-of-3 holds while it decides
//// (docs/rfc/RFC-best-of-3.md, 2 and 4).
////
//// The types and nothing else: the judgement lives in `best_of/pure`, and the
//// turn in `best_of/actor`.

import gleam/dict.{type Dict}
import gleam/option.{type Option}
import supernova/decision/types as decision
import supernova/llm/provider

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

/// Who is being asked to judge (PRD-D9): the configured decider, or the
/// reserve that only judges when the principal fails.
pub type Decider {
  Principal
  Reserve
}

/// How the winner was picked, for whoever reads the turn later.
pub type ChosenBy {
  /// The lowest risk, with no need to ask twice.
  LowestRisk
  /// Two candidates too close to call, decided by the tie-break (PRD-D8).
  TieBreak
}

/// What a decided turn delivers: the winning candidate, its response ready to
/// be sent and to run tools for, the risk that won it, and how it was picked.
pub type Outcome {
  Outcome(
    winner: Candidate,
    response: provider.ChatResponse,
    risk: Risk,
    chosen_by: ChosenBy,
    /// Every judged candidate with its risk, lowest first: the turn records
    /// the winner's risk and the others' (RFC, 7).
    ranking: List(#(Candidate, Risk)),
  )
}

/// Why a turn with candidates had nothing to deliver.
pub type Failure {
  /// Not one candidate came back: each failure, in the order it was asked.
  NoCandidate(reasons: List(String))
  /// Not one candidate was even attempted: the ledger or the policy refused
  /// every generation. That is a denial, not a bad network, and the turn says
  /// so (AGENTS.md: if admission is denied, the operation does not happen).
  Denied(reasons: List(String))
  /// Nothing was judged, so nothing is delivered: the principal and the
  /// reserve both failed (PRD-D9), with why each call came back empty.
  JudgeFailed(reasons: List(String))
}

/// What the turn needs to run the Best-of-3 (docs/rfc/RFC-best-of-3.md, 5 and
/// 6): the deciders, the transport they answer on, and the numbers of the
/// configuration. The boot builds it from `best_of` and publishes it, so the
/// executor never reads a key or a clock of its own.
pub type Settings {
  Settings(
    decider: decision.Endpoint,
    /// D9: judges everything the principal failed to judge; None turns a
    /// principal failure into the turn's explicit error.
    reserve: Option(decision.Endpoint),
    transport: decision.Transport,
    candidates: Int,
    margin: Float,
    generation_timeout_ms: Int,
    decision_timeout_ms: Int,
  )
}

/// Why a generation has no candidate to offer, told apart by where it failed:
/// a turn whose three generations were refused by admission is a denial, and
/// one whose provider was misconfigured is not.
pub type GenerationFailure {
  /// Admission refused it: the call never happened (AGENTS.md: if admission is
  /// denied, the operation does not happen).
  Refused(reason: String)
  /// The call was made and came back with an error.
  Failed(error: provider.LLMError)
  /// The call fell over inside the worker, with the reason the guard caught.
  Crashed(reason: String)
}
