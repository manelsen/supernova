//// OpenCode Go: the OpenCode subscription for open models (DeepSeek, GLM,
//// Kimi, MiniMax...), through its OpenAI-compatible chat endpoint.
////
//// ```yaml
//// providers:
////   opencode_go:
////     model: deepseek-v4.1-flash
////     # api_key via SUPERNOVA_PROVIDER_OPENCODE_GO_API_KEY
////     # base_url may move the path, never the host: https://opencode.ai/...
//// ```

import gleam/option.{None, Some}
import gleam/string
import supernova/llm/provider
import supernova/llm/providers/openai_compatible

/// The Go chat endpoint.
pub const default_url = "https://opencode.ai/zen/go/v1/chat/completions"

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
        extra_headers: [],
      )
  }
}
