//// The purity and dependency verifier (PRD Hexagonal, E1-02), on made-up
//// modules. The check of the real `src/` is in `hexagonal_test`.

import architecture/hexagonal.{Impura, Porta, SemCamada, Seta}
import gleeunit/should

const puros = ["calc_ffi:double"]

fn impuras(modulos: List(#(String, String))) -> List(#(String, String)) {
  hexagonal.impuras(modulos, puros)
  |> hexagonal.nomes
}

pub fn a_direct_effect_makes_the_function_impure_test() {
  impuras([
    #(
      "supernova/a",
      "import simplifile

pub fn load(path: String) -> String {
  let assert Ok(text) = simplifile.read(path)
  text
}

pub fn size(text: String) -> Int {
  string.length(text)
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "load")])
}

pub fn an_external_outside_the_registry_is_an_effect_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

@external(erlang, \"calc_ffi\", \"double\")
fn double(n: Int) -> Int

pub fn twice(n: Int) -> Int {
  double(n)
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "now")])
}

/// The effect is in the module that was imported, whatever name the import
/// gives it.
pub fn an_effect_is_seen_through_an_alias_or_an_unqualified_import_test() {
  impuras([
    #(
      "supernova/a",
      "import gleam/erlang/process as p
import gleam/erlang/process.{sleep, new_selector as fresh}
import gleam/otp/actor as otp_actor
import gleam/time/timestamp

pub fn aliased(subject, message) {
  p.send(subject, message)
}

pub fn unqualified() {
  sleep(10)
}

pub fn forever(subject) {
  p.call_forever(subject, Ask)
}

pub fn traps() {
  p.trap_exits(True)
}

pub fn clock() {
  timestamp.system_time()
}

pub fn actor_call(subject) {
  otp_actor.call(subject, 100, Ask)
}

pub fn builds_a_selector(subject) {
  fresh() |> p.select(subject)
}

pub fn compares(a, b) {
  timestamp.compare(a, b)
}

pub fn next(state) {
  otp_actor.continue(state)
}
",
    ),
  ])
  |> should.equal([
    #("supernova/a", "actor_call"),
    #("supernova/a", "aliased"),
    #("supernova/a", "clock"),
    #("supernova/a", "forever"),
    #("supernova/a", "traps"),
    #("supernova/a", "unqualified"),
  ])
}

/// A local variable or a project module may share a name with a library
/// module: without the import, the name is not that library.
pub fn a_name_that_is_not_the_imported_library_does_not_count_test() {
  impuras([
    #(
      "supernova/a",
      "pub fn field(process: Job) -> Int {
  process.start(1)
}

pub fn no_import(io) {
  io.println
}
",
    ),
  ])
  |> should.equal([])
}

pub fn impurity_spreads_through_calls_in_the_module_test() {
  hexagonal.impuras(
    [
      #(
        "supernova/a",
        "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

fn stamp(text: String) -> String {
  text <> int.to_string(now())
}

pub fn label(text: String) -> String {
  stamp(text)
}
",
      ),
    ],
    puros,
  )
  |> should.equal([
    Impura("supernova/a", "label", "chama supernova/a.stamp"),
    Impura("supernova/a", "now", "@external clock_ffi:now"),
    Impura("supernova/a", "stamp", "chama supernova/a.now"),
  ])
}

pub fn impurity_spreads_across_modules_test() {
  let clock = #(
    "supernova/clock",
    "@external(erlang, \"clock_ffi\", \"now\")
pub fn now() -> Int

pub fn zero() -> Int {
  0
}
",
  )
  impuras([
    clock,
    #(
      "supernova/a",
      "import supernova/clock
import supernova/clock as relogio
import supernova/clock.{now as agora, zero}

pub fn qualified() -> Int {
  clock.now()
}

pub fn aliased() -> Int {
  relogio.now()
}

pub fn unqualified() -> Int {
  agora()
}

pub fn pure_one() -> Int {
  clock.zero() + zero()
}
",
    ),
  ])
  |> should.equal([
    #("supernova/a", "aliased"),
    #("supernova/a", "qualified"),
    #("supernova/a", "unqualified"),
    #("supernova/clock", "now"),
  ])
}

pub fn an_effect_inside_an_anonymous_function_counts_test() {
  impuras([
    #(
      "supernova/a",
      "import gleam/io

pub fn all(paths: List(String)) -> List(Nil) {
  list.map(paths, fn(path) { io.println(path) })
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "all")])
}

pub fn an_impure_function_passed_as_a_value_counts_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

pub fn clock() -> fn() -> Int {
  now
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "clock"), #("supernova/a", "now")])
}

/// The caller chose the effect; the function that receives it stays pure.
pub fn a_function_received_as_a_parameter_does_not_count_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

pub fn with_clock(now: fn() -> Int, base) -> Int {
  now() + base
}

pub fn untyped(now, base) {
  now() + base
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "now")])
}

pub fn a_variable_named_like_a_function_does_not_count_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

import gleam/io

fn send(text: String) -> Nil {
  io.println(text)
}

pub fn by_let(base: Int) -> Int {
  let now = base + 1
  now
}

pub fn by_use(items: List(Int)) -> Result(Int, Nil) {
  use now <- result.try(list.first(items))
  Ok(now)
}

pub fn by_case(item: Result(Int, Nil)) -> Int {
  case item {
    Ok(now) -> now
    Error(send) if send == Nil -> 0
    Error(_) -> 1
  }
}

pub fn by_lambda(items: List(Int)) -> List(Int) {
  list.map(items, fn(now) { now + 1 })
}

pub fn by_field(state: State) -> Int {
  state.now + State(..state, send: 1).send
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "now"), #("supernova/a", "send")])
}

/// What a binding hides is only its own name: the call on the right of a
/// `use` or a `let` still counts.
pub fn a_binding_does_not_hide_the_call_beside_it_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Result(Int, Nil)

pub fn by_use() -> Result(Int, Nil) {
  use value <- result.try(now())
  Ok(value)
}

pub fn by_let() -> Result(Int, Nil) {
  let value = now()
  value
}

pub fn by_case() -> Int {
  case 1 {
    _ -> result.unwrap(now(), 0)
  }
}
",
    ),
  ])
  |> should.equal([
    #("supernova/a", "by_case"),
    #("supernova/a", "by_let"),
    #("supernova/a", "by_use"),
    #("supernova/a", "now"),
  ])
}

pub fn a_name_in_a_string_or_a_comment_does_not_count_test() {
  impuras([
    #(
      "supernova/a",
      "@external(erlang, \"clock_ffi\", \"now\")
fn now() -> Int

/// Calls now() and simplifile.read(path) when asked.
pub fn help() -> String {
  // now() would be wrong here
  \"use now() or io.println(x)
fn fake() {
\" <> \"a \\\" now() \"
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "now")])
}

pub fn a_type_annotation_does_not_hide_a_module_call_test() {
  impuras([
    #(
      "supernova/clock",
      "@external(erlang, \"clock_ffi\", \"now\")
pub fn now() -> Int
",
    ),
    #(
      "supernova/a",
      "import supernova/clock

pub fn read() -> Int {
  let value: clock.Time = clock.now()
  value
}
",
    ),
  ])
  |> should.equal([#("supernova/a", "read"), #("supernova/clock", "now")])
}

pub fn only_pure_and_types_modules_of_the_core_answer_to_r1_test() {
  [
    Impura("supernova/core/x/pure", "f", "io.println"),
    Impura("supernova/core/x/types", "g", "io.println"),
    Impura("supernova/core/x/actor", "h", "actor.call"),
    Impura("supernova/core/loose", "i", "io.println"),
    Impura("supernova/adapters/x/pure", "j", "io.println"),
  ]
  |> hexagonal.violacoes_r1
  |> should.equal([
    "R1 supernova/core/x/pure.f",
    "R1 supernova/core/x/types.g",
  ])
}

pub fn imports_are_read_from_the_source_test() {
  hexagonal.setas([
    #(
      "supernova/core/x",
      "import gleam/list
import supernova/llm/provider.{type ToolCall}
import supernova/adapters/telegram as tg
// import supernova/tools/web
",
    ),
  ])
  |> should.equal([
    Seta("supernova/core/x", "supernova/adapters/telegram"),
    Seta("supernova/core/x", "supernova/llm/provider"),
  ])
}

pub fn dependencies_point_inwards_test() {
  [
    // The core reaches no adapter, tool or provider client, and no shell.
    Seta("supernova/core/x", "supernova/adapters/telegram"),
    Seta("supernova/core/x", "supernova/tools/web"),
    Seta("supernova/core/x", "supernova/llm/client"),
    Seta("supernova/core/x", "supernova/channel/pairing"),
    Seta("supernova/self/forget", "supernova/adapters/mcp/computer"),
    Seta("supernova/core/x", "supernova/config"),
    Seta("supernova/memory/x", "supernova/casca/boot"),
    // Ports reach no adapter.
    Seta("supernova/channel/port", "supernova/adapters/telegram"),
    Seta("supernova/llm/provider", "supernova/llm/client"),
    Seta("supernova/channel/traits/telegram", "supernova/channel/chunking"),
    // What the channels share reaches no adapter.
    Seta("supernova/channel/registry", "supernova/adapters/telegram_channel"),
    // Adapters reach no shell.
    Seta("supernova/adapters/x", "supernova"),
    Seta("supernova/tools/x", "supernova/instalacao_main"),
    // Allowed.
    Seta("supernova/core/x", "supernova/core/y"),
    Seta("supernova/core/x", "supernova/llm/provider"),
    Seta("supernova/core/x", "supernova/channel/port"),
    Seta("supernova/core/x", "supernova/channel/traits/telegram"),
    Seta("supernova/adapters/x", "supernova/core/y"),
    Seta("supernova/adapters/x", "supernova/tools/web"),
    Seta("supernova/adapters/x", "supernova/channel/chat_lanes"),
    Seta("supernova/channel/traits/telegram", "supernova/channel/traits"),
    Seta("supernova/channel/chat_lanes", "supernova/core/y"),
    Seta("supernova/casca/boot", "supernova/adapters/x"),
    Seta("supernova", "supernova/adapters/x"),
    Seta("supernova/health/x", "supernova/adapters/x"),
  ]
  |> hexagonal.violacoes_r2
  |> should.equal([
    "R2 supernova/core/x -> supernova/adapters/telegram",
    "R2 supernova/core/x -> supernova/tools/web",
    "R2 supernova/core/x -> supernova/llm/client",
    "R2 supernova/core/x -> supernova/channel/pairing",
    "R2 supernova/self/forget -> supernova/adapters/mcp/computer",
    "R2 supernova/core/x -> supernova/config",
    "R2 supernova/memory/x -> supernova/casca/boot",
    "R2 supernova/channel/port -> supernova/adapters/telegram",
    "R2 supernova/llm/provider -> supernova/llm/client",
    "R2 supernova/channel/traits/telegram -> supernova/channel/chunking",
    "R2 supernova/channel/registry -> supernova/adapters/telegram_channel",
    "R2 supernova/adapters/x -> supernova",
    "R2 supernova/tools/x -> supernova/instalacao_main",
  ])
}

/// The decision port is the contract and the pure half. Its transport reads
/// the network, so it is no port: a module that performs effects is never
/// dressed as one, or the core would reach the network through a name the
/// check trusts.
pub fn the_decision_port_is_its_contract_and_its_pure_half_test() {
  hexagonal.camada("supernova/decision/types") |> should.equal(Porta)
  hexagonal.camada("supernova/decision/pure") |> should.equal(Porta)
  hexagonal.camada("supernova/decision/client") |> should.equal(SemCamada)
}

/// A `pure` module whose name promises purity answers to R1 also outside the
/// core; the shell beside it does not, because its effects are the point.
pub fn the_pure_half_outside_the_core_answers_to_r1_test() {
  let code =
    "import gleam/io

pub fn ask(text: String) -> Nil {
  io.println(text)
}
"
  [
    #("supernova/decision/pure", code),
    #("supernova/decision/client", code),
  ]
  |> hexagonal.impuras(puros)
  |> hexagonal.violacoes_r1
  |> should.equal(["R1 supernova/decision/pure.ask"])
}
