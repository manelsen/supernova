//// Decisions of the tool registry: what is registered, what an agent may
//// see, and what to do with a request to execute. No effect happens here;
//// the actor runs what these functions decide.

import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import supernova/core/audit_log/types.{type AuditEntry} as audit_types
import supernova/core/capability_manifest/pure as cap_pure
import supernova/core/capability_manifest/types.{type CapabilityManifest} as _cap_types
import supernova/core/tool_registry/types.{
  type Execution, type Tools, Denied, NotFound, RegisteredTool, Run,
} as _types
import supernova/llm/provider

/// Add a tool. A name can be registered only once.
pub fn register(
  tools: Tools,
  spec: provider.ToolDefinition,
  handler: fn(String) -> Result(String, String),
) -> Result(Tools, String) {
  case dict.get(tools, spec.name) {
    Ok(_) -> Error("Tool already registered: " <> spec.name)
    Error(_) ->
      Ok(dict.insert(tools, spec.name, RegisteredTool(spec:, handler:)))
  }
}

/// The names of every registered tool, sorted.
pub fn names(tools: Tools) -> List(String) {
  tools
  |> dict.keys
  |> list.sort(string.compare)
}

/// The names an agent may see: all of them without a manifest, and the
/// ones the manifest allows with one.
pub fn names_for_agent(
  tools: Tools,
  manifest: Option(CapabilityManifest),
) -> List(String) {
  let all_tools = names(tools)
  case manifest {
    Some(manifest) ->
      list.filter(all_tools, fn(name) { cap_pure.allowed(manifest, name) })
    None -> all_tools
  }
}

/// The definition of a tool, by name.
pub fn spec(
  tools: Tools,
  name: String,
) -> Result(provider.ToolDefinition, String) {
  case dict.get(tools, name) {
    Ok(registered) -> Ok(registered.spec)
    Error(_) -> Error(not_found(name))
  }
}

/// What to do with a request to execute a tool, with no capability check.
pub fn execution(tools: Tools, name: String) -> Execution {
  case dict.get(tools, name) {
    Ok(registered) -> Run(registered.handler)
    Error(_) -> NotFound(not_found(name))
  }
}

/// What to do with an agent's request to execute a tool. The capability
/// manifest is checked before the name.
pub fn execution_for_agent(
  tools: Tools,
  manifest: Option(CapabilityManifest),
  agent_id: String,
  name: String,
) -> Execution {
  let capability_ok = case manifest {
    Some(manifest) -> cap_pure.allowed(manifest, name)
    None -> True
  }
  case capability_ok {
    False ->
      Denied(
        audit_reason: "capability_denied",
        reply: "capability_denied: tool '"
          <> name
          <> "' not allowed for agent "
          <> agent_id,
      )
    True -> execution(tools, name)
  }
}

/// The audit entry of a tool call that ended in `result`.
pub fn audit_entry(
  timestamp: Int,
  agent_id: String,
  tool_name: String,
  result: Result(String, String),
) -> AuditEntry {
  case result {
    Ok(_) ->
      audit_types.success_entry(
        timestamp,
        agent_id,
        "tool_call",
        tool_name,
        "Tool executed successfully",
      )
    Error(reason) ->
      audit_types.failure_entry(
        timestamp,
        agent_id,
        "tool_call",
        tool_name,
        reason,
      )
  }
}

fn not_found(name: String) -> String {
  "Tool not found: " <> name
}
