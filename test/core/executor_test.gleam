//// Tests for the Executor module.
////
//// Verifies the agent execution loop: LLM calls, tool dispatch, recursion.

import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/casca/closed_group_global
import supernova/core/executor
import supernova/llm/provider
import supernova/llm/stream
import supernova/tools/canvas as canvas_tool
import supernova/tools/github as github_tool
import supernova/tools/safe_shell

pub fn execute_text_response_test() {
  let messages = [provider.user_message("Hello")]
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )

  let result =
    executor.run(messages, config, [], ambiente: closed_group_global.ambiente())

  case result {
    Ok(response) -> {
      response.content
      |> should.equal("Mock response")
    }
    Error(_) -> should.fail()
  }
}

pub fn execute_with_max_depth_test() {
  let messages = [provider.user_message("Test")]
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )

  // Should complete without infinite loop
  let result =
    executor.run(messages, config, [], ambiente: closed_group_global.ambiente())
  result
  |> should.be_ok
}

pub fn executor_result_has_content_test() {
  let messages = [provider.user_message("Hi")]
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock",
    )

  let assert Ok(result) =
    executor.run(messages, config, [], ambiente: closed_group_global.ambiente())

  result.role
  |> should.equal("assistant")
}

pub fn executes_builtin_tool_calls_test() {
  let messages = [provider.user_message("Run a safe command")]
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )
  let tools = [safe_shell.tool()]

  let result =
    executor.run(
      messages,
      config,
      tools,
      ambiente: closed_group_global.ambiente(),
    )
  result
  |> should.be_ok
}

pub fn undeclared_tool_call_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "safe_shell",
      arguments: "{\"command\":\"pwd\"}",
    ),
  ]

  let messages = executor.execute_tool_calls_for_test(calls, [])

  case messages {
    [msg] -> {
      msg.content
      |> should.equal("ERROR: Tool 'safe_shell' is not declared for this turn")
    }
    _ -> should.fail()
  }
}

pub fn invalid_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "safe_shell",
      arguments: "{\"bad\":\"value\"}",
    ),
  ]
  let tools = [safe_shell.tool()]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] -> {
      msg.content
      |> should.equal("ERROR: Invalid arguments for safe_shell")
    }
    _ -> should.fail()
  }
}

// Qwen 4, A1: the host's browser is retired; the person's computer browses.
pub fn builtin_tools_no_longer_include_browser_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "browser" })
  |> should.equal(False)
}

pub fn builtin_tools_include_canvas_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "canvas" })
  |> should.equal(True)
}

pub fn builtin_tools_no_longer_include_gateway_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "gateway" })
  |> should.equal(False)
}

// Qwen 4, B4: retired; it killed any process of Supernova's container.
pub fn builtin_tools_no_longer_include_process_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "process" })
  |> should.equal(False)
}

pub fn builtin_tools_include_github_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "github" })
  |> should.equal(True)
}

pub fn builtin_tools_include_web_fetch_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "web_fetch" })
  |> should.equal(True)
}

pub fn builtin_tools_include_git_inspect_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "git_inspect" })
  |> should.equal(True)
}

pub fn builtin_tools_include_file_system_test() {
  executor.builtin_tools()
  |> list.any(fn(tool) { tool.name == "file_system" })
  |> should.equal(True)
}

pub fn invalid_canvas_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "canvas",
      arguments: "{\"title\":\"Plan\"}",
    ),
  ]
  let tools = [canvas_tool.tool()]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      string.starts_with(msg.content, "ERROR: Invalid arguments for canvas")
      |> should.equal(True)
    _ -> should.fail()
  }
}

pub fn invalid_github_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "github",
      arguments: "{\"language\":\"Gleam\"}",
    ),
  ]
  let tools = [github_tool.tool()]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      string.starts_with(msg.content, "ERROR: Invalid arguments for github")
      |> should.equal(True)
    _ -> should.fail()
  }
}

pub fn invalid_web_fetch_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(id: "c1", name: "web_fetch", arguments: "{\"uri\":\"x\"}"),
  ]
  let tools = [provider.new_tool("web_fetch", "Web fetch", [])]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      msg.content
      |> should.equal("ERROR: Invalid arguments for web_fetch")
    _ -> should.fail()
  }
}

pub fn invalid_git_inspect_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "git_inspect",
      arguments: "{\"wrong\":\"field\"}",
    ),
  ]
  let tools = [provider.new_tool("git_inspect", "Git inspect", [])]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      msg.content
      |> should.equal("ERROR: Invalid arguments for git_inspect")
    _ -> should.fail()
  }
}

pub fn git_inspect_alias_invalid_action_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "git_inspect",
      arguments: "{\"command\":\"fetch\"}",
    ),
  ]
  let tools = [provider.new_tool("git_inspect", "Git inspect", [])]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      msg.content
      |> should.equal(
        "ERROR: git_inspect action must be status, log, branch, diff, or show",
      )
    _ -> should.fail()
  }
}

pub fn invalid_file_system_tool_arguments_returns_error_message_test() {
  let calls = [
    provider.ToolCall(
      id: "c1",
      name: "file_system",
      arguments: "{\"path\":\".\"}",
    ),
  ]
  let tools = [provider.new_tool("file_system", "File system", [])]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      msg.content
      |> should.equal("ERROR: Invalid arguments for file_system")
    _ -> should.fail()
  }
}

pub fn declared_but_unwired_tool_returns_executor_error_message_test() {
  let calls = [
    provider.ToolCall(id: "c1", name: "custom_tool", arguments: "{}"),
  ]
  let tools = [provider.new_tool("custom_tool", "Custom", [])]

  let messages = executor.execute_tool_calls_for_test(calls, tools)

  case messages {
    [msg] ->
      msg.content
      |> should.equal("ERROR: Tool 'custom_tool' is not wired in executor")
    _ -> should.fail()
  }
}

pub fn run_stream_mock_default_chunks_test() {
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )
  let stream_subject =
    executor.run_stream_mock([provider.user_message("hello")], config, [])

  let assert Ok(stream.TextChunk(content: "Mock ")) =
    process.receive(stream_subject, within: 100)
  let assert Ok(stream.TextChunk(content: "streaming ")) =
    process.receive(stream_subject, within: 100)
  let assert Ok(stream.TextChunk(content: "response")) =
    process.receive(stream_subject, within: 100)
  let assert Ok(stream.Done) = process.receive(stream_subject, within: 100)
}

pub fn run_stream_mock_echo_model_chunks_test() {
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )
  let stream_subject =
    executor.run_stream_mock(
      [provider.user_message("please [echo-model]")],
      config,
      [],
    )

  let assert Ok(stream.TextChunk(content)) =
    process.receive(stream_subject, within: 100)
  content |> should.equal("Mock response via mock-model")
  let assert Ok(stream.Done) = process.receive(stream_subject, within: 100)
}

pub fn run_stream_mock_stream_error_marker_test() {
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )
  let stream_subject =
    executor.run_stream_mock(
      [provider.user_message("trigger [stream-error] now")],
      config,
      [],
    )

  let assert Ok(stream.StreamError(reason: reason)) =
    process.receive(stream_subject, within: 100)
  reason |> should.equal("simulated mock stream error")
}

pub fn run_stream_mock_stream_timeout_marker_emits_no_chunks_test() {
  let config =
    provider.ProviderConfig(
      thinking_level: None,
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
    )
  let stream_subject =
    executor.run_stream_mock(
      [provider.user_message("simulate [stream-timeout]")],
      config,
      [],
    )

  case process.receive(stream_subject, within: 50) {
    Error(_) -> Nil
    Ok(_) -> should.fail()
  }
}

pub fn tool_definitions_and_calls_are_counted_in_estimates_test() {
  let messages = [provider.user_message("hello")]
  let response =
    provider.ChatResponse(
      role: "assistant",
      content: "",
      tool_calls: Some([
        provider.ToolCall(
          id: "call-1",
          name: "file_system",
          arguments: "{\"path\":\"src/main.gleam\"}",
        ),
      ]),
      reasoning_content: None,
      usage: None,
    )
  let tools = [
    provider.new_tool("file_system", "Read and write workspace files", [
      provider.string_param("path", "File path", True),
    ]),
  ]

  let #(empty_prompt, _) =
    executor.estimate_usage_for_test(messages, response, [])
  let #(tool_prompt, tool_output) =
    executor.estimate_usage_for_test(messages, response, tools)
  let text_response =
    provider.ChatResponse(
      role: "assistant",
      content: "",
      tool_calls: None,
      reasoning_content: None,
      usage: None,
    )
  let #(_, text_output) =
    executor.estimate_usage_for_test(messages, text_response, [])

  { tool_prompt > empty_prompt } |> should.equal(True)
  { tool_output > text_output } |> should.equal(True)
}

/// The calls of one round run at the same time: two that take 400 ms each
/// finish together in about 400 ms, not 800; the results keep the calls'
/// order; a call that crashes gives an error text and the others still
/// answer.
pub fn the_calls_of_a_round_run_concurrently_test() {
  let tool = fn(name) {
    provider.new_tool(name: name, description: "test", parameters: [])
  }
  let invoke = fn(name: String, _arguments: String) {
    case name {
      "boom" -> panic as "tool exploded"
      _ -> {
        process.sleep(400)
        Ok("done " <> name)
      }
    }
  }
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      invoke_tool: Some(invoke),
    )
  let calls = [
    provider.ToolCall(id: "c1", name: "slow_a", arguments: "{}"),
    provider.ToolCall(id: "c2", name: "boom", arguments: "{}"),
    provider.ToolCall(id: "c3", name: "slow_b", arguments: "{}"),
  ]
  let started = monotonic_ms()
  let results =
    executor.execute_tool_calls_with_context_for_test(
      calls,
      [tool("slow_a"), tool("boom"), tool("slow_b")],
      context,
    )
  let elapsed = monotonic_ms() - started
  { elapsed < 750 } |> should.be_true()
  results
  |> list.map(fn(message) {
    #(message.tool_call_id, string.starts_with(message.content, "ERROR:"))
  })
  |> should.equal([
    #(Some("c1"), False),
    #(Some("c2"), True),
    #(Some("c3"), False),
  ])
  let assert [first, ..] = results
  first.content |> should.equal("done slow_a")
}

@external(erlang, "supernova_stress_ffi", "mono_ms")
fn monotonic_ms() -> Int

/// A round with more calls than the limit still answers every call, in
/// order.
pub fn a_large_round_answers_every_call_in_order_test() {
  let invoke = fn(name: String, _arguments: String) { Ok("done " <> name) }
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      invoke_tool: Some(invoke),
    )
  let names =
    list.repeat(Nil, 20)
    |> list.index_map(fn(_, i) { "t" <> string.inspect(i) })
  let results =
    executor.execute_tool_calls_with_context_for_test(
      list.map(names, fn(n) {
        provider.ToolCall(id: n, name: n, arguments: "{}")
      }),
      list.map(names, fn(n) {
        provider.new_tool(name: n, description: "test", parameters: [])
      }),
      context,
    )
  list.map(results, fn(m) { m.content })
  |> should.equal(list.map(names, fn(n) { "done " <> n }))
}

pub fn a_long_history_is_compacted_before_admission_test() {
  let messages = [
    provider.system_message("persona intacta"),
    provider.user_message("início do turno antigo"),
    provider.assistant_message(string.repeat("texto antigo ", 14_000)),
    provider.user_message("meu pedido atual"),
  ]
  let config =
    provider.ProviderConfig(
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
      thinking_level: None,
    )
  let seen = process.new_subject()
  let ctx =
    executor.RunContext(
      ..executor.empty_run_context(),
      admit_llm: Some(fn(_, _, _, estimate) {
        process.send(seen, estimate)
        case estimate <= 32_000 {
          True -> Ok(Nil)
          False -> Error("janela excedida")
        }
      }),
      on_llm_usage: Some(fn(_, _, _, prompt, _, _) {
        process.send(seen, prompt)
      }),
    )
  let assert Ok(_) =
    executor.run_with_context(
      messages,
      config,
      [],
      ctx,
      ambiente: closed_group_global.ambiente(),
    )
  let assert Ok(admitted) = process.receive(seen, 0)
  process.receive(seen, 0) |> should.equal(Ok(admitted))
  let assert [sent, ..] = recorded_prompts()
  sent |> string.contains("persona intacta") |> should.be_true()
  sent |> string.contains("meu pedido atual") |> should.be_true()
  sent |> string.contains("texto antigo") |> should.be_false()
  list.length(messages) |> should.equal(4)
}

@external(erlang, "supernova_mock_ffi", "prompts")
fn recorded_prompts() -> List(String)

pub fn a_context_rejection_retries_a_smaller_view_with_fresh_admission_test() {
  let calls = process.new_subject()
  let ctx =
    executor.RunContext(
      ..executor.empty_run_context(),
      call_id_override: Some("janela"),
      admit_llm: Some(fn(id, _, _, cost) {
        process.send(calls, #(id, cost))
        Ok(Nil)
      }),
      on_llm_failure: Some(fn(id) { process.send(calls, #(id, 0)) }),
      on_llm_usage: Some(fn(id, _, _, tokens, _, _) {
        process.send(calls, #(id, tokens))
      }),
    )
  let config =
    provider.ProviderConfig(
      name: "mock",
      api_key: None,
      base_url: None,
      default_model: "mock-model",
      thinking_level: None,
    )
  let request = [
    provider.system_message("cuidado"),
    provider.user_message("[mock-context-limit]"),
    provider.assistant_message(string.repeat("passado", 100)),
    provider.user_message("atual"),
  ]
  let assert Ok(_) =
    executor.run_with_context(
      request,
      config,
      [],
      ctx,
      ambiente: closed_group_global.ambiente(),
    )
  let assert Ok(#("janela", first)) = process.receive(calls, 0)
  process.receive(calls, 0) |> should.equal(Ok(#("janela", 0)))
  let assert Ok(#("janela:a2", retry)) = process.receive(calls, 0)
  { retry < first } |> should.be_true()
  process.receive(calls, 0) |> should.equal(Ok(#("janela:a2", retry)))
  process.receive(calls, 0) |> should.equal(Error(Nil))

  // No smaller view, or a different 400: no repeat.
  list.each(["[mock-context-limit]", "[mock-400]"], fn(msg) {
    let assert Error(executor.LLMError(_)) =
      executor.run_with_context(
        [provider.user_message(msg)],
        config,
        [],
        ctx,
        ambiente: closed_group_global.ambiente(),
      )
    let assert Ok(#("janela", _)) = process.receive(calls, 0)
    process.receive(calls, 0) |> should.equal(Ok(#("janela", 0)))
    process.receive(calls, 0) |> should.equal(Error(Nil))
  })
}
