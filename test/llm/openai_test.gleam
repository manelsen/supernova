//// Tests for the OpenAI provider.

import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/llm/provider
import supernova/llm/providers/openai

pub fn build_request_body_test() {
  let messages = [provider.user_message("Hello")]
  let body = openai.build_request_body(messages, "gpt-4o", [])

  string.contains(body, "\"model\":\"gpt-4o\"")
  |> should.equal(True)

  string.contains(body, "\"role\":\"user\"")
  |> should.equal(True)

  string.contains(body, "\"content\":\"Hello\"")
  |> should.equal(True)
}

pub fn build_request_body_with_tools_test() {
  let messages = [provider.user_message("What's the weather?")]
  let tools = [
    provider.new_tool(
      name: "get_weather",
      description: "Get weather",
      parameters: [provider.string_param("city", "City name", True)],
    ),
  ]

  let body = openai.build_request_body(messages, "gpt-4o", tools)

  string.contains(body, "\"tools\"")
  |> should.equal(True)

  string.contains(body, "\"get_weather\"")
  |> should.equal(True)
}

pub fn parse_response_test() {
  let json =
    "{\"id\":\"chatcmpl-123\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"Hi there!\"}}],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5}}"

  let result = openai.parse_response(json)

  case result {
    Ok(response) -> {
      response.role
      |> should.equal("assistant")

      response.content
      |> should.equal("Hi there!")
    }
    Error(_) -> should.fail()
  }
}

pub fn parse_response_with_tool_calls_test() {
  let json =
    "{\"id\":\"chatcmpl-456\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"get_weather\",\"arguments\":\"{\\\"city\\\":\\\"Lisbon\\\"}\"}}]}}]}"

  let result = openai.parse_response(json)

  case result {
    Ok(response) -> {
      response.role
      |> should.equal("assistant")

      case response.tool_calls {
        Some(calls) -> {
          calls
          |> should.equal([
            provider.ToolCall(
              id: "call_1",
              name: "get_weather",
              arguments: "{\"city\":\"Lisbon\"}",
            ),
          ])
        }
        None -> should.fail()
      }
    }
    Error(_) -> should.fail()
  }
}

pub fn parse_error_response_test() {
  let json =
    "{\"error\":{\"message\":\"Invalid API key\",\"type\":\"authentication_error\"}}"

  let result = openai.parse_response(json)

  result
  |> should.be_error
}

pub fn the_usage_with_the_cache_is_read_test() {
  let assert Ok(response) =
    openai.parse_response(
      "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}],"
      <> "\"usage\":{\"prompt_tokens\":24610,\"completion_tokens\":2,"
      <> "\"prompt_tokens_details\":{\"cached_tokens\":24576},"
      <> "\"completion_tokens_details\":{\"reasoning_tokens\":0}}}",
    )
  response.usage
  |> should.equal(
    Some(provider.Usage(
      input_tokens: 24_610,
      cached_tokens: 24_576,
      output_tokens: 2,
    )),
  )
}

pub fn a_usage_without_cache_details_has_no_cached_tokens_test() {
  let assert Ok(response) =
    openai.parse_response(
      "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}],"
      <> "\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":7}}",
    )
  response.usage
  |> should.equal(
    Some(provider.Usage(input_tokens: 100, cached_tokens: 0, output_tokens: 7)),
  )
}

pub fn a_response_without_usage_has_none_test() {
  let assert Ok(response) =
    openai.parse_response(
      "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"ok\"}}]}",
    )
  response.usage |> should.equal(None)
}

pub fn the_reasoning_level_goes_as_reasoning_effort_test() {
  let messages = [provider.user_message("oi")]
  openai.request_body(messages, "deepseek-v4.1-flash", [], Some("low"))
  |> string.contains("\"reasoning_effort\":\"low\"")
  |> should.be_true
  openai.request_body(messages, "deepseek-v4.1-flash", [], None)
  |> string.contains("reasoning_effort")
  |> should.be_false
}

pub fn a_content_in_parts_keeps_the_text_and_the_thinking_test() {
  let assert Ok(response) =
    openai.parse_response(
      "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":["
      <> "{\"type\":\"thinking\",\"thinking\":[{\"type\":\"text\",\"text\":\"17*23=391.\"}],\"closed\":true},"
      <> "{\"type\":\"text\",\"text\":\"391\"}]}}]}",
    )
  response.content |> should.equal("391")
  response.reasoning_content |> should.equal(Some("17*23=391."))
}
