//// The Best-of-3 as the boot sets it up (docs/rfc/RFC-best-of-3.md, 5 and 6):
//// the endpoints of the decider and of the reserve, the transport they answer
//// on, and the numbers of `best_of`.
////
//// Nothing here calls anything: the boot hands the transport in, and a test
//// hands a fake one.

import gleam/option.{type Option, None, Some}
import supernova/best_of/types
import supernova/config
import supernova/decision/pure
import supernova/decision/types as decision

/// The settings when `best_of.enabled` is on and the decider has its key; None
/// when it is off, which is the default (D6).
pub fn settings(
  cfg: config.Config,
  transport: decision.Transport,
) -> Option(types.Settings) {
  case cfg.best_of.enabled, endpoint(cfg.best_of.decider) {
    True, Some(decider) ->
      Some(types.Settings(
        decider: decider,
        reserve: case cfg.best_of.reserve {
          None -> None
          Some(reserve) -> endpoint(reserve)
        },
        transport: transport,
        candidates: cfg.best_of.candidates,
        margin: cfg.best_of.margin,
        generation_timeout_ms: cfg.best_of.generation_timeout_ms,
        decision_timeout_ms: cfg.best_of.decision_timeout_ms,
      ))
    _, _ -> None
  }
}

/// A configured endpoint whose key is missing has none: the boot refuses that
/// configuration before getting here (`config.validate_best_of`), and a
/// reserve that cannot be called is no reserve (D9).
fn endpoint(decider: config.DeciderConfig) -> Option(decision.Endpoint) {
  case decider.api_key {
    None -> None
    Some(key) ->
      Some(pure.endpoint_with_model(
        provider(decider.provider),
        key,
        decider.model,
      ))
  }
}

/// The providers `decision/` speaks; anything else was refused by the boot.
fn provider(name: String) -> decision.Provider {
  case name {
    "gemini" -> decision.Gemini
    _ -> decision.Perplexity
  }
}
