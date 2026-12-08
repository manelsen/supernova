import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/config
import supernova/llm/provider
import supernova/llm/providers/subq

fn savant(api_key, base_url) -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "subq",
    api_key: api_key,
    base_url: base_url,
    default_model: "subq-savant-1.4",
  )
}

pub fn without_a_key_nothing_is_sent_test() {
  let assert Error(provider.ConfigError(reason)) =
    subq.chat([provider.user_message("oi")], savant(None, None), [])
  string.contains(reason, "subq") |> should.be_true
}

pub fn the_key_never_leaves_subq_test() {
  let assert Error(provider.ConfigError(reason)) =
    subq.chat(
      [provider.user_message("oi")],
      savant(Some("k"), Some("https://example.com/v1/chat/completions")),
      [],
    )
  string.contains(reason, "api.subq.ai") |> should.be_true
}

pub fn the_config_knows_subq_test() {
  let assert Ok(loaded) =
    config.parse_yaml(
      "
providers:
  subq:
    provider: subq
",
    )
  let assert Some(entry) = config.get_provider(loaded, "subq")
  entry.provider |> should.equal(config.SubQ)
  config.provider_default_model(entry.provider)
  |> should.equal("subq-savant-1.4")
  config.provider_runtime_name(entry.provider) |> should.equal("subq")
  config.provider_env_key("subq")
  |> should.equal("SUPERNOVA_PROVIDER_SUBQ_API_KEY")
}

pub fn the_endpoint_is_the_documented_one_test() {
  subq.default_url
  |> should.equal("https://api.subq.ai/v1/chat/completions")
}
