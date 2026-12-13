import e2e/e2e_support as support
import gleam/erlang/process
import gleam/int
import gleam/option.{Some}
import gleam/string
import gleeunit/should
import supernova/adapters/delegation
import supernova/casca/closed_group_global
import supernova/core/executor
import supernova/llm/provider

pub fn delegated_turn_charges_every_round_and_restricts_gateway_test() {
  let events = process.new_subject()
  let charges = process.new_subject()
  let base =
    executor.RunContext(
      ..executor.empty_run_context(),
      principal_id: "sim:ana",
      before_llm: Some(fn() { Ok(Nil) }),
      admit_llm: Some(fn(_, _, _, _) { Ok(Nil) }),
      invoke_tool: Some(fn(name, _) {
        process.send(events, name)
        Ok("evidence")
      }),
      on_llm_usage: Some(fn(_, _, _, input, _, output) {
        process.send(charges, input + output)
      }),
    )
  let run = fn(goal, ctx) {
    delegation.run(
      goal,
      ctx,
      support.mock_config(),
      [
        provider.new_tool("tarefa", "", []),
        provider.new_tool("web_fetch", "", []),
      ],
      closed_group_global.ambiente(),
    )
  }
  let assert Ok(reply) = run("[tool-loop-success]", base)
  process.receive(events, 0) |> should.equal(Ok("web_fetch"))
  let assert Ok(first) = process.receive(charges, 0)
  let assert Ok(second) = process.receive(charges, 0)
  reply
  |> string.contains(int.to_string(first + second) <> " tokens")
  |> should.be_true()
  let _ = run("[mock-busca privado]", base)
  process.receive(events, 0) |> should.be_error()
  run(
    "denied",
    executor.RunContext(
      ..base,
      admit_llm: Some(fn(_, _, _, _) { Error("cap") }),
    ),
  )
  |> should.be_error()
  run("disabled", executor.empty_run_context()) |> should.be_error()
  process.receive(events, 0) |> should.be_error()
}
