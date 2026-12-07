//// OpenCode Go: the OpenCode subscription for open models (DeepSeek, GLM,
//// Kimi, MiniMax...), through its OpenAI-compatible chat endpoint.
////
//// ```yaml
//// providers:
////   opencode_go:
////     model: deepseek-v4.1-flash
////     # api_key via SUPERNOVA_PROVIDER_OPENCODE_GO_API_KEY
////     # base_url may move the path, never the host: https://opencode.ai/...
////     # Go is meant for coding agents: check its terms before other uses.
//// ```

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import supernova/llm/provider
import supernova/llm/providers/openai_compatible

/// The Go chat endpoint (docs: opencode.ai/docs/console/go, "Endpoints").
pub const default_url =
  "https://opencode.ai/inference/go/openai/v1/chat/completions"

const host = "https://opencode.ai/"

pub fn chat(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
) -> Result(provider.ChatResponse, provider.LLMError) {
  let url = option.unwrap(config.base_url, default_url)
  case config.api_key, string.starts_with(url, host) {
    None, _ ->
      Error(provider.ConfigError(
        reason: "No API key configured for opencode_go",
      ))
    Some(_), False ->
      Error(provider.ConfigError(
        reason: "Refusing to send the opencode_go API key outside " <> host,
      ))
    Some(_), True ->
      openai_compatible.chat(
        messages,
        config,
        tools,
        base_url: url,
        extra_headers: headers(messages),
      )
  }
}

/// Go asks for a stable session per conversation, to route the requests and
/// reuse their prompt cache, and for a client named by its own user agent.
/// The session is a hash of the start of the system prompt: the same for
/// every turn of an agent, different from one agent to another.
pub fn headers(
  messages: List(provider.ChatMessage),
) -> List(#(String, String)) {
  let system =
    messages
    |> list.find(fn(m) { m.role == "system" })
    |> option.from_result
    |> option.map(fn(m) { string.slice(m.content, 0, 2000) })
    |> option.unwrap("")
  [
    #(
      "x-opencode-session",
      "supernova-" <> string.slice(sha256_hex(system), 0, 32),
    ),
    #("user-agent", "supernova/1.0"),
  ]
}

@external(erlang, "supernova_self_ffi", "sha256_hex")
fn sha256_hex(value: String) -> String
