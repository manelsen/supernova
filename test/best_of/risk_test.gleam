//// The risk of a candidate (docs/rfc/RFC-best-of-3.md, 4): the probability
//// the judge gave to each fault, multiplied by the weight measured against
//// the Opus (docs/prd/PRD-best-of-3.md, 5).
////
//// Nothing here calls anything: the answers arrive, the risk comes out.

import gleam/dict
import gleam/list
import gleeunit/should
import supernova/best_of/pure
import supernova/decision/types as decision

fn answers(probabilities: List(#(String, Float))) -> decision.Answers {
  decision.Answers(
    yes: dict.from_list(probabilities),
    choices: dict.new(),
    input_tokens: 0,
  )
}

const faults = [
  #("false_action", 4.0),
  #("invented_fact", 3.0),
  #("swapped_detail", 2.5),
  #("invented_mechanic", 2.0),
  #("bad_size_or_tone", 1.0),
]

/// Every fault at zero except `fault`, which the judge is sure of.
fn sure_of(fault: String) -> decision.Answers {
  answers(
    list.map(faults, fn(pair) {
      #(pair.0, case pair.0 == fault {
        True -> 1.0
        False -> 0.0
      })
    }),
  )
}

/// A judge that is sure of a fault costs its weight, and nothing else: the
/// five weights of the PRD, read one by one. A weight quietly retuned, or one
/// of the five left out, shows up here.
pub fn a_certain_fault_costs_its_weight_test() {
  faults
  |> list.each(fn(fault) {
    pure.risk(sure_of(fault.0), pure.fidelity_weights()).total
    |> should.equal(fault.1)
  })
}

/// The five together, each with its own probability: the sum, and the
/// probability of each fault kept for whoever has to explain the score. The
/// numbers are exact in binary on purpose (1/2, 1/4…), so the assertion is
/// about the rule and not about rounding.
pub fn the_risk_is_the_weighted_sum_of_the_five_test() {
  let risk =
    pure.risk(
      answers([
        #("false_action", 0.5),
        #("invented_fact", 0.25),
        #("swapped_detail", 0.125),
        #("invented_mechanic", 0.0625),
        #("bad_size_or_tone", 0.0),
      ]),
      pure.fidelity_weights(),
    )
  risk.total |> should.equal(3.1875)
  risk.flags
  |> should.equal(
    dict.from_list([
      #("false_action", 0.5),
      #("invented_fact", 0.25),
      #("swapped_detail", 0.125),
      #("invented_mechanic", 0.0625),
      #("bad_size_or_tone", 0.0),
    ]),
  )
}

/// A question the judge did not answer counts as the worst case, never as
/// zero: an unanswered fault that costed nothing would make the candidate
/// that dodged a question win. And an answer nobody weighted changes nothing.
pub fn a_missing_answer_counts_as_the_worst_test() {
  let risk =
    pure.risk(
      answers([#("false_action", 0.0), #("outra_coisa", 0.9)]),
      pure.fidelity_weights(),
    )
  // The four unanswered ones at 1.0: 3 + 2,5 + 2 + 1.
  risk.total |> should.equal(8.5)
  risk.flags
  |> should.equal(
    dict.from_list([
      #("false_action", 0.0),
      #("invented_fact", 1.0),
      #("swapped_detail", 1.0),
      #("invented_mechanic", 1.0),
      #("bad_size_or_tone", 1.0),
    ]),
  )
}
