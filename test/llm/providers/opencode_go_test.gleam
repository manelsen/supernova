import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/config
import supernova/llm/provider
import supernova/llm/providers/opencode_go

fn go(api_key, base_url) -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "opencode_go",
    api_key: api_key,
    base_url: base_url,
    default_model: "deepseek-v4.1-flash",
  )
}

pub fn without_a_key_nothing_is_sent_test() {
  let assert Error(provider.ConfigError(reason)) =
    opencode_go.chat([provider.user_message("oi")], go(None, None), [])
  string.contains(reason, "opencode_go") |> should.be_true
}

pub fn the_key_never_leaves_opencode_test() {
  let assert Error(provider.ConfigError(reason)) =
    opencode_go.chat(
      [provider.user_message("oi")],
      go(Some("k"), Some("https://example.com/v1/chat/completions")),
      [],
    )
  string.contains(reason, "opencode.ai") |> should.be_true
}

pub fn the_config_knows_opencode_go_test() {
  let assert Ok(loaded) =
    config.parse_yaml(
      "
providers:
  opencode_go:
    provider: opencode_go
    model: deepseek-v4.1-flash
",
    )
  let assert Some(go) = config.get_provider(loaded, "opencode_go")
  go.provider |> should.equal(config.OpenCodeGo)
  config.provider_runtime_name(go.provider) |> should.equal("opencode_go")
  config.provider_env_key("opencode_go")
  |> should.equal("SUPERNOVA_PROVIDER_OPENCODE_GO_API_KEY")
}

pub fn the_go_endpoint_is_the_documented_one_test() {
  opencode_go.default_url
  |> should.equal("https://opencode.ai/inference/go/openai/v1/chat/completions")
}

pub fn each_agent_has_a_stable_session_and_the_client_names_itself_test() {
  let selene = [
    provider.system_message("Você é a Selene."),
    provider.user_message("oi"),
  ]
  let later = [
    provider.system_message("Você é a Selene."),
    provider.user_message("oi"),
    provider.assistant_message("olá"),
    provider.user_message("tudo bem?"),
  ]
  let lua = [
    provider.system_message("Você é a Lua."),
    provider.user_message("oi"),
  ]
  let session = fn(messages) {
    let assert Ok(id) =
      opencode_go.headers(messages)
      |> list.key_find("x-opencode-session")
    id
  }
  session(selene) |> should.equal(session(later))
  session(selene) |> should.not_equal(session(lua))
  list.key_find(opencode_go.headers(selene), "user-agent")
  |> should.equal(Ok("supernova/1.0"))
}
