//// The decisions of a sub-agent, without the actor.

import gleam/dynamic
import gleam/option.{None, Some}
import gleeunit/should
import supernova/core/sub_agent/pure
import supernova/core/sub_agent/types.{
  type SubAgentState, CancelChildren, RecordStopped, ResultFailure,
  ResultPartial, ResultSuccess, SubAgentCancelled, SubAgentCompleted,
  SubAgentConfig, SubAgentFailed, SubAgentInitializing, SubAgentRunning,
  SubAgentState, SubAgentTimedOut,
}

fn state() -> SubAgentState {
  pure.initial_state("p-sub-1", "p", "do it", pure.default_config())
}

pub fn default_config_test() {
  pure.default_config()
  |> should.equal(SubAgentConfig(
    timeout_ms: 30_000,
    max_depth: 5,
    current_depth: 0,
  ))
}

pub fn config_with_timeout_keeps_the_default_depth_test() {
  pure.config_with_timeout(100)
  |> should.equal(SubAgentConfig(
    timeout_ms: 100,
    max_depth: 5,
    current_depth: 0,
  ))
}

pub fn config_with_depth_keeps_the_default_timeout_test() {
  pure.config_with_depth(3, 2)
  |> should.equal(SubAgentConfig(
    timeout_ms: 30_000,
    max_depth: 3,
    current_depth: 2,
  ))
}

pub fn agent_id_joins_the_parent_and_the_unique_number_test() {
  pure.agent_id("parent-001", 17)
  |> should.equal("parent-001-sub-17")
}

pub fn initial_state_is_initializing_and_empty_test() {
  state()
  |> should.equal(SubAgentState(
    agent_id: "p-sub-1",
    parent_id: "p",
    goal: "do it",
    config: pure.default_config(),
    status: SubAgentInitializing,
    output: None,
    error: None,
    children: [],
    artifacts: [],
    tokens_used: 0,
    duration_ms: 0,
  ))
}

pub fn execute_completes_the_goal_test() {
  let #(after, effects) =
    pure.finish(state(), types.Execution(Ok("analysis"), 19, ["report.md"]), 7)

  after.status
  |> should.equal(SubAgentCompleted)
  after.output
  |> should.equal(Some("analysis"))
  after.artifacts
  |> should.equal(["report.md"])
  after.tokens_used
  |> should.equal(19)
  effects
  |> should.equal([RecordStopped("completed")])
}

pub fn execute_fails_at_the_depth_limit_test() {
  let at_limit = SubAgentState(..state(), config: pure.config_with_depth(2, 2))

  let assert Error(reason) = pure.validate(at_limit)
  let #(after, effects) =
    pure.finish(at_limit, types.Execution(Error(reason), 0, []), 0)

  after.status
  |> should.equal(SubAgentFailed("Max depth exceeded"))
  after.error
  |> should.equal(Some("Max depth exceeded"))
  after.output
  |> should.equal(None)
  effects
  |> should.equal([RecordStopped("failed")])
}

pub fn cancel_of_a_running_agent_records_the_stop_test() {
  let running = SubAgentState(..state(), status: SubAgentRunning)

  let #(after, effects) = pure.cancel(running)

  after.status
  |> should.equal(SubAgentCancelled)
  effects
  |> should.equal([CancelChildren([]), RecordStopped("cancelled")])
}

pub fn cancel_of_a_finished_agent_does_not_record_again_test() {
  let #(done, _) =
    pure.finish(state(), types.Execution(Ok("analysis"), 19, ["report.md"]), 7)

  let #(after, effects) = pure.cancel(done)

  after.status
  |> should.equal(SubAgentCancelled)
  effects
  |> should.equal([CancelChildren([])])
}

pub fn is_terminal_test() {
  pure.is_terminal(SubAgentInitializing) |> should.be_false
  pure.is_terminal(SubAgentRunning) |> should.be_false
  pure.is_terminal(SubAgentCompleted) |> should.be_true
  pure.is_terminal(SubAgentCancelled) |> should.be_true
  pure.is_terminal(SubAgentFailed("x")) |> should.be_true
  pure.is_terminal(SubAgentTimedOut) |> should.be_true
}

pub fn result_of_a_completed_agent_is_success_test() {
  let #(done, _) =
    pure.finish(state(), types.Execution(Ok("analysis"), 19, ["report.md"]), 7)

  let result = pure.state_to_result(done)

  result.agent_id |> should.equal("p-sub-1")
  result.status |> should.equal(ResultSuccess)
  result.output
  |> should.equal(dynamic.string("analysis"))
  result.artifacts |> should.equal(["report.md"])
  result.tokens_used |> should.equal(19)
  result.duration_ms |> should.equal(7)
}

pub fn result_status_follows_the_agent_status_test() {
  let status_of = fn(status) {
    pure.state_to_result(SubAgentState(..state(), status: status)).status
  }

  status_of(SubAgentFailed("x")) |> should.equal(ResultFailure)
  status_of(SubAgentTimedOut) |> should.equal(ResultFailure)
  status_of(SubAgentCancelled) |> should.equal(ResultPartial)
  status_of(SubAgentInitializing) |> should.equal(ResultPartial)
  status_of(SubAgentRunning) |> should.equal(ResultPartial)
}

pub fn result_without_output_is_the_empty_string_test() {
  pure.state_to_result(state()).output
  |> should.equal(dynamic.string(""))
}

pub fn format_status_test() {
  pure.format_status(SubAgentRunning) |> should.equal("running")
  pure.format_status(SubAgentFailed("boom")) |> should.equal("failed: boom")
  pure.format_status(SubAgentTimedOut) |> should.equal("timed_out")
}

pub fn log_line_without_attributes_test() {
  pure.log(types.Info, "sub_agent", "Stop", [])
  |> should.equal("[INFO] [sub_agent] Stop")
}

pub fn log_line_with_attributes_test() {
  pure.log(types.LogError, "sub_agent", "Cancel", [
    #("agent_id", "a"),
    #("children_count", "2"),
  ])
  |> should.equal("[ERROR] [sub_agent] Cancel | agent_id=a children_count=2")
}
