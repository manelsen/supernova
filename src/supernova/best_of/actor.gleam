//// The effects of the Best-of-3 (docs/rfc/RFC-best-of-3.md, 5): the three
//// generations of one turn, each in its own short process, and the wait that
//// ends at the turn's deadline.
////
//// The call itself — admission, ledger, span, retries — arrives as
//// `generate`, so this module never talks to a provider and a test never needs
//// a network.

import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/result
import supernova/best_of/metrics
import supernova/best_of/pure
import supernova/best_of/types
import supernova/core/exception_guard
import supernova/decision/pure as port
import supernova/decision/types as decision
import supernova/llm/provider

/// What one generation did, as a candidate that survived: the text as the
/// provider wrote it, and the response the executor needs to carry on.
pub fn generate_in_parallel(
  count: Int,
  deadline_ms: Int,
  now: fn() -> Int,
  generate: fn(Int) -> Result(provider.ChatResponse, types.GenerationFailure),
  killed: fn(Int) -> Nil,
) -> Result(List(#(types.Candidate, provider.ChatResponse)), types.Failure) {
  let replies = process.new_subject()
  let indexes = indexes(count)
  let workers =
    indexes
    |> list.map(fn(index) {
      #(
        index,
        process.spawn_unlinked(fn() {
          // A crash inside the call comes back as a failure: a worker that
          // dies silently would hold the turn until the deadline.
          let result = case exception_guard.attempt(fn() { generate(index) }) {
            Ok(value) -> value
            Error(reason) -> Error(types.Crashed(crash(reason)))
          }
          process.send(replies, #(index, result))
        }),
      )
    })
  // One deadline for the turn, not one per wait: three slow generations do not
  // add up to three times the patience.
  let deadline = now() + deadline_ms
  let #(survivors, failures, denials) =
    collect(replies, workers, [], [], [], deadline, now, killed)
  case survivors {
    [] ->
      case list.all(denials, fn(denied) { denied }) && denials != [] {
        True -> Error(types.Denied(failures))
        False -> Error(types.NoCandidate(failures))
      }
    _ -> Ok(sort_by_index(survivors))
  }
}

/// Whoever the deadline cut: the caller settles the admission of that
/// generation, which a killed worker never settles itself.
/// The candidates in the order the generations started in, never in the order
/// their answers happened to arrive: `index` is what settles an exact tie, and
/// the turn reads it.
fn sort_by_index(
  survivors: List(#(types.Candidate, provider.ChatResponse)),
) -> List(#(types.Candidate, provider.ChatResponse)) {
  list.sort(survivors, fn(a, b) { int.compare(a.0.index, b.0.index) })
}

/// Wait for whoever answers within `deadline_ms`, leaving out the ones that
/// fail or arrive late. The workers still running at the deadline are killed:
/// a slow provider never leaves a process behind.
fn collect(
  replies: process.Subject(
    #(Int, Result(provider.ChatResponse, types.GenerationFailure)),
  ),
  pending: List(#(Int, process.Pid)),
  survivors: List(#(types.Candidate, provider.ChatResponse)),
  failures: List(String),
  denials: List(Bool),
  deadline: Int,
  now: fn() -> Int,
  killed: fn(Int) -> Nil,
) -> #(
  List(#(types.Candidate, provider.ChatResponse)),
  List(String),
  List(Bool),
) {
  case pending {
    [] -> #(list.reverse(survivors), list.reverse(failures), denials)
    _ ->
      case process.receive(replies, left(deadline, now)) {
        Error(Nil) -> {
          // Whoever is still running at the deadline did not compete: it is
          // killed, the turn counts it as a timeout, and the caller releases
          // the admission it left open. Releasing what a worker had already
          // settled is a no-op, so nothing is counted twice.
          list.each(pending, fn(worker) {
            process.kill(worker.1)
            metrics.candidate("timeout")
            killed(worker.0)
          })
          let late =
            list.map(pending, fn(worker) {
              int.to_string(worker.0) <> ": não voltou a tempo"
            })
          #(
            list.reverse(survivors),
            list.reverse(list.append(failures, late)),
            // A generation cut by the deadline was attempted: never a denial.
            list.append(denials, list.repeat(False, list.length(late))),
          )
        }
        Ok(#(index, result)) -> {
          let pending = list.filter(pending, fn(worker) { worker.0 != index })
          case result {
            Ok(response) ->
              collect(
                replies,
                pending,
                [#(candidate(index, response), response), ..survivors],
                failures,
                denials,
                deadline,
                now,
                killed,
              )
            Error(error) ->
              collect(
                replies,
                pending,
                survivors,
                [
                  int.to_string(index) <> ": " <> failure_reason(error),
                  ..failures
                ],
                [is_refusal(error), ..denials],
                deadline,
                now,
                killed,
              )
          }
        }
      }
  }
}

/// Whether each failure so far was a denial by admission, never a failed
/// call: the turn says "denied" only when all of them were.
/// How long is left until `deadline`, never negative: a spent deadline means
/// the waiting is over, not that it waits forever.
fn left(deadline: Int, now: fn() -> Int) -> Int {
  case deadline - now() {
    remaining if remaining > 0 -> remaining
    _ -> 0
  }
}

fn candidate(index: Int, response: provider.ChatResponse) -> types.Candidate {
  types.Candidate(
    index: index,
    text: pure.judged_text(response.content, response.tool_calls),
  )
}

/// A crash inside a judgement, as the failure it is: nobody judged, and the
/// reason says the call fell over.
fn decision_error(
  reason: String,
) -> Result(decision.Answers, decision.DecisionError) {
  Error(decision.BadResponse(crash(reason)))
}

/// A generation refused by admission, told apart from one that failed on the
/// way: the call never happened, and the turn must say that instead of blaming
/// the network or the configuration.
fn is_refusal(failure: types.GenerationFailure) -> Bool {
  case failure {
    types.Refused(_) -> True
    types.Failed(_) | types.Crashed(_) -> False
  }
}

/// Whether a judgement was refused before it happened: the same distinction,
/// on the decision side.
fn is_denied(error: decision.DecisionError) -> Bool {
  case error {
    decision.Denied(_) -> True
    decision.TimedOut
    | decision.Blocked(_)
    | decision.HttpError(..)
    | decision.Unreachable(_)
    | decision.BadResponse(_) -> False
  }
}

fn failure_reason(failure: types.GenerationFailure) -> String {
  case failure {
    types.Refused(reason) -> "recusada: " <> reason
    types.Failed(error) -> error_name(error)
    types.Crashed(reason) -> "caiu: " <> reason
  }
}

fn crash(reason: String) -> String {
  "a chamada caiu: " <> reason
}

fn error_name(error: provider.LLMError) -> String {
  case error {
    provider.APIError(status, message) ->
      "HTTP " <> int.to_string(status) <> ": " <> message
    provider.NetworkError(reason) -> "rede: " <> reason
    provider.ConfigError(reason) -> "configuração: " <> reason
    provider.ProviderNotFound(name) -> "provedor desconhecido: " <> name
    provider.NotImplemented(reason) -> "não implementado: " <> reason
    provider.CircuitOpen(name) -> "circuito aberto: " <> name
  }
}

/// 0, 1, 2 — the order the generations are asked in, and the order that
/// settles an exact tie.
fn indexes(count: Int) -> List(Int) {
  indexes_until(0, count, [])
}

fn indexes_until(index: Int, count: Int, acc: List(Int)) -> List(Int) {
  case index >= count {
    True -> list.reverse(acc)
    False -> indexes_until(index + 1, count, [index, ..acc])
  }
}

/// One judgement, as the caller provides it: with which decider, the questions
/// asked, what the candidate said, and the key this call is known by. Admission,
/// ledger and the call itself stay with the caller, and the key is what lets it
/// settle a call the deadline cut.
pub type Judge =
  fn(types.Decider, String, List(decision.Question), String) ->
    Result(decision.Answers, decision.DecisionError)

/// Judge every candidate and pick one (PRD BO3, E3-02; RFC BO3, §5).
///
/// The scores of a principal and of a reserve never mix: one failure of the
/// principal sends **all** the questions to the reserve, and both failing
/// leaves the turn with nothing judged (PRD-D9).
pub fn choose(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  margin: Float,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
  has_reserve: Bool,
) -> Result(types.Outcome, types.Failure) {
  use scored <- result.try(score_all(
    candidates,
    deadline_ms,
    now,
    judge,
    killed,
    has_reserve,
  ))
  // The answers come back in the order they arrived, not in the order the
  // candidates were asked in: each score is paired with its own candidate by
  // the index it was asked with, never by position in a list.
  let by_index = dict.from_list(scored)
  let risks =
    list.map(candidates, fn(candidate) {
      let answers =
        dict.get(by_index, candidate.0.index)
        |> result.unwrap(unjudged())
      #(candidate.0, pure.risk(answers, pure.fidelity_weights()))
    })
  case pure.ranking(risks) {
    [] -> Error(types.NoCandidate(["nada julgado"]))
    [only] -> deliver(candidates, only, types.LowestRisk, risks)
    [lowest, runner_up, ..] ->
      case pure.needs_tie_break(lowest.1, runner_up.1, margin) {
        False -> deliver(candidates, lowest, types.LowestRisk, risks)
        True ->
          case
            tie_break(
              lowest.0,
              runner_up.0,
              deadline_ms,
              now,
              judge,
              killed,
              has_reserve,
            )
          {
            Error(reasons) -> Error(types.JudgeFailed(reasons))
            Ok(winner) ->
              case winner.index == lowest.0.index {
                True -> deliver(candidates, lowest, types.TieBreak, risks)
                False -> deliver(candidates, runner_up, types.TieBreak, risks)
              }
          }
      }
  }
}

/// Whether a reserve is configured at all. Without one there is nobody to
/// ask, and a refusal of the principal must stay a refusal instead of being
/// mixed with a reserve that does not exist.
/// A judgement the deadline cut: the caller settles that call.
/// A candidate without an answer risks everything: fail closed, never clean.
fn unjudged() -> decision.Answers {
  decision.Answers(
    yes: dict.from_list(
      list.map(dict.keys(pure.fidelity_weights()), fn(fault) { #(fault, 1.0) }),
    ),
    choices: dict.new(),
    input_tokens: 0,
  )
}

fn deliver(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  chosen: #(types.Candidate, types.Risk),
  chosen_by: types.ChosenBy,
  ranking: List(#(types.Candidate, types.Risk)),
) -> Result(types.Outcome, types.Failure) {
  case
    list.find(candidates, fn(candidate) { candidate.0.index == chosen.0.index })
  {
    Ok(candidate) ->
      Ok(types.Outcome(
        winner: chosen.0,
        response: candidate.1,
        risk: chosen.1,
        chosen_by: chosen_by,
        ranking: ranking,
      ))
    Error(Nil) -> Error(types.NoCandidate(["vencedor sem resposta"]))
  }
}

/// The five fidelity questions asked of every candidate at once, the principal
/// first and the reserve only if the principal failed anywhere.
fn score_all(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
  has_reserve: Bool,
) -> Result(List(#(Int, decision.Answers)), types.Failure) {
  // Each attempt gets its own `deadline_ms`: the reserve is an alternative to
  // the principal, not a continuation of it. Sharing one deadline would leave
  // the reserve with zero time exactly when the principal timed out, which is
  // the failure D9 exists to rescue.
  case
    ask_all(
      candidates,
      types.Principal,
      now() + deadline_ms,
      now,
      judge,
      killed,
    )
  {
    Ok(answers) -> Ok(answers)
    Error(#(principal, principal_denials)) ->
      case
        ask_reserve(
          candidates,
          has_reserve,
          now() + deadline_ms,
          now,
          judge,
          killed,
        )
      {
        Ok(answers) -> Ok(answers)
        Error(#(reserve, reserve_denials)) -> {
          let reasons = list.append(principal, reserve)
          let denials = list.append(principal_denials, reserve_denials)
          case list.all(denials, fn(denied) { denied }) && denials != [] {
            // Every judgement was refused by admission: nothing was asked.
            True -> Error(types.Denied(reasons))
            False -> Error(types.JudgeFailed(reasons))
          }
        }
      }
  }
}

/// The reserve, when there is one: without it there is nobody to ask, and the
/// attempt counts as no reason and no denial at all.
fn ask_reserve(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  has_reserve: Bool,
  deadline: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
) -> Result(List(#(Int, decision.Answers)), #(List(String), List(Bool))) {
  case has_reserve {
    False -> Error(#([], []))
    True -> ask_all(candidates, types.Reserve, deadline, now, judge, killed)
  }
}

fn ask_all(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  decider: types.Decider,
  deadline: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
) -> Result(List(#(Int, decision.Answers)), #(List(String), List(Bool))) {
  let questions = port.fidelity_questions()
  let replies = process.new_subject()
  let workers =
    list.map(candidates, fn(candidate) {
      let key = score_key(candidate.0.index)
      #(
        candidate.0.index,
        process.spawn_unlinked(fn() {
          let result = case
            exception_guard.attempt(fn() {
              judge(decider, key, questions, candidate.0.text)
            })
          {
            Ok(value) -> value
            Error(reason) -> decision_error(reason)
          }
          process.send(replies, #(candidate.0.index, result))
        }),
      )
    })
  case
    collect_scores(replies, workers, [], [], [], deadline, now, decider, killed)
  {
    #(scored, [], _) -> Ok(scored)
    #(_, failures, denials) -> Error(#(failures, denials))
  }
}

fn collect_scores(
  replies: process.Subject(
    #(Int, Result(decision.Answers, decision.DecisionError)),
  ),
  pending: List(#(Int, process.Pid)),
  scored: List(#(Int, decision.Answers)),
  failures: List(String),
  denials: List(Bool),
  deadline: Int,
  now: fn() -> Int,
  decider: types.Decider,
  killed: fn(types.Decider, String) -> Nil,
) -> #(List(#(Int, decision.Answers)), List(String), List(Bool)) {
  case pending {
    [] -> #(list.reverse(scored), list.reverse(failures), denials)
    _ -> {
      case process.receive(replies, left(deadline, now)) {
        Error(Nil) -> {
          list.each(pending, fn(worker) {
            process.kill(worker.1)
            killed(decider, score_key(worker.0))
          })
          let late =
            list.map(pending, fn(worker) {
              int.to_string(worker.0) <> ": não julgado a tempo"
            })
          #(
            list.reverse(scored),
            list.reverse(list.append(failures, late)),
            list.append(denials, list.repeat(False, list.length(late))),
          )
        }
        Ok(#(index, result)) -> {
          let pending = list.filter(pending, fn(worker) { worker.0 != index })
          case result {
            Ok(answers) ->
              collect_scores(
                replies,
                pending,
                [#(index, answers), ..scored],
                failures,
                denials,
                deadline,
                now,
                decider,
                killed,
              )
            Error(error) ->
              collect_scores(
                replies,
                pending,
                scored,
                [
                  int.to_string(index) <> ": " <> port.error_summary(error),
                  ..failures
                ],
                [is_denied(error), ..denials],
                deadline,
                now,
                decider,
                killed,
              )
          }
        }
      }
    }
  }
}

/// Whether each failure so far was a denial by admission: a judgement the
/// ledger refused is not a provider that failed.
/// The tie-break, asked in both orders (PRD-D8). A failure of the principal
/// hands the tie-break to the reserve, like the judgement itself: the reserve
/// decides the whole thing, never half of it. Both failing ends the turn in an
/// explicit error instead of a coin toss.
/// The key a judgement is known by, so the caller can settle one the deadline
/// cut: the candidate's index for the scores, and its index plus the order for
/// the tie-break.
fn score_key(index: Int) -> String {
  "#" <> int.to_string(index)
}

fn tie_key(index: Int) -> String {
  "#t" <> int.to_string(index)
}

fn tie_break(
  first: types.Candidate,
  second: types.Candidate,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
  has_reserve: Bool,
) -> Result(types.Candidate, List(String)) {
  // The two orders of one decider share a deadline — they are one decision —
  // and the reserve gets its own, as with the scores: being cut for the
  // principal's timeout is not the reserve's failure to answer.
  case
    both_orders(
      types.Principal,
      first,
      second,
      now() + deadline_ms,
      now,
      judge,
      killed,
    )
  {
    Ok(winner) -> Ok(winner)
    Error(principal) ->
      case has_reserve {
        // No reserve is configured: the principal's failure is the answer.
        False -> Error(principal)
        True ->
          case
            both_orders(
              types.Reserve,
              first,
              second,
              now() + deadline_ms,
              now,
              judge,
              killed,
            )
          {
            Ok(winner) -> Ok(winner)
            Error(reserve) -> Error(list.append(principal, reserve))
          }
      }
  }
}

fn both_orders(
  decider: types.Decider,
  first: types.Candidate,
  second: types.Candidate,
  deadline: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
) -> Result(types.Candidate, List(String)) {
  let forward_key = tie_key(first.index)
  let reverse_key = tie_key(second.index)
  case
    ask(
      decider,
      forward_key,
      first.text <> "\n\n" <> second.text,
      deadline,
      now,
      judge,
      killed,
    )
  {
    Error(reasons) -> Error(reasons)
    Ok(forward) ->
      case
        ask(
          decider,
          reverse_key,
          second.text <> "\n\n" <> first.text,
          deadline,
          now,
          judge,
          killed,
        )
      {
        Error(reasons) -> Error(reasons)
        Ok(reverse) -> Ok(pure.tie_break(first, second, forward, reverse))
      }
  }
}

fn ask(
  decider: types.Decider,
  key: String,
  input: String,
  deadline: Int,
  now: fn() -> Int,
  judge: Judge,
  killed: fn(types.Decider, String) -> Nil,
) -> Result(decision.Answers, List(String)) {
  let replies = process.new_subject()
  let worker =
    process.spawn_unlinked(fn() {
      let result = case
        exception_guard.attempt(fn() {
          judge(decider, key, [pure.tie_break_question()], input)
        })
      {
        Ok(value) -> value
        Error(reason) -> decision_error(reason)
      }
      process.send(replies, result)
    })
  case process.receive(replies, left(deadline, now)) {
    Ok(Ok(answers)) -> Ok(answers)
    Ok(Error(error)) -> {
      process.kill(worker)
      Error([port.error_summary(error)])
    }
    Error(Nil) -> {
      process.kill(worker)
      killed(decider, key)
      Error(["desempate não julgado a tempo"])
    }
  }
}
