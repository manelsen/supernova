//// The Fênix tree in the boot (PRD Fênix, E2-01): it starts with the
//// services, linked to whoever booted, and `shutdown` stops it first.

import gleam/dict
import gleam/erlang/process
import gleam/option.{None, Some}
import gleeunit/should
import supernova
import supernova/casca/fenix
import supernova/casca/fenix_recado.{Recado}
import supernova/config
import test_workspace

fn boot_config(data_dir: String) -> config.Config {
  config.Config(
    ..config.default_config(),
    environment: "harness",
    data_dir: data_dir,
    access: config.AccessConfig(..config.default_access_config(), admins: [
      "sim:ana",
    ]),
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

/// I5, in the boot: the note waiting is told to the admin through the
/// admin's channel and goes to the archive; the boot after that is silent.
pub fn the_boot_tells_the_admins_the_note_and_archives_it_test() {
  use root <- test_workspace.with_isolated_workspace("fenix-boot")
  let data_dir = root <> "/data"
  let assert Ok(_) = ensure_dir(data_dir)
  let assert Ok(_) = write_file(data_dir <> "/.harness", "")
  let recado =
    Recado(quando: 1_796_433_300_000, filho: "polling", quedas: 5, motivos: [
      "boom",
    ])
  let assert Ok(Nil) = fenix_recado.gravar(data_dir, recado)
  let cfg =
    config.Config(
      ..boot_config(data_dir),
      sim: config.SimConfig(
        enabled: True,
        bind: "127.0.0.1",
        port: free_port(),
        token: Some("fenix-boot-token"),
        record_prompts: False,
      ),
    )

  let assert Ok(runtime) = supernova.boot(cfg, now_ms)
  supernova.shutdown(runtime)

  fenix_recado.ler(data_dir) |> should.equal(None)
  let assert Ok(arquivados) = list_dir(data_dir <> "/fenix/arquivo")
  arquivados |> should.equal(["1796433300000.json"])
}

/// I5, when the admin's channel is the one that is down: the note stays
/// for the next boot.
pub fn the_note_stays_when_the_admins_channel_is_down_test() {
  use root <- test_workspace.with_isolated_workspace("fenix-boot")
  let data_dir = root <> "/data"
  let assert Ok(_) = ensure_dir(data_dir)
  let assert Ok(_) = write_file(data_dir <> "/.harness", "")
  let recado =
    Recado(quando: 1_796_433_300_000, filho: "polling", quedas: 5, motivos: [
      "boom",
    ])
  let assert Ok(Nil) = fenix_recado.gravar(data_dir, recado)

  let assert Ok(runtime) = supernova.boot(boot_config(data_dir), now_ms)
  supernova.shutdown(runtime)

  fenix_recado.ler(data_dir) |> should.equal(Some(recado))
}

@external(erlang, "supernova_harness_ffi", "free_port")
fn free_port() -> Int

@external(erlang, "supernova_file_system_ffi", "list_dir")
fn list_dir(path: String) -> Result(List(String), String)

@external(erlang, "supernova_stress_ffi", "now_ms")
fn now_ms() -> Int

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)
