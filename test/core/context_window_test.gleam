import gleam/list
import gleam/option.{Some}
import gleam/string
import gleeunit/should
import supernova/core/context_window
import supernova/llm/provider
import supernova/llm/tool_images

fn fit(messages, limit) {
  context_window.fit(messages, [], limit, tool_images.caption)
}

fn call(id) {
  provider.ToolCall(id: id, name: "test", arguments: "{}")
}

pub fn short_or_disabled_windows_keep_the_request_byte_for_byte_test() {
  let messages = [
    provider.system_message("policy"),
    provider.user_message("hi"),
    provider.assistant_message("ola"),
    provider.user_message("agora"),
  ]
  fit(messages, 100).messages |> should.equal(messages)
  fit(messages, 0).messages |> should.equal(messages)
}

pub fn drop_whole_turns_until_the_latest_history_fits_test() {
  let system = provider.system_message("persona")
  let rules = provider.system_message("política")
  let recent = [
    provider.user_message("more"),
    provider.assistant_message("ok"),
    provider.user_message("atual"),
  ]
  let old = [
    system,
    provider.user_message("há muito tempo"),
    provider.assistant_message_with_tools("", [call("a"), call("b")]),
    provider.tool_result_message("a", "um"),
    provider.tool_result_message("b", "dois"),
    provider.assistant_message(string.repeat("x", 4000)),
    rules,
  ]
  fit(list.append(old, recent), 30).messages
  |> should.equal([system, rules, ..recent])
}

pub fn the_current_request_tool_rounds_and_images_stay_together_test() {
  let system = provider.system_message("persona")
  let user =
    provider.user_message_with_images("trabalho original", ["user-image"])
  let first = provider.assistant_message_with_tools("", [call("a"), call("b")])
  let first = provider.ChatMessage(..first, reasoning_content: Some("metadata"))
  let long = "começo" <> string.repeat("á", 40_000) <> "fim"
  let second = provider.tool_result_message("b", "retorno curto")
  let last = [
    provider.assistant_message_with_tools("", [call("c")]),
    provider.tool_result_message("c", string.repeat("y", 2800)),
    ..tool_images.message(["screenshot"])
  ]
  let all = [
    system,
    user,
    first,
    provider.tool_result_message("a", long),
    second,
    ..last
  ]
  let view = fit(all, 3500)
  let assert [s, u, a, reduced, b, ..tail] = view.messages
  #(s, u, a, b, tail) |> should.equal(#(system, user, first, second, last))
  reduced.tool_call_id |> should.equal(Some("a"))
  reduced.content |> string.starts_with("começo") |> should.be_true()
  reduced.content |> string.ends_with("fim") |> should.be_true()
  reduced.content |> string.contains("reduzida") |> should.be_true()
  { view.prompt_tokens <= 3500 } |> should.be_true()
  let assert [_, _, _, original, ..] = all
  original.content |> should.equal(long)
}

pub fn a_large_tool_schema_counts_and_a_protected_request_is_never_cut_test() {
  let tool = provider.new_tool("test", string.repeat("a", 1600), [])
  let user = provider.user_message("indivisível")
  let sys = provider.system_message("s")
  let messages = [
    sys,
    provider.user_message("old"),
    provider.assistant_message("ok"),
    user,
  ]
  let view = context_window.fit(messages, [tool], 20, tool_images.caption)
  view.messages |> should.equal([sys, user])
  { view.prompt_tokens > 400 } |> should.be_true()
  let protected = [sys, provider.user_message(string.repeat("b", 20_000))]
  fit(protected, 10).messages |> should.equal(protected)
}
