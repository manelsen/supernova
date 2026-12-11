//// Types of the tool registry.

import gleam/dict.{type Dict}
import supernova/llm/provider

/// A registered tool with its handler function.
pub type RegisteredTool {
  RegisteredTool(
    spec: provider.ToolDefinition,
    handler: fn(String) -> Result(String, String),
  )
}

/// The registered tools, by name.
pub type Tools =
  Dict(String, RegisteredTool)

/// What the registry does with a request to execute a tool. The actor runs
/// the handler, audits and replies; the decision is made in `pure`.
pub type Execution {
  /// Run the handler, audit its result and reply with it.
  Run(handler: fn(String) -> Result(String, String))
  /// No tool has this name: audit and reply with `reason`.
  NotFound(reason: String)
  /// The capability manifest refuses the tool: audit `audit_reason` and
  /// reply with `reply`.
  Denied(audit_reason: String, reply: String)
}
