//// The decisions of the tool registry, without the actor.

import gleam/dict
import gleam/option.{None, Some}
import gleeunit/should
import supernova/core/audit_log/types as audit_types
import supernova/core/capability_manifest/types as cap_types
import supernova/core/tool_registry/pure
import supernova/core/tool_registry/types.{Denied, NotFound, Run}
import supernova/llm/provider

fn tool(name: String) -> provider.ToolDefinition {
  provider.new_tool(name: name, description: name, parameters: [])
}

fn tools_of(names: List(String)) -> types.Tools {
  case names {
    [] -> dict.new()
    [name, ..rest] -> {
      let assert Ok(tools) =
        pure.register(tools_of(rest), tool(name), fn(_) { Ok(name) })
      tools
    }
  }
}

fn manifest(
  allowed: List(String),
  denied: List(String),
) -> cap_types.CapabilityManifest {
  cap_types.CapabilityManifest(allowed_tools: allowed, denied_tools: denied)
}

pub fn register_adds_the_tool_test() {
  let assert Ok(tools) =
    pure.register(dict.new(), tool("echo"), fn(a) { Ok(a) })

  pure.names(tools)
  |> should.equal(["echo"])
}

pub fn register_refuses_a_name_already_taken_test() {
  pure.register(tools_of(["echo"]), tool("echo"), fn(a) { Ok(a) })
  |> should.equal(Error("Tool already registered: echo"))
}

pub fn names_are_sorted_test() {
  pure.names(tools_of(["b", "c", "a"]))
  |> should.equal(["a", "b", "c"])
}

pub fn names_for_agent_without_manifest_are_all_test() {
  pure.names_for_agent(tools_of(["b", "a"]), None)
  |> should.equal(["a", "b"])
}

pub fn names_for_agent_follow_the_manifest_test() {
  pure.names_for_agent(tools_of(["a", "b", "c"]), Some(manifest(["*"], ["b"])))
  |> should.equal(["a", "c"])
}

pub fn spec_of_a_registered_tool_test() {
  pure.spec(tools_of(["echo"]), "echo")
  |> should.equal(Ok(tool("echo")))
}

pub fn spec_of_an_unknown_tool_test() {
  pure.spec(tools_of(["echo"]), "nope")
  |> should.equal(Error("Tool not found: nope"))
}

pub fn execution_of_a_registered_tool_runs_its_handler_test() {
  let assert Run(handler) = pure.execution(tools_of(["echo"]), "echo")

  handler("anything")
  |> should.equal(Ok("echo"))
}

pub fn execution_of_an_unknown_tool_is_not_found_test() {
  let assert NotFound(reason) = pure.execution(tools_of(["echo"]), "nope")

  reason
  |> should.equal("Tool not found: nope")
}

pub fn execution_for_agent_without_manifest_runs_test() {
  let assert Run(_) =
    pure.execution_for_agent(tools_of(["echo"]), None, "agent-1", "echo")
}

pub fn execution_for_agent_denied_by_the_manifest_test() {
  let assert Denied(audit_reason, reply) =
    pure.execution_for_agent(
      tools_of(["echo"]),
      Some(manifest([], [])),
      "agent-1",
      "echo",
    )

  audit_reason
  |> should.equal("capability_denied")
  reply
  |> should.equal(
    "capability_denied: tool 'echo' not allowed for agent agent-1",
  )
}

pub fn execution_for_agent_checks_the_manifest_before_the_name_test() {
  let assert Denied(_, _) =
    pure.execution_for_agent(
      tools_of(["echo"]),
      Some(manifest([], [])),
      "agent-1",
      "nope",
    )
}

pub fn execution_for_agent_allowed_but_unknown_is_not_found_test() {
  let assert NotFound(reason) =
    pure.execution_for_agent(
      tools_of(["echo"]),
      Some(manifest(["*"], [])),
      "agent-1",
      "nope",
    )

  reason
  |> should.equal("Tool not found: nope")
}

pub fn audit_entry_of_a_success_test() {
  pure.audit_entry(7, "agent-1", "echo", Ok("out"))
  |> should.equal(audit_types.success_entry(
    7,
    "agent-1",
    "tool_call",
    "echo",
    "Tool executed successfully",
  ))
}

pub fn audit_entry_of_a_failure_carries_the_reason_test() {
  pure.audit_entry(7, "agent-1", "echo", Error("boom"))
  |> should.equal(audit_types.failure_entry(
    7,
    "agent-1",
    "tool_call",
    "echo",
    "boom",
  ))
}
