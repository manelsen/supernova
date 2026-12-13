//// Sub-Agent System for Supernova
////
//// Enables spawning child agents to parallelize complex tasks.
//// Sub-agents use a runner supplied by their parent and can be
//// monitored, awaited, and cancelled in cascade. The types are in
//// `sub_agent/types` and the decisions in `sub_agent/pure`; this module
//// keeps the state, counts in the metrics and talks to the children.
////
//// ## Usage
////
//// ```gleam
//// let config = sub_agent.default_config()
//// let assert Ok(agent) = sub_agent.spawn_with("parent-001", "Analyze codebase", config, runner)
//// let assert Ok(result) = sub_agent.await(agent, 30_000)
//// sub_agent.cancel(agent)
//// ```

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option
import gleam/otp/actor
import supernova/core/sub_agent/pure
import supernova/core/sub_agent/types.{
  type Effect, type SubAgentConfig, type SubAgentMessage, type SubAgentState,
  type SubAgentStatus, AwaitResult, Cancel, CancelChildren, ExecuteGoal,
  GetResult, GetStatus, RecordStopped, Stop,
}
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global

// ============================================================================
// Types
// ============================================================================

/// A handle to a running sub-agent.
pub type SubAgent =
  types.SubAgent

/// Structured result returned by a sub-agent.
pub type SubAgentResult =
  types.SubAgentResult

// ============================================================================
// Actor Implementation
// ============================================================================

/// Carry out what `pure` decided, in order.
fn run_effects(effects: List(Effect)) -> Nil {
  list.each(effects, fn(effect) {
    case effect {
      RecordStopped(status) -> record_agent_stopped(status)
      CancelChildren(children) -> cancel_children(children)
    }
  })
}

/// Cancel all child agents recursively (cascade cancellation).
fn cancel_children(children: List(Subject(SubAgentMessage))) -> Nil {
  list.each(children, fn(child) {
    let reply_subject = process.new_subject()
    actor.send(child, Cancel(reply_subject))
    // Fire and forget - don't wait for child cancellation
    Nil
  })
}

/// Handle incoming messages and update state.
fn handle_message(
  state: SubAgentState,
  message: SubAgentMessage,
  runner: types.Runner,
) -> actor.Next(SubAgentState, SubAgentMessage) {
  case message {
    ExecuteGoal -> {
      case state.status {
        types.SubAgentInitializing -> actor.continue(execute(state, runner))
        _ -> actor.continue(state)
      }
    }

    GetResult(reply_to) -> {
      actor.send(reply_to, pure.state_to_result(state))
      actor.continue(state)
    }

    GetStatus(reply_to) -> {
      actor.send(reply_to, state.status)
      actor.continue(state)
    }

    Cancel(reply_to) -> {
      let #(new_state, effects) = pure.cancel(state)
      run_effects(effects)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    AwaitResult(reply_to, _timeout_ms) -> {
      actor.send(reply_to, Ok(pure.state_to_result(state)))
      actor.continue(state)
    }

    Stop(reply_to) -> {
      // Cancel children before stopping
      cancel_children(state.children)

      actor.send(reply_to, Nil)
      actor.stop()
    }
  }
}

// ============================================================================
// Public API
// ============================================================================

/// Create a default configuration for a sub-agent.
pub fn default_config() -> SubAgentConfig {
  pure.default_config()
}

/// Create a configuration with custom timeout.
pub fn config_with_timeout(timeout_ms: Int) -> SubAgentConfig {
  pure.config_with_timeout(timeout_ms)
}

/// Create a configuration with custom depth settings.
pub fn config_with_depth(max_depth: Int, current_depth: Int) -> SubAgentConfig {
  pure.config_with_depth(max_depth, current_depth)
}

/// Get a unique integer.
@external(erlang, "supernova_sub_agent_ffi", "unique_int")
fn erlang_unique_int() -> Int

/// Spawn a new sub-agent with the given parent ID, goal, and configuration.
///
/// Without an authorized runner the goal fails closed.
/// Returns the Subject handle to communicate with the sub-agent.
pub fn spawn(
  parent_id: String,
  goal: String,
  config: SubAgentConfig,
) -> Result(SubAgent, actor.StartError) {
  spawn_with(parent_id, goal, config, fn(_) {
    types.Execution(Error("No sub-agent executor configured"), 0, [])
  })
}

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn now() -> Int

fn execute(state: SubAgentState, runner: types.Runner) -> SubAgentState {
  let started = now()
  let execution = case pure.validate(state) {
    Error(reason) -> types.Execution(Error(reason), 0, [])
    Ok(_) -> runner(state.goal)
  }
  let #(finished, effects) =
    pure.finish(state, execution, int.max(0, now() - started))
  run_effects(effects)
  finished
}

/// The task registry already owns a cancellable worker and timeout. Stay
/// inside that worker so a cancellation cannot leave a detached model loop.
pub fn run(
  parent_id: String,
  goal: String,
  config: SubAgentConfig,
  runner: types.Runner,
) -> SubAgentResult {
  record_agent_spawned()
  pure.initial_state(
    pure.agent_id(parent_id, erlang_unique_int()),
    parent_id,
    goal,
    config,
  )
  |> execute(runner)
  |> pure.state_to_result
}

pub fn spawn_with(
  parent_id: String,
  goal: String,
  config: SubAgentConfig,
  runner: types.Runner,
) -> Result(SubAgent, actor.StartError) {
  let initial_state =
    pure.initial_state(
      pure.agent_id(parent_id, erlang_unique_int()),
      parent_id,
      goal,
      config,
    )

  case
    actor.new(initial_state)
    |> actor.on_message(fn(state, message) {
      handle_message(state, message, runner)
    })
    |> actor.start
  {
    Ok(started) -> {
      // Trigger goal execution
      record_agent_spawned()
      actor.send(started.data, ExecuteGoal)
      Ok(started.data)
    }
    Error(error) -> Error(error)
  }
}

/// Cancel a sub-agent and all its children (cascade cancellation).
///
/// Sends a cancellation signal to the agent and recursively cancels
/// all child agents it has spawned.
pub fn cancel(agent: SubAgent) -> Result(Nil, String) {
  let reply_subject = process.new_subject()
  actor.send(agent, Cancel(reply_subject))

  case process.receive(reply_subject, 5000) {
    Ok(result) -> result
    Error(_) -> Error("Timeout waiting for cancellation")
  }
}

/// Wait for a sub-agent to complete and return its result.
///
/// Blocks until the agent completes, is cancelled, or the timeout expires.
pub fn await(
  agent: SubAgent,
  timeout_ms: Int,
) -> Result(SubAgentResult, String) {
  let reply_subject = process.new_subject()
  actor.send(agent, AwaitResult(reply_subject, timeout_ms))

  case process.receive(reply_subject, timeout_ms) {
    Ok(result) -> result
    Error(_) -> Error("Timeout waiting for sub-agent result")
  }
}

/// Get the current result of a sub-agent without waiting.
pub fn get_result(agent: SubAgent) -> SubAgentResult {
  actor.call(agent, waiting: 5000, sending: GetResult)
}

/// Get the current status of a sub-agent.
pub fn get_status(agent: SubAgent) -> SubAgentStatus {
  actor.call(agent, waiting: 5000, sending: GetStatus)
}

/// Stop a sub-agent gracefully.
pub fn stop(agent: SubAgent) -> Nil {
  actor.call(agent, waiting: 5000, sending: Stop)
}

fn record_agent_spawned() {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      metrics_actor.inc_counter(metrics, "agents_spawned_total", [])
      metrics_actor.add_gauge(metrics, "agents_active", 1, [])
    }
    option.None -> Nil
  }
}

fn record_agent_stopped(status: String) {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      metrics_actor.inc_counter(metrics, "agents_stopped_total", [
        #("status", status),
      ])
      metrics_actor.add_gauge(metrics, "agents_active", -1, [])
    }
    option.None -> Nil
  }
}
