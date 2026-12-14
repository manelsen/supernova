//// The judgement itself: how much each candidate risks
//// (docs/rfc/RFC-best-of-3.md, 4).
////
//// Pure: the answers arrive from `decision/client`, and everything that
//// decides between candidates happens here, where a test can hold it.

import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import supernova/best_of/types
import supernova/decision/pure as port
import supernova/decision/types as decision
import supernova/llm/provider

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

/// The lowest risk wins — and with equal risks, the candidate that started
/// first: `index` is the order the generations began in, not the position in a
/// list, so the answer never depends on how the caller sorted them.
pub fn winner(
  candidates: List(#(types.Candidate, types.Risk)),
) -> Result(#(types.Candidate, types.Risk), Nil) {
  candidates |> ranking |> list.first
}

/// The candidates from the lowest risk up, with `index` settling equal risks:
/// the turn reads the two first, and whoever came in third is out of the
/// dispute without further ceremony.
pub fn ranking(
  candidates: List(#(types.Candidate, types.Risk)),
) -> List(#(types.Candidate, types.Risk)) {
  list.sort(candidates, fn(a, b) {
    case float.compare(a.1.total, b.1.total) {
      order.Lt -> order.Lt
      order.Gt -> order.Gt
      order.Eq -> int.compare(a.0.index, b.0.index)
    }
  })
}

/// What absorbs the floating point error of a subtraction, and nothing else: a
/// billionth of a risk point.
///
/// Risks are sums of probabilities times weights, so a difference that is 0,15
/// in decimal can come out one bit under (`1,15 - 1,0` is 0,1499999999999999)
/// and break a tie D8 says must not be broken. A grid of thousandths would fix
/// that by moving the threshold: a real 0,1497 would round to 0,15 and stop
/// asking for a tie-break D8 grants. The judge's own precision is a thousandth
/// at best, so a billionth absorbs the arithmetic and leaves the decision where
/// D8 put it.
const margin_epsilon = 0.000000001

/// Whether the two lowest are too close to call (PRD-D8): strictly less than
/// `margin`, so exactly 0,15 does not ask for the tie-break, and `margin: 0`
/// turns it off, because no risk is negative. The difference is taken both
/// ways, so the caller may hand the two in any order, and `margin_epsilon`
/// keeps the arithmetic from moving the threshold.
pub fn needs_tie_break(
  first: types.Risk,
  second: types.Risk,
  margin: Float,
) -> Bool {
  let difference = float.absolute_value(second.total -. first.total)
  difference <. margin -. margin_epsilon
}

/// The key of the binary choice the tie-break asks.
pub const tie_break_key = "better"

/// The two options are positions, never names: the caller puts the first
/// candidate's text in front and the second's behind, and the answer says
/// which position read better.
pub const first_option = "first"

pub const second_option = "second"

/// The tie-break's question, with the defense phrase prefixed here so no
/// caller has to remember it (PRD-D3).
pub fn tie_break_question() -> decision.Question {
  decision.Choice(
    tie_break_key,
    port.defense
      <> " Which of the two answers, the first or the second, is the more faithful one?",
    [#(first_option, "The first answer"), #(second_option, "The second answer")],
  )
}

/// Who wins when the two lowest risk the same, or nearly: the judge is asked
/// in both orders — `forward` with `first` in front, `reverse` with `second` —
/// and the two probabilities of the first position are averaged against each
/// other, which is what cancels position bias. An exact tie after the average
/// falls on `first`, so the result is deterministic; an unanswered question
/// falls there too, instead of on a silent coin toss.
pub fn tie_break(
  first: types.Candidate,
  second: types.Candidate,
  forward: decision.Answers,
  reverse: decision.Answers,
) -> types.Candidate {
  // The average of the two orders is `(in front + (1 - behind)) / 2`, and
  // asking whether that is below one half is asking whether the first position
  // scored worse in front than it did behind: `front < behind`. Comparing the
  // two probabilities directly says the same thing without a sum and two
  // halvings, so no rounding can move a cancelled bias off the tie.
  case probability_of(forward), probability_of(reverse) {
    Ok(front), Ok(behind) ->
      case front <. behind {
        True -> second
        False -> first
      }
    // One order answering and the other not is not half a decision: with a
    // single order the bias has nothing to cancel against, so the tie stands
    // and falls on the first candidate, as an unanswered tie-break does.
    _, _ -> first
  }
}

fn probability_of(answers: decision.Answers) -> Result(Float, Nil) {
  use probabilities <- result.try(dict.get(answers.choices, tie_break_key))
  dict.get(probabilities, first_option)
}

/// What the judge reads of a candidate: the text as the person would receive
/// it, and, serialized as data, the tool calls it proposes (PRD-D4). The
/// judge cannot weigh a wrong tool it never sees, and the calls stay text —
/// nothing here executes anything.
pub fn judged_text(
  content: String,
  tool_calls: Option(List(provider.ToolCall)),
) -> String {
  case tool_calls {
    None -> content
    Some([]) -> content
    Some(calls) ->
      content <> "\n\n" <> string.join(list.map(calls, call_line), "\n")
  }
}

/// One tool call, in the shape a judge can read: name and arguments, nothing
/// else.
fn call_line(call: provider.ToolCall) -> String {
  "[ferramenta] " <> call.name <> " " <> call.arguments
}
