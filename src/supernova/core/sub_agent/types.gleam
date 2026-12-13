//// Types of the sub-agent system.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option}

/// Status of a sub-agent execution (internal tracking).
pub type SubAgentStatus {
  /// Agent is initializing
  SubAgentInitializing
  /// Agent is running the goal
  SubAgentRunning
  /// Agent completed successfully
  SubAgentCompleted
  /// Agent was cancelled
  SubAgentCancelled
  /// Agent encountered an error
  SubAgentFailed(reason: String)
  /// Agent timed out
  SubAgentTimedOut
}

/// Semantic outcome of a sub-agent result (for orchestrator decisions).
pub type SubAgentResultStatus {
  /// Task completed fully and successfully
  ResultSuccess
  /// Task failed with an error
  ResultFailure
  /// Task completed partially (e.g., some steps done, some skipped)
  ResultPartial
}

/// Structured result returned by a sub-agent.
pub type SubAgentResult {
  SubAgentResult(
    /// Unique identifier for this sub-agent
    agent_id: String,
    /// Semantic outcome of the execution
    status: SubAgentResultStatus,
    /// Output produced by the agent (Dynamic to support any type)
    output: Dynamic,
    /// File paths of any artifacts produced by the agent
    artifacts: List(String),
    /// Number of LLM tokens consumed
    tokens_used: Int,
    /// Wall-clock duration in milliseconds
    duration_ms: Int,
  )
}

/// Configuration for a sub-agent.
pub type SubAgentConfig {
  SubAgentConfig(
    /// Timeout in milliseconds for the agent to complete its goal
    timeout_ms: Int,
    /// Maximum recursion depth for nested sub-agents
    max_depth: Int,
    /// Current depth in the agent hierarchy
    current_depth: Int,
  )
}

/// Messages that can be sent to a sub-agent actor.
pub type SubAgentMessage {
  /// Execute the goal (internal trigger after spawn)
  ExecuteGoal
  /// Get the current result of the sub-agent
  GetResult(reply_to: Subject(SubAgentResult))
  /// Get the current status
  GetStatus(reply_to: Subject(SubAgentStatus))
  /// Cancel the sub-agent and all its children (cascade)
  Cancel(reply_to: Subject(Result(Nil, String)))
  /// Wait for the result with a timeout
  AwaitResult(
    reply_to: Subject(Result(SubAgentResult, String)),
    timeout_ms: Int,
  )
  /// Stop the sub-agent gracefully
  Stop(reply_to: Subject(Nil))
}

/// Internal state of a sub-agent actor.
pub type SubAgentState {
  SubAgentState(
    /// Unique identifier for this sub-agent
    agent_id: String,
    /// ID of the parent agent
    parent_id: String,
    /// The goal to execute
    goal: String,
    /// Configuration
    config: SubAgentConfig,
    /// Current status
    status: SubAgentStatus,
    /// Output produced (if any)
    output: Option(String),
    /// Error message (if any)
    error: Option(String),
    /// Child sub-agents spawned by this agent
    children: List(Subject(SubAgentMessage)),
    /// Artifact file paths produced by this agent
    artifacts: List(String),
    /// LLM tokens used
    tokens_used: Int,
    duration_ms: Int,
  )
}

/// A handle to a running sub-agent.
pub type SubAgent =
  Subject(SubAgentMessage)

/// Log level for structured logging.
pub type LogLevel {
  Debug
  Info
  Warning
  LogError
}

/// An effect the actor carries out after a decision made in `pure`.
pub type Effect {
  /// Count the agent as stopped in the metrics, with this status.
  RecordStopped(status: String)
  /// Send a cancellation to each child (cascade).
  CancelChildren(children: List(Subject(SubAgentMessage)))
}

/// Results are supplied by the runtime. Only a producing tool may report paths.
pub type Execution {
  Execution(
    output: Result(String, String),
    tokens: Int,
    artifacts: List(String),
  )
}

pub type Runner =
  fn(String) -> Execution
