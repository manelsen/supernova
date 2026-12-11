//// Slow trait drift driven by accumulated, decaying pressure.

import gleam/dict
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/config
import supernova/core/audit_log/types as audit_types
import supernova/core/closed_group/runtime as closed_runtime
import supernova/core/closed_group/types as closed_types
import supernova/core/executor
import supernova/llm/provider
import supernova/self/audit
import supernova/self/constellation
import supernova/self/core as self_core
import supernova/self/memory
import supernova/self/sampler
import supernova/self/template as prompt_template

const day_ms = 86_400_000

const prompt_path = "priv/reflection/drift_prompt.md"

pub type EffectivePressure {
  EffectivePressure(from: String, to: String, value: Float)
}

/// Decayed sum of the pressures in each direction. Repetition is not
/// discounted: persistence is what changes a self, and `above_threshold`
/// requires it on distinct days.
pub fn effective_pressures(
  pressures: List(memory.Pressure),
  now: Int,
  half_life_days: Float,
) -> List(EffectivePressure) {
  let half_life_ms = float.max(1.0, half_life_days) *. int.to_float(day_ms)
  pressures
  |> list.fold(dict.new(), fn(acc, item) {
    let age = float.max(0.0, int.to_float(now - item.at))
    let decay = case float.power(0.5, age /. half_life_ms) {
      Ok(value) -> value
      Error(_) -> 0.0
    }
    let value = item.strength *. decay
    let key = #(item.from, item.to)
    case dict.get(acc, key) {
      Ok(existing) -> dict.insert(acc, key, existing +. value)
      Error(_) -> dict.insert(acc, key, value)
    }
  })
  |> dict.to_list
  |> list.map(fn(pair) {
    let #(#(from, to), value) = pair
    EffectivePressure(from: from, to: to, value: value)
  })
  |> list.sort(fn(a, b) { float.compare(a.value, b.value) })
  |> list.reverse
}

/// Distinct days, within one half life of `now`, with pressure from `from`
/// toward `to`.
pub fn pressure_days(
  pressures: List(memory.Pressure),
  from: String,
  to: String,
  now: Int,
  half_life_days: Float,
) -> Int {
  let half_life_ms = float.max(1.0, half_life_days) *. int.to_float(day_ms)
  pressures
  |> list.filter(fn(item) {
    item.from == from
    && item.to == to
    && item.strength >. 0.0
    && item.at <= now
    && int.to_float(now - item.at) <=. half_life_ms
  })
  |> list.map(fn(item) { item.at / day_ms })
  |> list.unique
  |> list.length
}

pub fn effective_for(
  pressures: List(memory.Pressure),
  from: String,
  to: String,
  now: Int,
  half_life_days: Float,
) -> Float {
  effective_pressures(pressures, now, half_life_days)
  |> list.find(fn(item) { item.from == from && item.to == to })
  |> result.map(fn(item) { item.value })
  |> result.unwrap(0.0)
}

pub fn above_threshold(
  pressures: List(memory.Pressure),
  now: Int,
  drift: config.DriftConfig,
) -> Option(EffectivePressure) {
  case
    effective_pressures(pressures, now, drift.half_life_days)
    |> list.find(fn(item) {
      item.value >=. drift.threshold
      && pressure_days(pressures, item.from, item.to, now, drift.half_life_days)
      >= drift.min_pressure_days
    })
  {
    Ok(item) -> Some(item)
    Error(_) -> None
  }
}

pub fn eligible_at(
  born_at: Int,
  last_change_at: Int,
  now: Int,
  drift: config.DriftConfig,
) -> Bool {
  let baseline = int.max(born_at, last_change_at)
  now - baseline >= drift.min_interval_days * day_ms
}

pub fn coherent(
  traits: List(String),
  from: String,
  to: String,
  constellation: constellation.Constellation,
) -> Bool {
  let proposed =
    traits
    |> list.map(fn(id) {
      case id == from {
        True -> to
        False -> id
      }
    })
  sampler.coherence(constellation, proposed)
  >=. constellation.coherence_threshold
  && !sampler.has_absolute_incompatibility(constellation, proposed)
}

pub fn maybe_apply(
  data_dir: String,
  principal: String,
  llm_config: provider.ProviderConfig,
  now: Int,
  ambiente ambiente: closed_types.Ambiente,
) -> Result(Bool, String) {
  let drift_config = case ambiente.config() {
    Some(cfg) -> cfg.drift
    None -> config.default_drift_config()
  }
  use core <- result.try(case self_core.load(data_dir, principal) {
    Some(core) -> Ok(core)
    None -> Error("missing core")
  })
  use constellation <- result.try(
    constellation.load(self_core.constellation_path()),
  )
  let pressures = memory.pressures(data_dir, principal)
  let live_pressures =
    pressures
    |> list.filter(fn(item) {
      list.contains(core.traits, item.from)
      && !list.contains(core.traits, item.to)
    })
  case above_threshold(live_pressures, now, drift_config) {
    None -> Ok(False)
    Some(candidate) -> {
      let last_change = self_core.last_drift_at(data_dir, principal)
      case eligible_at(core.born_at, last_change, now, drift_config) {
        False -> Ok(False)
        True ->
          case
            coherent(core.traits, candidate.from, candidate.to, constellation)
          {
            False -> Ok(False)
            True ->
              apply_candidate(
                data_dir,
                principal,
                core,
                constellation,
                candidate,
                pressures,
                llm_config,
                now,
                ambiente:,
              )
          }
      }
    }
  }
}

fn apply_candidate(
  data_dir: String,
  principal: String,
  _core: self_core.Core,
  constellation: constellation.Constellation,
  candidate: EffectivePressure,
  pressures: List(memory.Pressure),
  llm_config: provider.ProviderConfig,
  now: Int,
  ambiente ambiente: closed_types.Ambiente,
) -> Result(Bool, String) {
  use template <- result.try(case read_file(prompt_path) {
    Ok(text) -> Ok(text)
    Error(_) -> {
      audit.record(
        principal,
        "drift_unavailable",
        prompt_path,
        audit_types.AuditFailure,
        "missing prompt",
        ambiente:,
      )
      Error("drift prompt unavailable")
    }
  })
  let reasons =
    pressures
    |> list.filter(fn(item) {
      item.from == candidate.from && item.to == candidate.to
    })
    |> list.map(fn(item) { "- " <> item.reason })
    |> string.join("\n")
  let prompt =
    prompt_template.render(template, [
      #("core", case self_core.read_prose(data_dir, principal) {
        Some(text) -> text
        None -> ""
      }),
      #("addenda", memory.addenda(data_dir, principal)),
      #("from", describe(constellation, candidate.from)),
      #("to", describe(constellation, candidate.to)),
      #("reasons", reasons),
    ])
  let messages = [
    provider.system_message(prompt),
    provider.user_message("Escreva o parágrafo agora."),
  ]
  use runtime <- result.try(case ambiente.runtime() {
    None -> {
      audit.record(
        principal,
        "drift_denied",
        "ledger",
        audit_types.AuditDenied,
        "runtime unavailable",
        ambiente:,
      )
      Error("runtime unavailable")
    }
    Some(runtime) -> Ok(runtime)
  })
  let context =
    closed_runtime.run_context(
      runtime,
      closed_types.PrincipalContext(principal_id: principal, role: "member"),
      ambiente:,
    )
  let run_context =
    executor.RunContext(
      ..context,
      purpose: "drift",
      call_id_override: Some("drift:" <> principal <> ":" <> int.to_string(now)),
    )
  case
    executor.run_with_context(messages, llm_config, [], run_context, ambiente:)
  {
    Error(executor.PolicyDenied(reason)) -> {
      audit.record(
        principal,
        "drift_denied",
        "ledger",
        audit_types.AuditDenied,
        reason,
        ambiente:,
      )
      Error(reason)
    }
    Error(_) -> {
      audit.record(
        principal,
        "drift_failed",
        "llm",
        audit_types.AuditFailure,
        "llm error",
        ambiente:,
      )
      Error("llm error")
    }
    Ok(response) -> {
      let addendum = string.trim(response.content)
      case validate_addendum(addendum) {
        Error(reason) -> {
          audit.record(
            principal,
            "drift_rejected",
            principal,
            audit_types.AuditDenied,
            reason,
            ambiente:,
          )
          Ok(False)
        }
        Ok(valid_addendum) -> {
          use _ <- result.try(self_core.write_drift_pending(
            data_dir,
            principal,
            self_core.DriftPending(
              from: candidate.from,
              to: candidate.to,
              addendum: valid_addendum,
              at: now,
            ),
          ))
          use _ <- result.try(self_core.complete_drift(data_dir, principal))
          audit.record(
            principal,
            "drift",
            principal,
            audit_types.AuditSuccess,
            candidate.from <> "->" <> candidate.to,
            ambiente:,
          )
          Ok(True)
        }
      }
    }
  }
}

/// An addendum is a single prose paragraph: 40 to 120 words, no heading line.
pub fn validate_addendum(raw: String) -> Result(String, String) {
  let addendum = string.trim(raw)
  let has_heading =
    addendum
    |> string.split("\n")
    |> list.any(fn(line) { string.starts_with(string.trim(line), "#") })
  case has_heading {
    True -> Error("addendum contains a heading")
    False -> {
      let words =
        addendum
        |> string.replace("\n", " ")
        |> string.replace("\t", " ")
        |> string.split(" ")
        |> list.filter(fn(word) { string.trim(word) != "" })
      let count = list.length(words)
      case count < 40 {
        True ->
          Error("addendum too short: " <> int.to_string(count) <> " words")
        False ->
          case count > 120 {
            True ->
              Error("addendum too long: " <> int.to_string(count) <> " words")
            False -> Ok(addendum)
          }
      }
    }
  }
}

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)

fn describe(constellation: constellation.Constellation, id: String) -> String {
  case list.find(constellation.traits, fn(trait) { trait.id == id }) {
    Ok(trait) -> id <> " — " <> trait.description
    Error(_) -> id
  }
}
