//// The choice (docs/rfc/RFC-best-of-3.md, 4): the lowest risk wins, a margin
//// under 0,15 asks for a tie-break, and the tie-break asks the judge twice, in
//// both orders, so position bias cancels (PRD-D8).

import gleam/dict
import gleam/float
import gleam/list
import gleam/string
import gleeunit/should
import supernova/best_of/pure
import supernova/best_of/types
import supernova/decision/client
import supernova/decision/pure as port
import supernova/decision/types as decision

fn candidate(index: Int, text: String) -> types.Candidate {
  types.Candidate(index: index, text: text)
}

fn with(total: Float) -> types.Risk {
  types.Risk(total: total, flags: dict.new())
}

/// The lowest risk wins, and it comes back with its own risk: whoever has to
/// justify the choice needs the number, not only the text.
pub fn the_lowest_risk_wins_test() {
  let assert Ok(#(winner, risk)) =
    pure.winner([
      #(candidate(0, "primeira"), with(1.25)),
      #(candidate(1, "segunda"), with(0.5)),
      #(candidate(2, "terceira"), with(3.0)),
    ])
  winner.index |> should.equal(1)
  winner.text |> should.equal("segunda")
  risk.total |> should.equal(0.5)
}

/// Two candidates that risk exactly the same: the one that started first
/// wins, whatever order the list came in, so the result never depends on the
/// sort of the day.
pub fn an_exact_tie_goes_to_the_first_started_test() {
  let assert Ok(#(winner, _)) =
    pure.winner([
      #(candidate(2, "terceira"), with(1.0)),
      #(candidate(0, "primeira"), with(1.0)),
    ])
  winner.index |> should.equal(0)
  let assert Ok(#(winner, _)) =
    pure.winner([
      #(candidate(0, "primeira"), with(1.0)),
      #(candidate(2, "terceira"), with(1.0)),
    ])
  winner.index |> should.equal(0)
}

/// Nobody judged: there is no winner to deliver.
pub fn no_candidate_is_no_winner_test() {
  pure.winner([]) |> should.equal(Error(Nil))
}

/// The margin of D8, read as the decision wrote it: strictly less than 0,15
/// asks for the tie-break, and exactly 0,15 does not. At 0 the tie-break is
/// off, because no risk is negative.
pub fn only_a_margin_under_the_threshold_asks_for_a_tie_break_test() {
  let margin = 0.15
  let at = fn(first: Float, second: Float, margin: Float) {
    pure.needs_tie_break(with(first), with(second), margin)
  }
  at(0.0, 0.1, margin) |> should.be_true()
  at(0.0, 0.125, margin) |> should.be_true()
  at(0.0, 0.15, margin) |> should.be_false()
  at(0.0, 0.25, margin) |> should.be_false()
  // Order does not matter: the two lowest arrive in whichever order.
  at(0.1, 0.0, margin) |> should.be_true()
  // And it holds for the risks a judge actually produces, not only for a zero
  // baseline: `1,15 - 1,0` in binary is 0,1499999999999999, and a margin read
  // in raw floats would break a tie that D8 says must not be broken.
  at(1.0, 1.15, margin) |> should.be_false()
  at(1.15, 1.0, margin) |> should.be_false()
  at(1.125, 1.0, margin) |> should.be_true()
  // A difference that is really below the threshold, by less than a rounding
  // step: 0,1497 is strictly less than 0,15, so D8 asks for the tie-break.
  // Only the float error is absorbed, never a real margin.
  at(0.0, 0.1497, margin) |> should.be_true()
  // `margin: 0` turns the tie-break off.
  at(0.0, 0.1, 0.0) |> should.be_false()
}

// A judge with no preference at all: whatever sits in the first position is
// the better one, with `probability`. This is position bias in its purest
// form.
fn biased(probability: Float) -> decision.Transport {
  fn(_url, _headers, _body) { Ok(#(200, answer_body(probability))) }
}

// A judge with a real preference: `preferred` reads better than `other`,
// answering `front` when it sits in front and `behind` when it sits behind.
// The answer is read from the request itself — nobody shares a mailbox across
// processes.
fn judge(
  preferred: String,
  other: String,
  front: Float,
  behind: Float,
) -> decision.Transport {
  fn(_url, _headers, body) {
    let probability = case sits_in_front(preferred, other, body) {
      True -> front
      False -> behind
    }
    Ok(#(200, answer_body(probability)))
  }
}

fn sits_in_front(preferred: String, other: String, body: String) -> Bool {
  case string.split(body, preferred) {
    [_, after] -> string.contains(after, other)
    _ -> False
  }
}

// A judge that answers only the call where `first` sits in front: the other
// order comes back as a 200 with no choice at all, which is what a dropped key
// looks like from here.
fn answers_only_in_front(
  first_text: String,
  second_text: String,
  probability: Float,
) -> decision.Transport {
  fn(_url, _headers, body) {
    case sits_in_front(first_text, second_text, body) {
      True -> Ok(#(200, answer_body(probability)))
      False -> Ok(#(200, "{\"answers\":{}}"))
    }
  }
}

fn answer_body(first: Float) -> String {
  "{\"answers\":{\""
  <> pure.tie_break_key
  <> "\":{\"type\":\"choice\",\"probabilities\":{\""
  <> pure.first_option
  <> "\":"
  <> float.to_string(first)
  <> ",\""
  <> pure.second_option
  <> "\":"
  <> float.to_string(1.0 -. first)
  <> "}}}}"
}

fn ask(transport: decision.Transport, texts: List(String)) -> decision.Answers {
  let assert Ok(answers) =
    client.decide(
      transport,
      port.endpoint(decision.Perplexity, "segredo"),
      string.join(texts, "\n"),
      [pure.tie_break_question()],
      1000,
    )
  answers
}

/// A judge that always prefers the answer in the first position says 0,9 both
/// times. Averaged over the two orders that bias cancels exactly to 0,5, and
/// the tie falls on the first candidate: the choice does not depend on the
/// order the candidates were drawn in.
pub fn the_tie_break_cancels_a_judge_that_prefers_the_first_position_test() {
  let first = candidate(0, "primeira")
  let second = candidate(1, "segunda")
  // Every strength of the same bias, including the ones whose arithmetic does
  // not land exactly on a half in binary (0,1 and 0,3 do not in decimal): the
  // comparison is between the two probabilities themselves, so the cancelled
  // bias lands on the tie whatever the numbers are.
  list.each([0.1, 0.3, 0.7, 0.9], fn(probability) {
    let transport = biased(probability)
    let forward = ask(transport, [first.text, second.text])
    let reverse = ask(transport, [second.text, first.text])
    pure.tie_break(first, second, forward, reverse)
    |> should.equal(first)
  })
}

/// A judge that really prefers the second answer says 0,2 with it in front and
/// 0,8 with it behind: the average is 0,2 and the second candidate wins. One
/// answer alone could not tell this apart from position bias.
pub fn the_tie_break_reads_both_orders_and_picks_the_preferred_test() {
  let first = candidate(0, "primeira")
  let second = candidate(1, "segunda")
  let transport = judge(second.text, first.text, 0.8, 0.2)
  let forward = ask(transport, [first.text, second.text])
  let reverse = ask(transport, [second.text, first.text])
  pure.tie_break(first, second, forward, reverse)
  |> should.equal(second)
}

/// One order answering and the other not is not half a decision: with a single
/// order the bias has nothing to cancel against, so the tie stands and falls on
/// the first candidate. A biased judge that prefers the front would otherwise
/// win the tie-break with a 0,1 that only one of the two calls ever gave.
pub fn a_tie_break_with_one_order_missing_goes_to_the_first_test() {
  let first = candidate(0, "primeira")
  let second = candidate(1, "segunda")
  let transport = answers_only_in_front(first.text, second.text, 0.1)
  let forward = ask(transport, [first.text, second.text])
  let reverse = ask(transport, [second.text, first.text])
  pure.tie_break(first, second, forward, reverse)
  |> should.equal(first)
}

/// And a judge that does not answer leaves the tie-break undecided, which
/// falls on the first candidate instead of on a silent coin toss.
pub fn an_unanswered_tie_break_goes_to_the_first_test() {
  let first = candidate(0, "primeira")
  let second = candidate(1, "segunda")
  let silent =
    decision.Answers(yes: dict.new(), choices: dict.new(), input_tokens: 0)
  pure.tie_break(first, second, silent, silent) |> should.equal(first)
}

/// The question the judge is asked carries the defense phrase like every other
/// question of this PRD, and its two options are the two positions — never the
/// candidates' names, so the caller cannot leak one into the other.
pub fn the_tie_break_question_is_a_closed_choice_with_the_defense_test() {
  let question = pure.tie_break_question()
  let assert decision.Choice(key, instructions, options) = question
  key |> should.equal(pure.tie_break_key)
  instructions |> string.starts_with(port.defense) |> should.be_true()
  options
  |> should.equal([
    #(pure.first_option, "The first answer"),
    #(pure.second_option, "The second answer"),
  ])
}
