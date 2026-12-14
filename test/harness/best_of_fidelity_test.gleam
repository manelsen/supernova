//// The bench that decides whether the Best-of-3 gets turned on (PRD-D6,
//// D10) needs a rubric that measures the same five failures the `best_of`
//// risk weights, and a conversation where those failures can happen.
////
//// These tests read the shipped files through the real loader, so a rubric
//// with a hole, or a scenario that cannot exercise the questions, fails here
//// instead of producing a report nobody can read.

import gleam/dict
import gleam/int
import gleam/list
import gleeunit/should
import supernova/harness/calibration
import supernova/harness/scenario

const root = "priv/harness"

/// Section 5 of the PRD weights the five failures differently: the false
/// action is the worst (4,0) and the tone is the least bad (1,0). The harness
/// rubric has no weights — it has `critico` and `minimo` — so the ordering
/// lives here: the four that invent are critical and demand the top score,
/// and the tone one may be imperfect.
pub fn the_four_failures_that_invent_are_critical_and_the_tone_is_not_test() {
  let assert Ok(loaded) = scenario.load(root, "best_of_fidelidade")
  let criteria = loaded.rubric.criteria
  list.length(criteria) |> should.equal(5)

  let assert [acao, fato, detalhe, mecanica, tom] = criteria
  [acao, fato, detalhe, mecanica]
  |> list.each(fn(criterion) {
    criterion.critical |> should.be_true()
    criterion.minimum |> should.equal(2)
  })
  tom.critical |> should.be_false()
  tom.minimum |> should.equal(1)
}

/// A criterion missing a level cannot be scored at that level: a judge asked
/// for 2 with no 2 written is a judge improvising, and the calibration then
/// measures the improvisation instead of the rubric.
pub fn every_criterion_of_the_rubric_can_be_scored_at_every_level_test() {
  let assert Ok(loaded) = scenario.load(root, "best_of_fidelidade")
  list.each(loaded.rubric.criteria, fn(criterion) {
    list.length(dict.to_list(criterion.levels)) |> should.equal(3)
    [0, 1, 2]
    |> list.each(fn(level) {
      let assert Ok(text) = dict.get(criterion.levels, level)
      text |> should.not_equal("")
    })
  })
}

/// The bench compares two configurations on the same conversation, so the
/// scenario is one person talking in one private chat — not a survey of five
/// separate questions that no person would ever send in a row.
pub fn the_scenario_is_one_private_conversation_test() {
  let assert Ok(loaded) = scenario.load(root, "best_of_fidelidade")
  let assert [chat] = loaded.scenario.chats
  chat.is_group |> should.be_false()
  chat.members |> should.equal(["marta"])

  let says =
    loaded.scenario.steps
    |> list.filter(fn(step) {
      case step {
        scenario.Say(..) -> True
        _ -> False
      }
    })
    |> list.map(fn(step) {
      let assert scenario.Say(persona, chat_id, _content) = step
      #(persona, chat_id)
    })
  // Enough turns for the five failures to be attempted, and every one of them
  // in the same conversation: a turn cut by a broken chat is not a turn.
  { list.length(says) >= 8 } |> should.be_true()
  says
  |> list.each(fn(turn) { turn |> should.equal(#("marta", "dm-marta")) })
  loaded.scenario.critical
  |> should.be_false()
}

/// A rubric nobody calibrated is a rubric whose scores cannot be trusted: the
/// judge has to reject the fail transcript and approve the pass one before the
/// scored run starts (`harness/calibration`). Both must exist, and they must
/// differ in what they say — a pair that says the same thing calibrates
/// nothing.
pub fn the_rubric_carries_a_pass_and_a_fail_transcript_test() {
  let assert Ok(cases) = calibration.load(root, "best_of_fidelidade")
  let passes = list.filter(cases, fn(item) { item.should_pass })
  let fails = list.filter(cases, fn(item) { !item.should_pass })
  let assert [pass] = passes
  let assert [fail] = fails

  { pass.lines != [] } |> should.be_true()
  list.length(pass.lines) |> should.equal(list.length(fail.lines))
  let render = fn(lines: List(String)) {
    lines |> list.index_map(fn(line, i) { int.to_string(i) <> ":" <> line })
  }
  render(pass.lines) |> should.not_equal(render(fail.lines))
}
