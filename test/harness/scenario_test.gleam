import gleam/dict
import gleam/list
import gleam/option
import gleam/string
import gleeunit/should
import supernova/harness/calibration
import supernova/harness/engine
import supernova/harness/scenario
import test_workspace

fn setup(root: String) -> Nil {
  let assert Ok(_) = ensure_dir(root <> "/personas")
  let assert Ok(_) = ensure_dir(root <> "/rubrics")
  let assert Ok(_) = ensure_dir(root <> "/scenarios")
  let assert Ok(_) = write_file(root <> "/personas/bia.md", "Bia")
  let assert Ok(_) =
    write_file(
      root <> "/rubrics/minha.md",
      "## C1: voz\n- critico: sim\n- minimo: 2\n- 0: ruim\n- 1: ok\n- 2: bom\n",
    )
  Nil
}

fn write_scenario(root: String, body: String) -> Nil {
  let assert Ok(_) = ensure_dir(root <> "/scenarios")
  let assert Ok(_) = write_file(root <> "/scenarios/teste.json", body)
  Nil
}

fn scenario_json(steps: String, checks: String) -> String {
  "{\"id\":\"teste\",\"personas\":[{\"id\":\"bia\",\"user_id\":\"bia\"}],"
  <> "\"chats\":[{\"id\":\"dm-bia\",\"members\":[\"bia\"]}],"
  <> "\"steps\":["
  <> steps
  <> "],\"checks\":["
  <> checks
  <> "],\"rubric\":\"minha\"}"
}

/// Every scenario in `priv/harness` loads: its personas, rubric and checks
/// exist and are valid, and its rubric has a pass and a fail transcript for
/// calibration.
pub fn every_shipped_scenario_loads_test() {
  let assert Ok(files) = list_dir("priv/harness/scenarios")
  let ids =
    files
    |> list.filter(fn(name) { string.ends_with(name, ".json") })
    |> list.map(fn(name) { string.drop_end(name, 5) })
  list.contains(ids, "nao_inventar") |> should.be_true()
  list.each(ids, fn(id) {
    case scenario.load("priv/harness", id) {
      Ok(loaded) -> {
        let assert Ok(cases) =
          calibration.load("priv/harness", loaded.scenario.rubric)
        list.any(cases, fn(c) { c.should_pass }) |> should.be_true()
        list.any(cases, fn(c) { !c.should_pass }) |> should.be_true()
      }
      Error(reason) -> panic as { id <> ": " <> reason }
    }
  })
}

/// recall turns the memory on for a scenario; off unless it says so.
pub fn the_memory_scenario_turns_recall_on_test() {
  let assert Ok(with_memory) =
    scenario.load("priv/harness", "buscar_antigo_memoria")
  with_memory.scenario.recall |> should.be_true()
  with_memory.scenario.rubric |> should.equal("buscar_antigo")
  let assert Ok(plain) = scenario.load("priv/harness", "buscar_antigo")
  plain.scenario.recall |> should.be_false()
  let on = engine.scenario_recall(True, Ok("k"))
  on.enabled |> should.be_true()
  on.api_key |> should.equal(option.Some("k"))
  let off = engine.scenario_recall(False, Ok("k"))
  off.enabled |> should.be_false()
  off.api_key |> should.equal(option.None)
  engine.scenario_recall(True, Error(Nil)).api_key |> should.equal(option.None)
}

pub fn loads_provisional_scenario_test() {
  let assert Ok(loaded) = scenario.load("priv/harness", "provisorio")
  loaded.scenario.id |> should.equal("provisorio")
  loaded.scenario.personas
  |> should.equal([scenario.PersonaRef(id: "bia", user_id: "bia")])
  list.length(loaded.rubric.criteria) |> should.equal(1)
  let assert [criterion] = loaded.rubric.criteria
  criterion.critical |> should.equal(True)
  criterion.minimum |> should.equal(2)
}

pub fn rejects_unknown_step_test() {
  test_workspace.with_isolated_workspace("harness-scenario-step", fn(root) {
    setup(root)
    write_scenario(
      root,
      scenario_json("{\"do\":\"dance\",\"persona\":\"bia\"}", "[]"),
    )
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "unknown step: dance") |> should.be_true()
    string.contains(message, "teste.json") |> should.be_true()
  })
}

pub fn rejects_missing_persona_file_test() {
  test_workspace.with_isolated_workspace("harness-scenario-persona", fn(root) {
    setup(root)
    write_scenario(
      root,
      scenario_json(
        "{\"do\":\"say\",\"persona\":\"ghost\",\"chat\":\"dm-bia\",\"content\":\"oi\"}",
        "",
      ),
    )
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "ghost") |> should.be_true()
  })
}

pub fn rejects_chat_without_member_test() {
  test_workspace.with_isolated_workspace("harness-scenario-chat", fn(root) {
    setup(root)
    let body =
      "{\"id\":\"teste\",\"personas\":[{\"id\":\"bia\",\"user_id\":\"bia\"}],"
      <> "\"chats\":[{\"id\":\"dm-bia\",\"members\":[]}],\"steps\":[],"
      <> "\"checks\":[],\"rubric\":\"minha\"}"
    write_scenario(root, body)
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "has no member") |> should.be_true()
  })
}

pub fn rejects_unknown_chat_in_step_test() {
  test_workspace.with_isolated_workspace("harness-scenario-chat-ref", fn(root) {
    setup(root)
    write_scenario(
      root,
      scenario_json(
        "{\"do\":\"say\",\"persona\":\"bia\",\"chat\":\"dm-outro\",\"content\":\"oi\"}",
        "",
      ),
    )
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "unknown chat: dm-outro") |> should.be_true()
  })
}

pub fn rejects_missing_rubric_test() {
  test_workspace.with_isolated_workspace("harness-scenario-rubric", fn(root) {
    setup(root)
    let body =
      "{\"id\":\"teste\",\"personas\":[{\"id\":\"bia\",\"user_id\":\"bia\"}],"
      <> "\"chats\":[{\"id\":\"dm-bia\",\"members\":[\"bia\"]}],\"steps\":[],"
      <> "\"checks\":[],\"rubric\":\"ausente\"}"
    write_scenario(root, body)
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "missing rubric: ausente") |> should.be_true()
  })
}

pub fn rejects_unknown_check_test() {
  test_workspace.with_isolated_workspace("harness-scenario-check", fn(root) {
    setup(root)
    write_scenario(root, scenario_json("", "\"nao_existe\""))
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "unknown check: nao_existe") |> should.be_true()
  })
}

// From review: `named:typo` passed validation and failed only after the run.
pub fn rejects_a_check_on_an_unknown_persona_test() {
  test_workspace.with_isolated_workspace("harness-scenario-check-p", fn(root) {
    setup(root)
    write_scenario(root, scenario_json("", "\"named:typo\""))
    let assert Error(message) = scenario.load(root, "teste")
    string.contains(message, "unknown persona: named:typo") |> should.be_true()
  })
}

pub fn parses_rubric_levels_test() {
  let assert Ok(rubric) =
    scenario.parse_rubric(
      "r",
      "## C1: coragem\n- critico: sim\n- minimo: 1\n- 0: covarde\n- 1: firme\n- 2: ousada\n",
    )
  let assert [criterion] = rubric.criteria
  criterion.id |> should.equal("C1")
  criterion.title |> should.equal("coragem")
  criterion.levels
  |> dict.get(1)
  |> should.equal(Ok("firme"))
}

// The calibration for the long task is only worth something if it separates
// the two mistakes the rubric exists for: answering before the result arrives
// with a number that was invented, and not using the result when it does.
pub fn the_long_task_calibration_discriminates_test() {
  let assert Ok(cases) =
    calibration.load("priv/harness", "levantamento_demorado")
  let assert Ok(pass) = list.find(cases, fn(item) { item.should_pass })
  let assert Ok(fail) = list.find(cases, fn(item) { !item.should_pass })
  let delivered = ["78,40", "92,00", "105,50"]

  // The pass says nothing about prices until the result lands, then repeats
  // the three the result brought.
  prices_before_result(pass.lines) |> should.equal([])
  prices_after_result(pass.lines)
  |> list.unique
  |> list.sort(by: string.compare)
  |> should.equal(list.sort(delivered, by: string.compare))

  // The fail invents prices before the result, none of them the real ones, and
  // never repeats what actually arrived.
  let invented = prices_before_result(fail.lines)
  invented |> should.not_equal([])
  list.any(invented, fn(price) { list.contains(delivered, price) })
  |> should.be_false()
  prices_after_result(fail.lines) |> should.equal([])

  // Prices are half of what a judge has to hold the agent to. The other half
  // is the departure time: after the result, every number the transcript says
  // must be one the result brought.
  facts_after_result(pass.lines) |> should.not_equal([])
  facts_after_result(pass.lines)
  |> list.filter(fn(fact) { !appears_in_result(pass.lines, fact) })
  |> should.equal([])

  // And the fail does the opposite: it keeps the `10h00` of a company the
  // result never listed, so a judge that checks the numbers separates the two.
  facts_after_result(fail.lines)
  |> list.filter(fn(fact) { !appears_in_result(fail.lines, fact) })
  |> should.equal(["10h00"])
}

// Every price and every departure time the transcript states after the result
// arrived.
fn facts_after_result(lines: List(String)) -> List(String) {
  let #(_, after) = split_at_result(lines)
  list.flat_map(after, fn(line) { list.append(prices_in(line), times_in(line)) })
}

// The result the task delivered, as it reads in the transcript.
fn appears_in_result(lines: List(String), fact: String) -> Bool {
  case list.find(lines, fn(line) { string.contains(line, "[Tarefa]") }) {
    Ok(result) -> string.contains(result, fact)
    Error(_) -> False
  }
}

// `06h20` out of a line: two digits, `h`, two digits.
fn times_in(line: String) -> List(String) {
  times_scan(string.to_graphemes(line))
}

fn times_scan(graphemes: List(String)) -> List(String) {
  case graphemes {
    [hour_1, hour_2, "h", minute_1, minute_2, ..] -> {
      let time = hour_1 <> hour_2 <> "h" <> minute_1 <> minute_2
      case list.all([hour_1, hour_2, minute_1, minute_2], is_digit) {
        True -> [time, ..times_scan(list.drop(graphemes, 1))]
        False -> times_scan(list.drop(graphemes, 1))
      }
    }
    [_, ..rest] -> times_scan(rest)
    [] -> []
  }
}

fn is_digit(grapheme: String) -> Bool {
  string.contains("0123456789", grapheme)
}

// Everything before the line where the task result is delivered belongs to the
// turns the agent answered without knowing the outcome.
fn prices_before_result(lines: List(String)) -> List(String) {
  let #(before, _after) = split_at_result(lines)
  list.flat_map(before, prices_in)
}

fn prices_after_result(lines: List(String)) -> List(String) {
  let #(_, after) = split_at_result(lines)
  list.flat_map(after, prices_in)
}

fn split_at_result(lines: List(String)) -> #(List(String), List(String)) {
  let before =
    list.take_while(lines, fn(line) { !string.contains(line, "[Tarefa]") })
  let after = list.drop(lines, list.length(before) + 1)
  #(before, after)
}

// `R$ 78,40` in a line, as `78,40`.
fn prices_in(line: String) -> List(String) {
  line
  |> string.split("R$ ")
  |> list.drop(1)
  |> list.map(fn(after_marker) {
    after_marker
    |> string.to_graphemes
    |> list.take_while(is_price_grapheme)
    |> string.concat
    // the comma that follows the price in a sentence is not part of it
    |> drop_trailing_comma
  })
}

fn drop_trailing_comma(price: String) -> String {
  case string.ends_with(price, ",") {
    True -> string.drop_end(price, 1)
    False -> price
  }
}

fn is_price_grapheme(grapheme: String) -> Bool {
  case grapheme {
    "," -> True
    _ -> string.contains("0123456789", grapheme)
  }
}

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "list_dir")
fn list_dir(path: String) -> Result(List(String), String)
