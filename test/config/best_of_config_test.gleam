//// `best_of` in the yaml (docs/rfc/RFC-best-of-3.md, 6): off by default, the
//// three candidates of D1, the 0,15 margin of D8, the decider of D2 and the
//// reserve of D9. The boot refuses an enabled `best_of` whose decider (or
//// reserve) has no key, the same way it refuses a `recall` without one: the
//// turn would otherwise find out in the middle of a conversation.

import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/config

fn parsed(yaml: String) -> config.Config {
  let assert Ok(cfg) = config.parse_yaml(yaml)
  cfg
}

fn with_decider_key(cfg: config.Config, key: String) -> config.Config {
  config.Config(
    ..cfg,
    best_of: config.BestOfConfig(
      ..cfg.best_of,
      decider: config.DeciderConfig(..cfg.best_of.decider, api_key: Some(key)),
    ),
  )
}

fn with_reserve(
  cfg: config.Config,
  reserve: config.DeciderConfig,
) -> config.Config {
  config.Config(
    ..cfg,
    best_of: config.BestOfConfig(..cfg.best_of, reserve: Some(reserve)),
  )
}

pub fn off_by_default_with_the_values_of_the_rfc_test() {
  let best_of = parsed("data_dir: d\n").best_of
  best_of.enabled |> should.be_false()
  best_of.candidates |> should.equal(3)
  best_of.margin |> should.equal(0.15)
  best_of.generation_timeout_ms |> should.equal(60_000)
  best_of.decision_timeout_ms |> should.equal(20_000)
  best_of.decider.provider |> should.equal("perplexity")
  best_of.decider.model |> should.equal(None)
  best_of.reserve |> should.equal(None)
}

pub fn the_yaml_carries_all_of_them_test() {
  let best_of =
    parsed(
      "best_of:\n"
      <> "  enabled: true\n"
      <> "  candidates: 5\n"
      <> "  margin: 0.0\n"
      <> "  generation_timeout_ms: 45000\n"
      <> "  decision_timeout_ms: 8000\n"
      <> "  decider:\n"
      <> "    provider: gemini\n"
      <> "    model: gemini-decision-1-preview\n"
      <> "    reserve:\n"
      <> "      provider: perplexity\n"
      <> "      model: pplx-decider-v1.3\n",
    ).best_of
  best_of.enabled |> should.be_true()
  best_of.candidates |> should.equal(5)
  // Zero is a value, not "unset": D8 turns the tie-break off with it.
  best_of.margin |> should.equal(0.0)
  best_of.generation_timeout_ms |> should.equal(45_000)
  best_of.decision_timeout_ms |> should.equal(8000)
  best_of.decider.provider |> should.equal("gemini")
  best_of.decider.model |> should.equal(Some("gemini-decision-1-preview"))
  case best_of.reserve {
    Some(reserve) -> {
      reserve.provider |> should.equal("perplexity")
      reserve.model |> should.equal(Some("pplx-decider-v1.3"))
    }
    None -> should.fail()
  }
}

pub fn the_yaml_alone_changes_nothing_test() {
  // Off is off: a half-filled section never stops the boot.
  config.validate_best_of(parsed("best_of:\n  enabled: false\n"))
  |> should.equal(Ok(Nil))
  config.validate_best_of(parsed("data_dir: d\n")) |> should.equal(Ok(Nil))
  // Even a section that names a decider without a key is fine while off.
  config.validate_best_of(parsed(
    "best_of:\n  enabled: false\n  decider:\n    provider: gemini\n",
  ))
  |> should.equal(Ok(Nil))
}

pub fn enabled_without_the_deciders_key_stops_the_boot_test() {
  let on = parsed("best_of:\n  enabled: true\n")
  case config.validate_best_of(on) {
    Ok(_) -> should.fail()
    Error(message) -> {
      should.be_true(string.contains(
        message,
        "SUPERNOVA_PROVIDER_PERPLEXITY_API_KEY",
      ))
      should.be_true(string.contains(message, "best_of.decider.enabled"))
    }
  }
  config.validate_best_of(with_decider_key(on, "sk-test"))
  |> should.equal(Ok(Nil))
}

pub fn the_message_names_the_key_of_the_configured_provider_test() {
  let gemini =
    parsed("best_of:\n  enabled: true\n  decider:\n    provider: gemini\n")
  case config.validate_best_of(gemini) {
    Ok(_) -> should.fail()
    Error(message) ->
      should.be_true(string.contains(
        message,
        "SUPERNOVA_PROVIDER_GEMINI_API_KEY",
      ))
  }
}

pub fn an_unknown_decider_is_refused_even_with_a_key_test() {
  let unknown =
    parsed("best_of:\n  enabled: true\n  decider:\n    provider: subq\n")
  case config.validate_best_of(unknown) {
    Ok(_) -> should.fail()
    Error(message) -> should.be_true(string.contains(message, "subq"))
  }
}

pub fn the_reserve_also_needs_its_key_test() {
  let on = with_decider_key(parsed("best_of:\n  enabled: true\n"), "sk-test")
  let with_gemini_reserve =
    with_reserve(
      on,
      config.DeciderConfig(provider: "gemini", model: None, api_key: None),
    )
  case config.validate_best_of(with_gemini_reserve) {
    Ok(_) -> should.fail()
    Error(message) ->
      should.be_true(string.contains(
        message,
        "SUPERNOVA_PROVIDER_GEMINI_API_KEY",
      ))
  }
  // The same reserve, with a key: a reserve that can be called is a reserve.
  config.validate_best_of(with_reserve(
    on,
    config.DeciderConfig(
      provider: "gemini",
      model: None,
      api_key: Some("sk-gemini"),
    ),
  ))
  |> should.equal(Ok(Nil))
}

pub fn an_unknown_reserve_is_refused_test() {
  let on = with_decider_key(parsed("best_of:\n  enabled: true\n"), "sk-test")
  case
    config.validate_best_of(with_reserve(
      on,
      config.DeciderConfig(
        provider: "savant",
        model: None,
        api_key: Some("sk-savant"),
      ),
    ))
  {
    Ok(_) -> should.fail()
    Error(message) -> should.be_true(string.contains(message, "savant"))
  }
}

pub fn a_best_of_one_is_not_a_choice_test() {
  let two = parsed("best_of:\n  enabled: true\n  candidates: 2\n")
  config.validate_best_of(with_decider_key(two, "sk-test"))
  |> should.equal(Ok(Nil))
  let five = parsed("best_of:\n  enabled: true\n  candidates: 5\n")
  config.validate_best_of(with_decider_key(five, "sk-test"))
  |> should.equal(Ok(Nil))

  let one = parsed("best_of:\n  enabled: true\n  candidates: 1\n")
  config.validate_best_of(with_decider_key(one, "sk-test"))
  |> should.be_error()
  let six = parsed("best_of:\n  enabled: true\n  candidates: 6\n")
  config.validate_best_of(with_decider_key(six, "sk-test"))
  |> should.be_error()
}

pub fn the_margin_is_a_difference_of_risk_test() {
  let negative = parsed("best_of:\n  enabled: true\n  margin: -0.1\n")
  config.validate_best_of(with_decider_key(negative, "sk-test"))
  |> should.be_error()
  let above_one = parsed("best_of:\n  enabled: true\n  margin: 1.1\n")
  config.validate_best_of(with_decider_key(above_one, "sk-test"))
  |> should.be_error()
  let zero = parsed("best_of:\n  enabled: true\n  margin: 0.0\n")
  config.validate_best_of(with_decider_key(zero, "sk-test"))
  |> should.equal(Ok(Nil))
}

pub fn a_timeout_below_one_millisecond_is_a_live_lock_test() {
  let zero =
    parsed(
      "best_of:\n"
      <> "  enabled: true\n"
      <> "  generation_timeout_ms: 0\n"
      <> "  decision_timeout_ms: 0\n",
    )
  let cfg = with_decider_key(zero, "sk-test")
  cfg.best_of.generation_timeout_ms |> should.equal(1)
  cfg.best_of.decision_timeout_ms |> should.equal(1)
  config.validate_best_of(cfg) |> should.equal(Ok(Nil))
}
