//// The Best-of-3 in the bench (PRD-best-of-3, E4 and D10). The bench compares
//// two configurations of the same conversation, and the only difference
//// between the passes is what is published here: with it on, every turn of the
//// scenario runs the three generations the real turn runs; with it off, one.
////
//// Nothing in this module calls anything: the transport and the key lookup
//// come in, so a test hands a fake of each.

import gleam/option.{type Option, None, Some}
import gleam/result
import supernova/best_of/types
import supernova/casca/closed_group_global
import supernova/config
import supernova/decision/pure
import supernova/decision/types as decision

/// The settings for this pass, or None when `best_of.enabled` is off (D6).
///
/// A pass that asks for the Best-of-3 without the decider's key fails here,
/// naming the variable: a bench that runs without a judge would report a
/// judged turn that never was judged. The boot applies the same rule
/// (`config.validate_best_of`).
pub fn settings(
  cfg: config.BestOfConfig,
  transport: decision.Transport,
  get_key: fn(String) -> Result(String, Nil),
) -> Result(Option(types.Settings), String) {
  case cfg.enabled {
    False -> Ok(None)
    True -> {
      use decider <- result.try(endpoint(
        "best_of.decider",
        cfg.decider,
        get_key,
      ))
      use reserve <- result.try(case cfg.reserve {
        None -> Ok(None)
        Some(reserve) ->
          endpoint("best_of.reserve", reserve, get_key)
          |> result.map(Some)
      })
      Ok(
        Some(types.Settings(
          decider: decider,
          reserve: reserve,
          transport: transport,
          candidates: cfg.candidates,
          margin: cfg.margin,
          generation_timeout_ms: cfg.generation_timeout_ms,
          decision_timeout_ms: cfg.decision_timeout_ms,
        )),
      )
    }
  }
}

/// Publish what this pass runs with, and nothing at all when it runs without
/// the Best-of-3: `None` also clears whatever a previous pass left, so the two
/// configurations never share state.
pub fn publish(published: Option(types.Settings)) -> Nil {
  case published {
    Some(settings) -> closed_group_global.set_best_of(settings)
    None -> closed_group_global.clear_best_of()
  }
}

fn endpoint(
  label: String,
  decider: config.DeciderConfig,
  get_key: fn(String) -> Result(String, Nil),
) -> Result(decision.Endpoint, String) {
  let env = config.decision_key_env(decider.provider)
  let key = case decider.api_key {
    Some(key) -> Ok(key)
    None -> get_key(env)
  }
  case key {
    Ok(key) ->
      Ok(pure.endpoint_with_model(
        provider(decider.provider),
        key,
        decider.model,
      ))
    Error(_) ->
      Error(
        label
        <> " needs "
        <> env
        <> ": the candidates are sent to it, so it is a paid key",
      )
  }
}

/// The providers `decision/` speaks; the boot refuses anything else before
/// getting here.
fn provider(name: String) -> decision.Provider {
  case name {
    "gemini" -> decision.Gemini
    _ -> decision.Perplexity
  }
}
