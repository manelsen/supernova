//// Decisions of a sub-agent: its configuration, its identifier, what a goal
//// produces, what a cancellation changes, and the result it reports. No
//// effect happens here; the actor carries out the `Effect`s these
//// functions return.

import gleam/dynamic
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import supernova/core/sub_agent/types.{
  type Effect, type LogLevel, type SubAgentConfig, type SubAgentResult,
  type SubAgentState, type SubAgentStatus, CancelChildren, Debug, Info, LogError,
  RecordStopped, ResultFailure, ResultPartial, ResultSuccess, SubAgentCancelled,
  SubAgentCompleted, SubAgentConfig, SubAgentFailed, SubAgentInitializing,
  SubAgentResult, SubAgentRunning, SubAgentState, SubAgentTimedOut, Warning,
}

// ============================================================================
// Configuration and identity
// ============================================================================

/// Create a default configuration for a sub-agent.
pub fn default_config() -> SubAgentConfig {
  SubAgentConfig(timeout_ms: 30_000, max_depth: 5, current_depth: 0)
}

/// Create a configuration with custom timeout.
pub fn config_with_timeout(timeout_ms: Int) -> SubAgentConfig {
  SubAgentConfig(timeout_ms: timeout_ms, max_depth: 5, current_depth: 0)
}

/// Create a configuration with custom depth settings.
pub fn config_with_depth(max_depth: Int, current_depth: Int) -> SubAgentConfig {
  SubAgentConfig(
    timeout_ms: 30_000,
    max_depth: max_depth,
    current_depth: current_depth,
  )
}

/// The identifier of a sub-agent: its parent's, and a number unique in
/// this node, which the actor reads.
pub fn agent_id(parent_id: String, unique: Int) -> String {
  parent_id <> "-sub-" <> string.inspect(unique)
}

/// The state a sub-agent is born with.
pub fn initial_state(
  agent_id: String,
  parent_id: String,
  goal: String,
  config: SubAgentConfig,
) -> SubAgentState {
  SubAgentState(
    agent_id: agent_id,
    parent_id: parent_id,
    goal: goal,
    config: config,
    status: SubAgentInitializing,
    output: None,
    error: None,
    children: [],
    artifacts: [],
    tokens_used: 0,
    duration_ms: 0,
  )
}

// ============================================================================
// Decisions
// ============================================================================

pub fn validate(state: SubAgentState) -> Result(Nil, String) {
  case
    state.config.current_depth >= state.config.max_depth,
    string.trim(state.goal)
  {
    True, _ -> Error("Max depth exceeded")
    _, "" -> Error("Empty goal")
    _, _ -> Ok(Nil)
  }
}

/// Reduce the result produced by an authorized runner, never invent a result.
pub fn finish(
  state: SubAgentState,
  execution: types.Execution,
  elapsed: Int,
) -> #(SubAgentState, List(Effect)) {
  let state =
    SubAgentState(..state, tokens_used: execution.tokens, duration_ms: elapsed)
  let outcome = case execution.output {
    Ok(text) ->
      case string.trim(text) {
        "" -> Error("Empty response")
        _ -> Ok(text)
      }
    error -> error
  }
  case outcome {
    Error(reason) -> #(
      SubAgentState(
        ..state,
        status: SubAgentFailed(reason),
        error: Some(reason),
      ),
      [RecordStopped("failed")],
    )
    Ok(text) -> #(
      SubAgentState(
        ..state,
        status: SubAgentCompleted,
        output: Some(text),
        artifacts: execution.artifacts,
      ),
      [RecordStopped("completed")],
    )
  }
}

/// What a cancellation does to the agent: the children are cancelled first
/// (cascade). The active gauge is lowered only on the first terminal
/// transition: cancelling an agent that already finished does not lower it
/// again.
pub fn cancel(state: SubAgentState) -> #(SubAgentState, List(Effect)) {
  let stopped = case is_terminal(state.status) {
    True -> []
    False -> [RecordStopped("cancelled")]
  }
  #(SubAgentState(..state, status: SubAgentCancelled, children: []), [
    CancelChildren(state.children),
    ..stopped
  ])
}

/// Whether a status is final.
pub fn is_terminal(status: SubAgentStatus) -> Bool {
  case status {
    SubAgentCompleted
    | SubAgentCancelled
    | SubAgentFailed(_)
    | SubAgentTimedOut -> True
    SubAgentInitializing | SubAgentRunning -> False
  }
}

/// Build a SubAgentResult from the current SubAgentState.
pub fn state_to_result(state: SubAgentState) -> SubAgentResult {
  let result_status = case state.status {
    SubAgentCompleted -> ResultSuccess
    SubAgentFailed(_) -> ResultFailure
    SubAgentTimedOut -> ResultFailure
    SubAgentCancelled -> ResultPartial
    _ -> ResultPartial
  }
  let output_str = option.unwrap(state.output, option.unwrap(state.error, ""))
  SubAgentResult(
    agent_id: state.agent_id,
    status: result_status,
    output: dynamic.string(output_str),
    artifacts: state.artifacts,
    tokens_used: state.tokens_used,
    duration_ms: state.duration_ms,
  )
}

// ============================================================================
// Logging helpers
// ============================================================================

/// Format log level to string.
pub fn log_level_to_string(level: LogLevel) -> String {
  case level {
    Debug -> "DEBUG"
    Info -> "INFO"
    Warning -> "WARN"
    LogError -> "ERROR"
  }
}

/// Format status to string for logging.
pub fn format_status(status: SubAgentStatus) -> String {
  case status {
    SubAgentInitializing -> "initializing"
    SubAgentRunning -> "running"
    SubAgentCompleted -> "completed"
    SubAgentCancelled -> "cancelled"
    SubAgentFailed(reason) -> "failed: " <> reason
    SubAgentTimedOut -> "timed_out"
  }
}

/// Format a structured log line.
pub fn log(
  level: LogLevel,
  component: String,
  message: String,
  attrs: List(#(String, String)),
) -> String {
  let level_str = log_level_to_string(level)

  let attrs_str =
    attrs
    |> list.map(fn(pair) {
      let #(key, value) = pair
      key <> "=" <> value
    })
    |> string.join(" ")

  case attrs_str {
    "" -> "[" <> level_str <> "] [" <> component <> "] " <> message
    _ ->
      "["
      <> level_str
      <> "] ["
      <> component
      <> "] "
      <> message
      <> " | "
      <> attrs_str
  }
}
