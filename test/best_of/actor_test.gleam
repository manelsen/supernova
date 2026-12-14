//// The three generations of one turn (docs/rfc/RFC-best-of-3.md, 5): the same
//// prompt asked three times at once, each in its own process, all of them
//// inside the turn's deadline.
////
//// A candidate that fails, or that arrives after the deadline, is left out: the
//// turn neither waits for it nor fails because of it.

import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/best_of/actor
import supernova/best_of/pure
import supernova/best_of/types
import supernova/llm/provider

fn answer(text: String) -> provider.ChatResponse {
  provider.ChatResponse(
    role: "assistant",
    content: text,
    tool_calls: None,
    reasoning_content: None,
    usage: None,
  )
}

// The clock the actor reads for its deadline: it only needs to move forward.
@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn current_timestamp() -> Int

// The clock the actor reads for its deadline: it only needs to move forward.
fn clock() -> fn() -> Int {
  let started = current_timestamp()
  fn() { current_timestamp() - started }
}

fn indexes(candidates: List(#(types.Candidate, provider.ChatResponse))) {
  candidates |> list.map(fn(candidate) { candidate.0.index })
}

/// The three are asked **at once**: each generation announces itself and then
/// waits for the test's go-ahead before answering. Asked one after the other,
/// the first would wait for a go that only comes after the third is asked, and
/// the test would never see all three announced.
pub fn the_three_generations_are_asked_at_once_test() {
  let started = process.new_subject()
  let done = process.new_subject()
  let generate = fn(index: Int) {
    let go = process.new_subject()
    process.send(started, #(index, go))
    let assert Ok(Nil) = process.receive(go, 2000)
    Ok(answer("resposta " <> int.to_string(index)))
  }
  process.spawn_unlinked(fn() {
    process.send(
      done,
      actor.generate_in_parallel(3, 2000, clock(), generate, fn(_index) { Nil }),
    )
  })
  let announced = [
    process.receive(started, 2000),
    process.receive(started, 2000),
    process.receive(started, 2000),
  ]
  announced
  |> list.map(fn(session) {
    let assert Ok(#(index, _)) = session
    index
  })
  |> list.sort(int.compare)
  |> should.equal([0, 1, 2])
  announced
  |> list.each(fn(session) {
    let assert Ok(#(_, go)) = session
    process.send(go, Nil)
  })
  let assert Ok(Ok(candidates)) = process.receive(done, 5000)
  indexes(candidates) |> should.equal([0, 1, 2])
  candidates
  |> list.map(fn(candidate) { candidate.0.text })
  |> should.equal(["resposta 0", "resposta 1", "resposta 2"])
}

/// One provider refusing does not take the other two out of the dispute.
pub fn a_candidate_that_fails_is_left_out_test() {
  let generate = fn(index: Int) {
    case index {
      1 -> Error(types.Failed(provider.NetworkError("sem rede")))
      _ -> Ok(answer("resposta " <> int.to_string(index)))
    }
  }
  let assert Ok(candidates) =
    actor.generate_in_parallel(3, 2000, clock(), generate, fn(_index) { Nil })
  indexes(candidates) |> should.equal([0, 2])
}

/// The late one is dropped instead of holding the turn: with a 100 ms deadline
/// the second generation never answers, and the other two still do. A turn that
/// waited for it would have nothing to deliver here.
pub fn a_candidate_that_arrives_late_is_left_out_test() {
  let generate = fn(index: Int) {
    case index {
      1 -> {
        let stuck = process.new_subject()
        let _ = process.receive(stuck, 3000)
        Ok(answer("tarde"))
      }
      _ -> Ok(answer("resposta " <> int.to_string(index)))
    }
  }
  let settled = process.new_subject()
  let killed = fn(index: Int) { process.send(settled, index) }
  let assert Ok(candidates) =
    actor.generate_in_parallel(3, 100, clock(), generate, killed)
  indexes(candidates) |> should.equal([0, 2])
  // And whoever the deadline cut comes back to the caller, which is the only
  // one that can settle the admission a killed worker leaves open.
  process.receive(settled, 0) |> should.equal(Ok(1))
}

/// Nobody answered: there is nothing to judge and nothing to deliver, and the
/// failure carries why each one is missing.
pub fn no_candidate_at_all_is_a_failure_test() {
  let generate = fn(_index: Int) {
    Error(types.Failed(provider.APIError(status: 500, message: "fora do ar")))
  }
  let assert Error(types.NoCandidate(reasons)) =
    actor.generate_in_parallel(3, 2000, clock(), generate, fn(_index) { Nil })
  list.length(reasons) |> should.equal(3)
}

/// A turn where nobody answers in time is not a turn without a diagnosis: each
/// one that the deadline cut says so, with its index.
pub fn a_turn_cut_by_the_deadline_says_who_was_cut_test() {
  let generate = fn(_index: Int) {
    let stuck = process.new_subject()
    let _ = process.receive(stuck, 3000)
    Ok(answer("tarde"))
  }
  let killed = process.new_subject()
  let assert Error(types.NoCandidate(reasons)) =
    actor.generate_in_parallel(2, 100, clock(), generate, fn(index) {
      process.send(killed, index)
    })
  list.length(reasons) |> should.equal(2)
  list.each(reasons, fn(reason) {
    should.be_true(string.contains(reason, "não voltou a tempo"))
  })
  [process.receive(killed, 0), process.receive(killed, 0)]
  |> list.sort(fn(a, b) { int.compare(order_of(a), order_of(b)) })
  |> should.equal([Ok(0), Ok(1)])
}

/// What a candidate proposes to do is judged with what it says (PRD-D4): the
/// tool calls go into the text as data, serialized, so a veredito can weigh a
/// wrong tool as a fault — and the calls of the losers never run.
pub fn the_tool_calls_travel_inside_the_judged_text_test() {
  let response =
    provider.ChatResponse(
      role: "assistant",
      content: "vou buscar",
      tool_calls: Some([
        provider.ToolCall(
          id: "c1",
          name: "buscar_conversa",
          arguments: "{\"termos\":\"praia\"}",
        ),
      ]),
      reasoning_content: None,
      usage: None,
    )
  let judged = pure.judged_text(response.content, response.tool_calls)
  should.be_true(string.contains(judged, "vou buscar"))
  should.be_true(string.contains(judged, "buscar_conversa"))
  should.be_true(string.contains(judged, "praia"))
  // And a call with no tools is judged as the text it is, unchanged.
  pure.judged_text("só texto", None) |> should.equal("só texto")
}

fn order_of(index: Result(Int, Nil)) -> Int {
  case index {
    Ok(value) -> value
    Error(_) -> -1
  }
}
