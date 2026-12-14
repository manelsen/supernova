//// harness.yaml: which models to use, credentials by env name, and caps.

import gleam/float
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/config
import supernova/harness/cli_model
import yay

pub type HarnessConfig {
  HarnessConfig(
    agent_provider: String,
    agent_model: String,
    agent_api_key_env: Option(String),
    /// The agent's thinking level, as in supernova.yaml (`low`...); None
    /// keeps the model's default.
    agent_thinking_level: Option(String),
    /// The agent's price per million tokens, input and output, for the cost
    /// in the report; None uses the default price.
    agent_price: Option(#(Float, Float)),
    persona: cli_model.CliConfig,
    judge: cli_model.CliConfig,
    instance_daily_usd: Float,
    member_daily_usd: Float,
    every_turns: Int,
    turn_timeout_seconds: Int,
    /// The Best-of-3 for this bench (PRD-best-of-3, E4): the same shape
    /// `supernova.yaml` uses, read here because the bench is the only place
    /// that runs the same conversation with it on and off. None when the
    /// section is absent, which is the default (D6).
    best_of: Option(config.BestOfConfig),
  )
}

pub fn load(path: String) -> Result(HarnessConfig, String) {
  use documents <- result.try(
    yay.parse_file(path)
    |> result.map_error(fn(error) {
      "cannot read harness config " <> path <> ": " <> string.inspect(error)
    }),
  )
  from_root(root_of(documents))
}

/// Parse the document itself, so a test reads the same code the bench reads
/// without writing a file.
pub fn parse(raw: String) -> Result(HarnessConfig, String) {
  use documents <- result.try(
    yay.parse_string(raw)
    |> result.map_error(fn(error) {
      "cannot read harness config: " <> string.inspect(error)
    }),
  )
  from_root(root_of(documents))
}

fn root_of(documents: List(yay.Document)) -> yay.Node {
  case documents {
    [document, ..] -> document.root
    [] -> yay.NodeNil
  }
}

fn from_root(root: yay.Node) -> Result(HarnessConfig, String) {
  use agent <- result.try(section(root, "agent"))
  use persona <- result.try(section(root, "persona"))
  use judge <- result.try(section(root, "judge"))
  let budget = case section(root, "budget") {
    Ok(node) -> node
    Error(_) -> yay.NodeNil
  }
  let reflection = case section(root, "reflection") {
    Ok(node) -> node
    Error(_) -> yay.NodeNil
  }
  Ok(HarnessConfig(
    agent_provider: string_or(agent, "provider", ""),
    agent_model: string_or(agent, "model", ""),
    agent_api_key_env: optional_string(agent, "api_key_env"),
    agent_thinking_level: optional_string(agent, "thinking_level"),
    agent_price: case
      float_or(agent, "input_per_mtok", -1.0),
      float_or(agent, "output_per_mtok", -1.0)
    {
      input, output if input >=. 0.0 && output >=. 0.0 -> Some(#(input, output))
      _, _ -> None
    },
    persona: cli_config(persona, 0.05, "omp"),
    judge: cli_config(judge, 0.5, "claude"),
    instance_daily_usd: float_or(budget, "instance_daily_usd", 2.0),
    member_daily_usd: float_or(budget, "member_daily_usd", 0.5),
    every_turns: int_or(reflection, "every_turns", 6),
    turn_timeout_seconds: int_or(root, "turn_timeout_seconds", 120),
    best_of: best_of_section(root),
  ))
}

/// The `best_of` section, when present: `None` (no section) and `Some(None)`
/// (a section that is not a mapping) both mean "not configured" for the
/// bench, and only the bench reads this — the boot has its own reader.
fn best_of_section(root: yay.Node) -> Option(config.BestOfConfig) {
  case yay.select_sugar(root, "best_of") {
    Error(_) -> None
    Ok(node) -> {
      let decider = decider_config(node, "decider")
      Some(
        config.BestOfConfig(
          enabled: bool_or(node, "enabled", False),
          candidates: int_or(node, "candidates", 3),
          margin: float_or(node, "margin", 0.15),
          generation_timeout_ms: int_or(node, "generation_timeout_ms", 60_000),
          decision_timeout_ms: int_or(node, "decision_timeout_ms", 20_000),
          decider: decider,
          reserve: case yay.select_sugar(node, "reserve") {
            Ok(_) -> Some(decider_config(node, "reserve"))
            Error(_) -> None
          },
        ),
      )
    }
  }
}

/// A decider is a provider, an optional model and — never in the file — a key:
/// the harness reads the key from the environment at publish time.
fn decider_config(node: yay.Node, name: String) -> config.DeciderConfig {
  case yay.select_sugar(node, name) {
    Error(_) -> config.default_decider_config()
    Ok(section) ->
      config.DeciderConfig(
        provider: string_or(section, "provider", "perplexity"),
        model: optional_string(section, "model"),
        api_key: None,
      )
  }
}

fn bool_or(node: yay.Node, key: String, default: Bool) -> Bool {
  yay.extract_bool_or(node, key, default)
  |> result.unwrap(default)
}

fn section(root: yay.Node, name: String) -> Result(yay.Node, String) {
  yay.select_sugar(root, name)
  |> result.map_error(fn(_) { "missing section in harness.yaml: " <> name })
}

fn cli_config(
  node: yay.Node,
  default_budget: Float,
  default_cli: String,
) -> cli_model.CliConfig {
  let cli = string_or(node, "cli", default_cli)
  let kind = case cli {
    "omp" -> cli_model.Omp
    _ -> cli_model.Claude
  }
  cli_model.CliConfig(
    kind: kind,
    executable: string_or(node, "executable", cli),
    model: string_or(node, "model", ""),
    max_usd_per_call: float_or(node, "max_usd_per_call", default_budget),
    timeout_seconds: int_or(node, "timeout_seconds", 180),
  )
}

fn string_or(node: yay.Node, key: String, default: String) -> String {
  yay.extract_string_or(node, key, default)
  |> result.unwrap(default)
}

fn optional_string(node: yay.Node, key: String) -> Option(String) {
  case yay.extract_optional_string(node, key) {
    Ok(Some(value)) -> Some(value)
    _ -> None
  }
}

fn int_or(node: yay.Node, key: String, default: Int) -> Int {
  yay.extract_int_or(node, key, default)
  |> result.unwrap(default)
}

/// A number, written as one (`2.0`, `2`) or as text (`"2.0"`).
fn float_or(node: yay.Node, key: String, default: Float) -> Float {
  case yay.extract_float_or(node, key, default) {
    Ok(value) -> value
    Error(_) ->
      case yay.extract_string_or(node, key, "") {
        Ok(raw) -> result.unwrap(float.parse(raw), default)
        Error(_) -> default
      }
  }
}
