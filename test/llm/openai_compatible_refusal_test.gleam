//// A provider that answers with an error status refused the request: the
//// call was not billed, so it must not be charged as unconfirmed usage
//// (which the executor does for network failures).

import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/option.{None, Some}
import gleeunit/should
import mist
import supernova/adapters/channel_common_router as router
import supernova/core/executor
import supernova/llm/provider
import supernova/llm/providers/anthropic_compatible
import supernova/llm/providers/openai_compatible

fn refusing_server(status: Int, body: String) -> Int {
  let ports = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(_req: request.Request(mist.Connection)) {
      response.new(status)
      |> response.set_header("content-type", "application/json")
      |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
    })
    |> mist.bind("127.0.0.1")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(ports, port) })
    |> mist.start
  let assert Ok(port) = process.receive(ports, 5000)
  port
}

fn call(port: Int) {
  openai_compatible.chat(
    [provider.user_message("oi")],
    provider.ProviderConfig(
      name: "opencode_go",
      api_key: Some("chave"),
      base_url: None,
      default_model: "deepseek-v4.1-flash",
      thinking_level: None,
    ),
    [],
    base_url: "http://127.0.0.1:"
      <> int.to_string(port)
      <> "/v1/chat/completions",
    extra_headers: [],
  )
}

pub fn a_refused_key_is_an_api_error_not_a_network_failure_test() {
  let port =
    refusing_server(
      401,
      "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"SEGREDO\"}}",
    )
  let assert Error(error) = call(port)
  let assert provider.APIError(status, _) = error
  status |> should.equal(401)
  router.incident_text(executor.LLMError(error))
  |> should.equal(
    "o provedor do modelo recusou o pedido (status 401, authentication_error)",
  )
}

pub fn a_busy_provider_is_still_retried_test() {
  let port = refusing_server(503, "{\"error\":{\"type\":\"overloaded\"}}")
  let assert Error(error) = call(port)
  executor.provider_unavailable(error) |> should.be_true
}

// The same rule on the Anthropic-compatible path, which takes a URL.
pub fn the_anthropic_path_does_not_charge_a_refusal_test() {
  let port =
    refusing_server(
      401,
      "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\"}}",
    )
  let assert Error(provider.APIError(status, _)) =
    anthropic_compatible.chat(
      [provider.user_message("oi")],
      provider.ProviderConfig(
        name: "zen",
        api_key: Some("chave"),
        base_url: None,
        default_model: "modelo",
        thinking_level: None,
      ),
      [],
      base_url: "http://127.0.0.1:" <> int.to_string(port) <> "/v1/messages",
      extra_headers: [],
    )
  status |> should.equal(401)
}

// Zhipu and MiniMax have fixed URLs; they read the answer through the same
// rule: 200 is the body, any other status is a refusal (APIError).
pub fn an_answer_with_a_status_is_a_refusal_test() {
  provider.http_outcome(200, "{}") |> should.equal(Ok("{}"))
  provider.http_outcome(401, "nao")
  |> should.equal(Error(provider.APIError(401, "API error 401: nao")))
}
