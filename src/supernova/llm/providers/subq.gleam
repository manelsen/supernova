//// SubQ: the Savant models through their OpenAI-compatible chat endpoint
//// (docs.subq.ai, "Chat Completions API").
////
//// ```yaml
//// providers:
////   subq:
////     model: subq-savant-1.4
////     thinking_level: low   # reasoning_effort: low, high (default) or max
////     # api_key via SUPERNOVA_PROVIDER_SUBQ_API_KEY
////     # base_url may move the path, never the host: https://api.subq.ai/...
//// ```
////
//// Temperature is fixed at 1 there (any other value is refused); the
//// request body sends none. Reasoning comes back in `message.reasoning`,
//// which is not kept.

import gleam/option.{None, Some}
import gleam/string
import supernova/llm/provider
import supernova/llm/providers/openai_compatible

pub const default_url = "https://api.subq.ai/v1/chat/completions"

const host = "https://api.subq.ai/"

pub fn chat(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
) -> Result(provider.ChatResponse, provider.LLMError) {
  let url = option.unwrap(config.base_url, default_url)
  case config.api_key, string.starts_with(url, host) {
    None, _ ->
      Error(provider.ConfigError(reason: "No API key configured for subq"))
    Some(_), False ->
      Error(provider.ConfigError(
        reason: "Refusing to send the subq API key outside " <> host,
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
