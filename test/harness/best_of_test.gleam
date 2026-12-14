//// The bench that decides whether the Best-of-3 gets turned on has to run the
//// same conversation twice: once with it off, once with it on. The agent reads
//// the settings from the environment the boot publishes (`Ambiente.best_of`),
//// and until now the harness never published anything — both passes ran one
//// generation and the report compared the same thing with itself.
////
//// These tests fix the seam both sides go through: the `best_of` section of
//// `harness.yaml`, the settings built from it (with the key handed in, so no
//// test reads the environment), and the environment the engine hands to the
//// executor.

import gleam/erlang/process
import gleam/float
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleeunit/should
import supernova/best_of/types as best_of_types
import supernova/casca/closed_group_global
import supernova/config
import supernova/core/executor
import supernova/decision/pure as decision_pure
import supernova/decision/types as decision
import supernova/harness/best_of
import supernova/harness/config as harness_config
import supernova/llm/provider

const harness_yaml =
  "agent:
  provider: deepseek
  model: deepseek-v4.1-flash
persona:
  cli: omp
  model: mistral/deepseek-v4-1-flash-1017
judge:
  cli: claude
  executable: claude
  model: opus
"

const harness_yaml_com_best_of =
  "agent:
  provider: deepseek
  model: deepseek-v4.1-flash
persona:
  cli: omp
  model: mistral/deepseek-v4-1-flash-1017
judge:
  cli: claude
  executable: claude
  model: opus
best_of:
  enabled: true
  candidates: 3
  margin: 0.15
  decider:
    provider: perplexity
  reserve:
    provider: gemini
"

fn best_of_config(
  enabled: Bool,
  reserve: Option(config.DeciderConfig),
) -> config.BestOfConfig {
  config.BestOfConfig(
    enabled: enabled,
    candidates: 3,
    margin: 0.15,
    generation_timeout_ms: 60_000,
    decision_timeout_ms: 20_000,
    decider: config.DeciderConfig(
      provider: "perplexity",
      model: None,
      api_key: None,
    ),
    reserve: reserve,
  )
}

fn transport(
  _url: String,
  _headers: List(#(String, String)),
  _body: String,
) -> Result(#(Int, String), String) {
  Ok(#(200, "{\"answers\":{}}"))
}

/// Without the section there is nothing to turn on: the harness stays exactly
/// as it was, one call per turn.
pub fn a_harness_without_the_section_has_no_best_of_test() {
  let assert Ok(cfg) = harness_config.parse(harness_yaml)
  cfg.best_of |> should.equal(None)
}

/// With the section, every number the executor needs is read from it — the
/// same shape `supernova.yaml` uses, so one document explains both.
pub fn the_harness_reads_the_best_of_section_test() {
  let assert Ok(cfg) = harness_config.parse(harness_yaml_com_best_of)
  let assert Some(best_of) = cfg.best_of
  best_of.enabled |> should.be_true()
  best_of.candidates |> should.equal(3)
  best_of.margin |> should.equal(0.15)
  best_of.decider.provider |> should.equal("perplexity")
  let assert Some(reserve) = best_of.reserve
  reserve.provider |> should.equal("gemini")
}

/// Off is the default and publishes nothing: a previous pass's settings must
/// not survive into this one, or the "off" side of the bench would run with
/// three generations and the comparison would be a lie.
pub fn best_of_off_publishes_nothing_test() {
  closed_group_global.set_best_of(best_of_types.Settings(
    decider: decision_pure.endpoint(decision.Gemini, "k"),
    reserve: None,
    transport: transport,
    candidates: 3,
    margin: 0.15,
    generation_timeout_ms: 1000,
    decision_timeout_ms: 1000,
  ))
  let assert Ok(published) =
    best_of.settings(best_of_config(False, None), transport, fn(_key) {
      Ok("chave")
    })
  published |> should.equal(None)
  best_of.publish(published)
  closed_group_global.ambiente().best_of() |> should.equal(None)
}

/// A pass with it on refuses to start without the decider's key, naming the
/// variable — the same fail-closed rule the boot applies (AGENTS.md). The
/// alternative is a bench that runs and reports a judge that never judged.
pub fn best_of_on_without_the_decider_key_is_refused_test() {
  let assert Error(reason) =
    best_of.settings(best_of_config(True, None), transport, fn(_key) {
      Error(Nil)
    })
  reason
  |> should.equal(
    "best_of.decider needs SUPERNOVA_PROVIDER_PERPLEXITY_API_KEY: the "
    <> "candidates are sent to it, so it is a paid key",
  )
}

/// The seam the engine reads: the same `ambiente()` it passes to the executor
/// carries the settings, with the decider's key, so a turn in the harness runs
/// the three generations the real turn runs.
pub fn the_environment_the_engine_hands_over_carries_the_settings_test() {
  let keys = fn(env: String) {
    case env {
      "SUPERNOVA_PROVIDER_PERPLEXITY_API_KEY" -> Ok("chave-principal")
      _ -> Ok("chave-reserva")
    }
  }
  let assert Ok(Some(settings)) =
    best_of.settings(
      best_of_config(
        True,
        Some(config.DeciderConfig(
          provider: "gemini",
          model: None,
          api_key: None,
        )),
      ),
      transport,
      keys,
    )
  best_of.publish(Some(settings))

  let assert Some(published) = closed_group_global.ambiente().best_of()
  published.candidates |> should.equal(3)
  published.decider.api_key |> should.equal("chave-principal")
  let assert Some(reserve) = published.reserve
  reserve.api_key |> should.equal("chave-reserva")

  // And the pass is not left behind: the next one starts from nothing.
  best_of.publish(None)
  closed_group_global.ambiente().best_of() |> should.equal(None)
}

// ============================================================================
// A prova de ponta: o turno que o harness roda é o turno com três candidatas
// ============================================================================

const faults = [
  "false_action",
  "invented_fact",
  "swapped_detail",
  "invented_mechanic",
  "bad_size_or_tone",
]

fn answers_body(probability: Float) -> String {
  let entries =
    list.map(faults, fn(key) {
      "\"" <> key <> "\":{\"noul\":" <> float.to_string(probability) <> "}"
    })
  "{\"answers\":{"
  <> string.join(entries, ",")
  <> "},\"usage\":{\"input_tokens\":320}}"
}

fn mock_config() -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "mock",
    api_key: None,
    base_url: None,
    default_model: "mock-model",
  )
}

fn drain(subject: process.Subject(a), acc: List(a)) -> List(a) {
  case process.receive(subject, 0) {
    Ok(value) -> drain(subject, [value, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

/// What the bench promises: the same conversation, the same turn, and the only
/// difference between the two passes is how many generations ran. With the
/// settings published, three candidates are generated and judged — three
/// judgement calls, one per candidate (D7). With them cleared, the turn makes a
/// single call and asks nobody.
pub fn a_published_pass_runs_three_generations_and_a_cleared_one_runs_one_test() {
  let seen = process.new_subject()
  // Riscos distintos por candidata: a segunda é a limpa e as outras não, então
  // a margem da D8 não abre desempate e cada chamada aqui é um julgamento.
  let judge = fn(_url: String, _headers: List(#(String, String)), body: String) {
    process.send(seen, body)
    let probability = case string.contains(body, "candidato 2") {
      True -> 0.0
      False ->
        case string.contains(body, "candidato 1") {
          True -> 0.5
          False -> 0.9
        }
    }
    Ok(#(200, answers_body(probability)))
  }
  let with_best_of =
    best_of_types.Settings(
      decider: decision_pure.endpoint(decision.Perplexity, "chave"),
      reserve: None,
      transport: judge,
      candidates: 3,
      margin: 0.15,
      generation_timeout_ms: 5000,
      decision_timeout_ms: 5000,
    )
  best_of.publish(Some(with_best_of))
  let assert Ok(_) =
    executor.run_with_context(
      [provider.user_message("[mock-candidatos:t50] conte uma história")],
      mock_config(),
      [],
      executor.empty_run_context(),
      ambiente: closed_group_global.ambiente(),
    )
  // Três julgamentos: um por candidata, nunca um prompt com as três (D7).
  drain(seen, []) |> list.length |> should.equal(3)

  // A passada seguinte, sem o Best-of-3: um turno de uma chamada, e o juiz não
  // é chamado nenhuma vez.
  best_of.publish(None)
  let assert Ok(_) =
    executor.run_with_context(
      [provider.user_message("[mock-candidatos:t51] conte uma história")],
      mock_config(),
      [],
      executor.empty_run_context(),
      ambiente: closed_group_global.ambiente(),
    )
  drain(seen, []) |> list.length |> should.equal(0)
}
