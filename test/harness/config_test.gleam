import gleam/option.{None, Some}
import gleeunit/should
import supernova/harness/config
import test_workspace

fn load(yaml: String) -> config.HarnessConfig {
  let dir = test_workspace.create_temp_dir("harness_config")
  let path = dir <> "/harness.yaml"
  let assert Ok(Nil) = write_file(path, yaml)
  let assert Ok(loaded) = config.load(path)
  test_workspace.remove_dir_recursive(dir)
  loaded
}

const sections =
  "persona:
  cli: omp
  executable: omp
  model: m
judge:
  cli: claude
  executable: claude
  model: opus
"

pub fn the_agent_takes_a_thinking_level_and_a_price_test() {
  let loaded = load("agent:
  provider: gemini
  model: gemini-4-hydrogen
  api_key_env: GEMINI
  thinking_level: low
  input_per_mtok: 1.5
  output_per_mtok: 7.5
" <> sections)
  loaded.agent_thinking_level |> should.equal(Some("low"))
  loaded.agent_price |> should.equal(Some(#(1.5, 7.5)))
}

pub fn without_them_the_model_default_and_the_default_price_stand_test() {
  let loaded = load("agent:
  provider: mistral
  model: deepseek-v4-1-flash-1017
" <> sections)
  loaded.agent_thinking_level |> should.equal(None)
  loaded.agent_price |> should.equal(None)
}

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

pub fn a_budget_written_as_a_number_is_read_test() {
  let loaded = load("agent:
  provider: mock
  model: m
" <> sections <> "budget:
  instance_daily_usd: 7.5
")
  loaded.instance_daily_usd |> should.equal(7.5)
}
