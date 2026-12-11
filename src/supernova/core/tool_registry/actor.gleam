//// Tool Registry — actor-based registry for agent tools.
////
//// Manages tool definitions and their handlers. Tools can be registered,
//// listed, and executed by name. Used by the executor to dispatch tool calls.
//// The decisions are in `tool_registry/pure`; this module keeps the state,
//// runs the handlers, audits and replies.
////
//// ## Usage
////
//// ```gleam
//// let assert Ok(reg) = tool_registry.start()
//// let tool = provider.new_tool(name: "echo", ...)
//// tool_registry.register(reg, tool, fn(args) { Ok(args) })
//// tool_registry.execute(reg, "echo", "hello")
//// ```

import gleam/dict
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import supernova/core/audit_log/actor as audit_actor
import supernova/core/capability_manifest/types.{type CapabilityManifest}
import supernova/core/tool_registry/pure
import supernova/core/tool_registry/types.{
  type Execution, type Tools, Denied, NotFound, Run,
} as _types
import supernova/llm/provider

// ============================================================================
// FFI — Timestamp (Erlang)
// ============================================================================

/// Get current timestamp in milliseconds (Erlang FFI).
@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn ffi_current_timestamp() -> Int

// ============================================================================
// Types
// ============================================================================

/// Messages for the registry actor.
pub type RegistryMessage {
  RegisterTool(
    reply_to: Subject(Result(Nil, String)),
    spec: provider.ToolDefinition,
    handler: fn(String) -> Result(String, String),
  )
  ListTools(reply_to: Subject(List(String)))
  ListToolsForAgent(reply_to: Subject(List(String)), agent_id: String)
  GetToolSpec(
    reply_to: Subject(Result(provider.ToolDefinition, String)),
    name: String,
  )
  ExecuteTool(
    reply_to: Subject(Result(String, String)),
    name: String,
    args: String,
  )
  ExecuteToolForAgent(
    reply_to: Subject(Result(String, String)),
    agent_id: String,
    name: String,
    args: String,
  )
  SetCapabilityManifest(reply_to: Subject(Nil), manifest: CapabilityManifest)
  GetCapabilityManifest(reply_to: Subject(Option(CapabilityManifest)))
}

/// Registry state.
type RegistryState {
  RegistryState(
    tools: Tools,
    capability_manifest: Option(CapabilityManifest),
    audit_log: Option(audit_actor.AuditLog),
  )
}

/// The registry handle.
pub type ToolRegistry =
  Subject(RegistryMessage)

// ============================================================================
// Audit Helper
// ============================================================================

/// Log a tool execution audit entry if audit log is available.
fn log_tool_audit(
  audit_log: Option(audit_actor.AuditLog),
  agent_id: String,
  tool_name: String,
  result: Result(String, String),
) -> Nil {
  case audit_log {
    Some(log) ->
      audit_actor.log_entry(
        log,
        pure.audit_entry(ffi_current_timestamp(), agent_id, tool_name, result),
      )
    None -> Nil
  }
}

/// Run what `pure` decided for a request to execute: call the handler or
/// not, audit, and reply.
fn run_execution(
  state: RegistryState,
  execution: Execution,
  reply_to: Subject(Result(String, String)),
  agent_id: String,
  name: String,
  args: String,
) -> Nil {
  case execution {
    Run(handler) -> {
      let result = handler(args)
      log_tool_audit(state.audit_log, agent_id, name, result)
      actor.send(reply_to, result)
    }
    NotFound(reason) -> {
      log_tool_audit(state.audit_log, agent_id, name, Error(reason))
      actor.send(reply_to, Error(reason))
    }
    Denied(audit_reason, reply) -> {
      log_tool_audit(state.audit_log, agent_id, name, Error(audit_reason))
      actor.send(reply_to, Error(reply))
    }
  }
}

// ============================================================================
// Actor Handler
// ============================================================================

fn handle_message(
  state: RegistryState,
  message: RegistryMessage,
) -> actor.Next(RegistryState, RegistryMessage) {
  case message {
    RegisterTool(reply_to, spec, handler) -> {
      case pure.register(state.tools, spec, handler) {
        Error(reason) -> {
          actor.send(reply_to, Error(reason))
          actor.continue(state)
        }
        Ok(new_tools) -> {
          actor.send(reply_to, Ok(Nil))
          actor.continue(RegistryState(..state, tools: new_tools))
        }
      }
    }

    ListTools(reply_to) -> {
      actor.send(reply_to, pure.names(state.tools))
      actor.continue(state)
    }

    ListToolsForAgent(reply_to, _agent_id) -> {
      actor.send(
        reply_to,
        pure.names_for_agent(state.tools, state.capability_manifest),
      )
      actor.continue(state)
    }

    GetToolSpec(reply_to, name) -> {
      actor.send(reply_to, pure.spec(state.tools, name))
      actor.continue(state)
    }

    ExecuteTool(reply_to, name, args) -> {
      run_execution(
        state,
        pure.execution(state.tools, name),
        reply_to,
        "system",
        name,
        args,
      )
      actor.continue(state)
    }

    ExecuteToolForAgent(reply_to, agent_id, name, args) -> {
      run_execution(
        state,
        pure.execution_for_agent(
          state.tools,
          state.capability_manifest,
          agent_id,
          name,
        ),
        reply_to,
        agent_id,
        name,
        args,
      )
      actor.continue(state)
    }

    SetCapabilityManifest(reply_to, manifest) -> {
      actor.send(reply_to, Nil)
      actor.continue(
        RegistryState(..state, capability_manifest: Some(manifest)),
      )
    }

    GetCapabilityManifest(reply_to) -> {
      actor.send(reply_to, state.capability_manifest)
      actor.continue(state)
    }
  }
}

// ============================================================================
// Public API
// ============================================================================

/// Start a new tool registry.
pub fn start() -> Result(ToolRegistry, actor.StartError) {
  let initial_state =
    RegistryState(tools: dict.new(), capability_manifest: None, audit_log: None)

  case
    actor.new(initial_state)
    |> actor.on_message(handle_message)
    |> actor.start
  {
    Ok(started) -> Ok(started.data)
    Error(reason) -> Error(reason)
  }
}

/// Start a new tool registry with an audit log reference.
pub fn start_with_audit(
  audit_log: audit_actor.AuditLog,
) -> Result(ToolRegistry, actor.StartError) {
  let initial_state =
    RegistryState(
      tools: dict.new(),
      capability_manifest: None,
      audit_log: Some(audit_log),
    )

  case
    actor.new(initial_state)
    |> actor.on_message(handle_message)
    |> actor.start
  {
    Ok(started) -> Ok(started.data)
    Error(reason) -> Error(reason)
  }
}

/// Register a tool with its handler.
pub fn register(
  registry: ToolRegistry,
  spec: provider.ToolDefinition,
  handler: fn(String) -> Result(String, String),
) -> Result(Nil, String) {
  actor.call(registry, waiting: 5000, sending: RegisterTool(_, spec, handler))
}

/// List all registered tool names.
pub fn list_tools(registry: ToolRegistry) -> List(String) {
  actor.call(registry, waiting: 5000, sending: ListTools)
}

/// Get a tool's definition by name.
pub fn get_tool(
  registry: ToolRegistry,
  name: String,
) -> Result(provider.ToolDefinition, String) {
  actor.call(registry, waiting: 5000, sending: GetToolSpec(_, name))
}

/// Execute a tool by name with JSON arguments.
pub fn execute(
  registry: ToolRegistry,
  name: String,
  args: String,
) -> Result(String, String) {
  actor.call(registry, waiting: 5000, sending: ExecuteTool(_, name, args))
}

/// List tools available to a specific agent (filtered by capability manifest).
pub fn list_tools_for_agent(
  registry: ToolRegistry,
  agent_id: String,
) -> List(String) {
  actor.call(registry, waiting: 5000, sending: ListToolsForAgent(_, agent_id))
}

/// Execute a tool for a specific agent with capability checking.
/// Returns Error("capability_denied: ...") if the tool is not allowed.
pub fn execute_for_agent(
  registry: ToolRegistry,
  agent_id: String,
  name: String,
  args: String,
) -> Result(String, String) {
  actor.call(registry, waiting: 5000, sending: ExecuteToolForAgent(
    _,
    agent_id,
    name,
    args,
  ))
}

/// Set the capability manifest for the registry.
pub fn set_capability_manifest(
  registry: ToolRegistry,
  manifest: CapabilityManifest,
) -> Nil {
  actor.call(registry, waiting: 5000, sending: SetCapabilityManifest(
    _,
    manifest,
  ))
}

/// Get the current capability manifest.
pub fn get_capability_manifest(
  registry: ToolRegistry,
) -> Option(CapabilityManifest) {
  actor.call(registry, waiting: 5000, sending: GetCapabilityManifest)
}
