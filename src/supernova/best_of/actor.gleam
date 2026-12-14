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
import supernova/decision/pure as port
import supernova/decision/types as decision
import supernova/llm/provider

/// What one generation did, as a candidate that survived: the text as the
/// provider wrote it, and the response the executor needs to carry on.
pub fn generate_in_parallel(
  count: Int,
  deadline_ms: Int,
  now: fn() -> Int,
  generate: fn(Int) -> Result(provider.ChatResponse, provider.LLMError),
) -> Result(List(#(types.Candidate, provider.ChatResponse)), types.Failure) {
  let replies = process.new_subject()
  let indexes = indexes(count)
  let workers =
    indexes
    |> list.map(fn(index) {
      #(
        index,
        process.spawn_unlinked(fn() {
          process.send(replies, #(index, generate(index)))
        }),
      )
    })
  // One deadline for the turn, not one per wait: three slow generations do not
  // add up to three times the patience.
  let deadline = now() + deadline_ms
  let #(survivors, failures) = collect(replies, workers, [], [], deadline, now)
  case survivors {
    [] -> Error(types.NoCandidate(failures))
    _ -> Ok(survivors)
  }
}

/// Wait for whoever answers within `deadline_ms`, leaving out the ones that
/// fail or arrive late. The workers still running at the deadline are killed:
/// a slow provider never leaves a process behind.
fn collect(
  replies: process.Subject(
    #(Int, Result(provider.ChatResponse, provider.LLMError)),
  ),
  pending: List(#(Int, process.Pid)),
  survivors: List(#(types.Candidate, provider.ChatResponse)),
  failures: List(String),
  deadline: Int,
  now: fn() -> Int,
) -> #(List(#(types.Candidate, provider.ChatResponse)), List(String)) {
  case pending {
    [] -> #(list.reverse(survivors), list.reverse(failures))
    _ ->
      case process.receive(replies, left(deadline, now)) {
        Error(Nil) -> {
          // Whoever is still running at the deadline did not compete: it is
          // killed, and the turn counts it as a timeout.
          list.each(pending, fn(worker) {
            process.kill(worker.1)
            metrics.candidate("timeout")
          })
          #(list.reverse(survivors), list.reverse(failures))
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
                deadline,
                now,
              )
            Error(error) ->
              collect(
                replies,
                pending,
                survivors,
                [int.to_string(index) <> ": " <> error_name(error), ..failures],
                deadline,
                now,
              )
          }
        }
      }
  }
}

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
/// asked, and what the candidate said. Admission, ledger and the call itself
/// stay with the caller.
pub type Judge =
  fn(types.Decider, List(decision.Question), String) ->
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
) -> Result(types.Outcome, types.Failure) {
  use scored <- result.try(score_all(candidates, deadline_ms, now, judge))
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
          case tie_break(lowest.0, runner_up.0, deadline_ms, now, judge) {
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
) -> Result(List(#(Int, decision.Answers)), types.Failure) {
  case ask_all(candidates, types.Principal, deadline_ms, now, judge) {
    Ok(answers) -> Ok(answers)
    Error(principal) ->
      case ask_all(candidates, types.Reserve, deadline_ms, now, judge) {
        Ok(answers) -> Ok(answers)
        Error(reserve) ->
          Error(types.JudgeFailed(list.append(principal, reserve)))
      }
  }
}

fn ask_all(
  candidates: List(#(types.Candidate, provider.ChatResponse)),
  decider: types.Decider,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
) -> Result(List(#(Int, decision.Answers)), List(String)) {
  let questions = port.fidelity_questions()
  let replies = process.new_subject()
  let workers =
    list.map(candidates, fn(candidate) {
      #(
        candidate.0.index,
        process.spawn_unlinked(fn() {
          process.send(replies, #(
            candidate.0.index,
            judge(decider, questions, candidate.0.text),
          ))
        }),
      )
    })
  let deadline = now() + deadline_ms
  case collect_scores(replies, workers, [], [], deadline, now) {
    #(scored, []) -> Ok(scored)
    #(_, failures) -> Error(failures)
  }
}

fn collect_scores(
  replies: process.Subject(
    #(Int, Result(decision.Answers, decision.DecisionError)),
  ),
  pending: List(#(Int, process.Pid)),
  scored: List(#(Int, decision.Answers)),
  failures: List(String),
  deadline: Int,
  now: fn() -> Int,
) -> #(List(#(Int, decision.Answers)), List(String)) {
  case pending {
    [] -> #(list.reverse(scored), list.reverse(failures))
    _ -> {
      case process.receive(replies, left(deadline, now)) {
        Error(Nil) -> {
          list.each(pending, fn(worker) { process.kill(worker.1) })
          let late =
            list.map(pending, fn(worker) {
              int.to_string(worker.0) <> ": não julgado a tempo"
            })
          #(list.reverse(scored), list.reverse(list.append(failures, late)))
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
                deadline,
                now,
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
                deadline,
                now,
              )
          }
        }
      }
    }
  }
}

/// The tie-break, asked in both orders (PRD-D8). A failure of the principal
/// hands the tie-break to the reserve, like the judgement itself: the reserve
/// decides the whole thing, never half of it. Both failing ends the turn in an
/// explicit error instead of a coin toss.
fn tie_break(
  first: types.Candidate,
  second: types.Candidate,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
) -> Result(types.Candidate, List(String)) {
  case both_orders(types.Principal, first, second, deadline_ms, now, judge) {
    Ok(winner) -> Ok(winner)
    Error(principal) ->
      case both_orders(types.Reserve, first, second, deadline_ms, now, judge) {
        Ok(winner) -> Ok(winner)
        Error(reserve) -> Error(list.append(principal, reserve))
      }
  }
}

fn both_orders(
  decider: types.Decider,
  first: types.Candidate,
  second: types.Candidate,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
) -> Result(types.Candidate, List(String)) {
  case
    ask(decider, first.text <> "\n\n" <> second.text, deadline_ms, now, judge)
  {
    Error(reasons) -> Error(reasons)
    Ok(forward) ->
      case
        ask(
          decider,
          second.text <> "\n\n" <> first.text,
          deadline_ms,
          now,
          judge,
        )
      {
        Error(reasons) -> Error(reasons)
        Ok(reverse) -> Ok(pure.tie_break(first, second, forward, reverse))
      }
  }
}

fn ask(
  decider: types.Decider,
  input: String,
  deadline_ms: Int,
  now: fn() -> Int,
  judge: Judge,
) -> Result(decision.Answers, List(String)) {
  let replies = process.new_subject()
  let worker =
    process.spawn_unlinked(fn() {
      process.send(replies, judge(decider, [pure.tie_break_question()], input))
    })
  let deadline = now() + deadline_ms
  case process.receive(replies, left(deadline, now)) {
    Ok(Ok(answers)) -> Ok(answers)
    Ok(Error(error)) -> {
      process.kill(worker)
      Error([port.error_summary(error)])
    }
    Error(Nil) -> {
      process.kill(worker)
      Error(["desempate não julgado a tempo"])
    }
  }
}
