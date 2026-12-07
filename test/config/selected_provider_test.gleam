//// The provider every agent uses must be usable before the runtime starts.

import envoy
import gleam/dict
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/config

fn with_providers(
  providers: List(#(String, config.ProviderConfig)),
) -> config.Config {
  config.Config(..config.default_config(), providers: dict.from_list(providers))
}

fn provider(kind: config.Provider, key) -> config.ProviderConfig {
  config.ProviderConfig(
    thinking_level: None,
    provider: kind,
    api_key: key,
    base_url: None,
    model: None,
    models: [],
    timeout_ms: 1000,
  )
}

pub fn selects_first_provider_by_name_test() {
  let cfg =
    with_providers([
      #("mistral", provider(config.Mistral, Some("k1"))),
      #("anthropic", provider(config.Anthropic, Some("k2"))),
    ])
  let assert Ok(#(name, _)) = config.selected_provider(cfg)
  name |> should.equal("anthropic")
}

pub fn refuses_selected_provider_without_key_test() {
  let cfg =
    with_providers([
      #("mistral", provider(config.Mistral, Some("k1"))),
      #("anthropic", provider(config.Anthropic, None)),
    ])
  let assert Error(message) = config.selected_provider(cfg)
  string.contains(message, "SUPERNOVA_PROVIDER_ANTHROPIC_API_KEY")
  |> should.be_true()
  string.contains(message, "mistral") |> should.be_true()
}

pub fn blank_key_counts_as_missing_test() {
  let cfg =
    with_providers([#("opencode-zen", provider(config.OpenCodeZen, Some("  ")))])
  let assert Error(message) = config.selected_provider(cfg)
  string.contains(message, "SUPERNOVA_PROVIDER_OPENCODE_ZEN_API_KEY")
  |> should.be_true()
}

pub fn keyless_providers_are_accepted_test() {
  let cfg = with_providers([#("local", provider(config.Ollama, None))])
  let assert Ok(#("local", _)) = config.selected_provider(cfg)
  let cfg = with_providers([#("mock", provider(config.Mock, None))])
  let assert Ok(#("mock", _)) = config.selected_provider(cfg)
}

pub fn no_provider_is_an_error_test() {
  let assert Error(message) = config.selected_provider(with_providers([]))
  string.contains(message, "no LLM providers configured") |> should.be_true()
}

pub fn enabled_channel_without_credentials_is_reported_test() {
  let base = config.default_config()
  let cfg =
    config.Config(
      ..base,
      telegram: config.TelegramConfig(
        enabled: True,
        token: None,
        base_url: None,
      ),
      mattermost: config.MattermostConfig(
        enabled: True,
        token: Some("t"),
        base_url: None,
      ),
    )
  config.incomplete_channels(cfg)
  |> should.equal([
    #("telegram", "enabled but missing token"),
    #("mattermost", "enabled but missing base_url"),
  ])
}

pub fn disabled_or_complete_channels_are_not_reported_test() {
  let base = config.default_config()
  let cfg =
    config.Config(
      ..base,
      telegram: config.TelegramConfig(
        enabled: True,
        token: Some("t"),
        base_url: None,
      ),
    )
  config.incomplete_channels(cfg) |> should.equal([])
}

// The YAML's "${VAR}" placeholders, as supernova.yaml.example documents
// them: the block's name no longer has to match the variable's.
pub fn a_placeholder_key_is_read_from_the_environment_test() {
  envoy.set("SUPERNOVA_TEST_PLACEHOLDER_KEY", "chave-de-teste")
  let assert Ok(loaded) =
    config.parse_yaml(
      "
providers:
  deepseek:
    provider: opencode_go
    api_key: \"${SUPERNOVA_TEST_PLACEHOLDER_KEY}\"
    model: deepseek-v4.1-flash
",
    )
  envoy.unset("SUPERNOVA_TEST_PLACEHOLDER_KEY")
  let assert Ok(#(name, chosen)) = config.selected_provider(loaded)
  name |> should.equal("deepseek")
  chosen.api_key |> should.equal(Some("chave-de-teste"))
}

pub fn a_placeholder_without_its_variable_is_no_key_test() {
  envoy.unset("SUPERNOVA_TEST_MISSING_KEY")
  let assert Ok(loaded) =
    config.parse_yaml(
      "
providers:
  deepseek:
    provider: opencode_go
    api_key: \"${SUPERNOVA_TEST_MISSING_KEY}\"
",
    )
  let assert Error(reason) = config.selected_provider(loaded)
  string.contains(reason, "has no API key") |> should.be_true
}

pub fn a_plain_key_is_kept_as_it_is_test() {
  let assert Ok(loaded) =
    config.parse_yaml(
      "
providers:
  deepseek:
    provider: opencode_go
    api_key: \"abc$def\"
",
    )
  let assert Ok(#(_, chosen)) = config.selected_provider(loaded)
  chosen.api_key |> should.equal(Some("abc$def"))
}
