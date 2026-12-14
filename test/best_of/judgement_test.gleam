//// The judgement and the choice (docs/rfc/RFC-best-of-3.md, 5; PRD-D9): one
//// decision call per candidate, the lowest risk wins, and the principal's
//// failure hands **all** the scores to the reserve.

import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/string
import gleeunit/should
import supernova/best_of/actor
import supernova/best_of/types
import supernova/decision/types as decision
import supernova/llm/provider

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn current_timestamp() -> Int

fn clock() -> fn() -> Int {
  let started = current_timestamp()
  fn() { current_timestamp() - started }
}

fn response(index: Int) -> provider.ChatResponse {
  provider.ChatResponse(
    role: "assistant",
    content: "resposta " <> int.to_string(index),
    tool_calls: None,
    reasoning_content: None,
    usage: None,
  )
}

fn candidate(index: Int) -> #(types.Candidate, provider.ChatResponse) {
  #(
    types.Candidate(index: index, text: "resposta " <> int.to_string(index)),
    response(index),
  )
}

fn certain(fault: String) -> decision.Answers {
  decision.Answers(
    yes: dict.from_list([#(fault, 1.0)]),
    choices: dict.new(),
    input_tokens: 0,
  )
}

fn clean() -> decision.Answers {
  decision.Answers(
    yes: dict.from_list([
      #("false_action", 0.0),
      #("invented_fact", 0.0),
      #("swapped_detail", 0.0),
      #("invented_mechanic", 0.0),
      #("bad_size_or_tone", 0.0),
    ]),
    choices: dict.new(),
    input_tokens: 0,
  )
}

/// A judge that reads the candidate's text and answers a fixed score for it.
fn judge_by_text(
  scores: List(#(String, Result(decision.Answers, decision.DecisionError))),
) -> actor.Judge {
  fn(_decider, _key, _questions, input) {
    case list.find(scores, fn(score) { string.contains(input, score.0) }) {
      Ok(score) -> score.1
      Error(Nil) -> Error(decision.BadResponse("sem nota para: " <> input))
    }
  }
}

/// The lowest risk wins, and the outcome carries the winner's own numbers.
pub fn the_lowest_risk_wins_test() {
  let judge =
    judge_by_text([
      #("resposta 0", Ok(certain("invented_fact"))),
      #("resposta 1", Ok(clean())),
      #("resposta 2", Ok(certain("false_action"))),
    ])
  let assert Ok(outcome) =
    actor.choose(
      [candidate(0), candidate(1), candidate(2)],
      0.15,
      2000,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      True,
    )
  outcome.winner.index |> should.equal(1)
  outcome.risk.total |> should.equal(0.0)
  outcome.chosen_by |> should.equal(types.LowestRisk)
  outcome.response.content |> should.equal("resposta 1")
}

/// A candidate the judge cannot score is left out, and the choice happens
/// between the ones that were judged.
pub fn a_candidate_the_judge_cannot_score_is_left_out_test() {
  let judge = fn(decider, _key, _questions, input) {
    case decider, string.contains(input, "resposta 1") {
      // The principal cannot score the second one; the reserve can score all.
      types.Principal, True -> Error(decision.TimedOut)
      types.Principal, False -> Ok(certain("invented_fact"))
      types.Reserve, _ -> Ok(clean())
    }
  }
  let assert Ok(outcome) =
    actor.choose(
      [candidate(0), candidate(1), candidate(2)],
      0.15,
      2000,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      True,
    )
  // The reserve judged all three, so the tie between them falls on the first.
  outcome.winner.index |> should.equal(0)
}

/// The reserve only exists to judge when the principal cannot: one failure of
/// the principal sends **all** the scores to the reserve, never a mix.
pub fn the_principal_failing_hands_every_score_to_the_reserve_test() {
  let asked = process.new_subject()
  let judge = fn(decider, _key, _questions, _input) {
    process.send(asked, decider)
    case decider {
      types.Principal ->
        Error(decision.HttpError(status: 429, summary: "calma"))
      types.Reserve -> Ok(clean())
    }
  }
  let assert Ok(_) =
    actor.choose(
      [candidate(0), candidate(1), candidate(2)],
      0.15,
      2000,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      True,
    )
  let deciders = [
    process.receive(asked, 2000),
    process.receive(asked, 2000),
    process.receive(asked, 2000),
    process.receive(asked, 2000),
    process.receive(asked, 2000),
    process.receive(asked, 2000),
  ]
  deciders
  |> list.filter(fn(answer) {
    let assert Ok(decider) = answer
    decider == types.Principal
  })
  |> list.length
  |> should.equal(3)
}

/// A principal that hangs spends its whole deadline, and the reserve still
/// gets its own: it is an alternative to the principal, not a continuation, and
/// a timeout of the principal is exactly the failure the reserve exists to
/// rescue (D9).
pub fn a_principal_that_times_out_leaves_the_reserve_its_own_deadline_test() {
  let stuck = process.new_subject()
  let judge = fn(
    decider: types.Decider,
    _key: String,
    _questions: List(decision.Question),
    _input: String,
  ) -> Result(decision.Answers, decision.DecisionError) {
    case decider {
      // Blocks past the deadline: the judgement of the principal never comes.
      types.Principal -> {
        let _ = process.receive(stuck, 3000)
        Ok(clean())
      }
      types.Reserve -> Ok(clean())
    }
  }
  let outcome =
    actor.choose(
      [candidate(0), candidate(1)],
      0.15,
      60,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      True,
    )
  let assert Ok(outcome) = outcome
  // The reserve judged, so there is an outcome; with a shared deadline it would
  // have been cut before it could answer.
  outcome.winner.index |> should.equal(0)
}

/// Without a reserve there is nobody to ask: a principal refused by admission
/// is a denial of the turn, not a judgement that failed on the provider — and
/// it is not a 502 either.
pub fn a_refused_principal_without_a_reserve_is_a_denial_test() {
  let judge = fn(
    _decider: types.Decider,
    _key: String,
    _questions: List(decision.Question),
    _input: String,
  ) -> Result(decision.Answers, decision.DecisionError) {
    Error(decision.Denied("sem orçamento"))
  }
  let assert Error(types.Denied(reasons)) =
    actor.choose(
      [candidate(0), candidate(1)],
      0.15,
      2000,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      False,
    )
  list.length(reasons) |> should.equal(2)
}

/// Both deciders failing leaves the turn with nothing judged: an explicit
/// failure, and no candidate delivered (PRD-D9).
pub fn both_deciders_failing_is_an_explicit_failure_test() {
  let judge = fn(_decider, _key, _questions, _input) {
    Error(decision.Blocked("filtro"))
  }
  let assert Error(types.JudgeFailed(reasons)) =
    actor.choose(
      [candidate(0), candidate(1), candidate(2)],
      0.15,
      2000,
      clock(),
      judge,
      fn(_decider, _key) { Nil },
      True,
    )
  list.length(reasons) |> should.equal(6)
}
