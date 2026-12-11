//// The Fênix tree in the boot (PRD Fênix, E2-01): it starts with the
//// services, linked to whoever booted, and `shutdown` stops it first.

import gleam/dict
import gleam/erlang/process
import gleam/option.{None, Some}
import gleeunit/should
import supernova
import supernova/casca/fenix
import supernova/config
import test_workspace

fn boot_config(data_dir: String) -> config.Config {
  config.Config(
    ..config.default_config(),
    environment: "harness",
    data_dir: data_dir,
    providers: dict.from_list([
      #(
        "mock",
        config.ProviderConfig(
          thinking_level: None,
          provider: config.Mock,
          api_key: None,
          base_url: None,
          model: Some("mock-model"),
          models: [],
          timeout_ms: 30_000,
        ),
      ),
    ]),
  )
}

pub fn the_boot_starts_the_tree_and_the_shutdown_stops_it_test() {
  use root <- test_workspace.with_isolated_workspace("fenix-boot")
  let data_dir = root <> "/data"
  let assert Ok(_) = ensure_dir(data_dir)
  let assert Ok(_) = write_file(data_dir <> "/.harness", "")

  let assert Ok(runtime) = supernova.boot(boot_config(data_dir), now_ms)
  let arvore = fenix.pid(runtime.fenix)

  process.is_alive(arvore) |> should.be_true

  supernova.shutdown(runtime)

  process.is_alive(arvore) |> should.be_false
}

@external(erlang, "supernova_stress_ffi", "now_ms")
fn now_ms() -> Int

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)
