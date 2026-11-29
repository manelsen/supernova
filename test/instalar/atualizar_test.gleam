//// PRD-W, W-08: supernova atualizar. The new version, checked; a backup
//// of the data and the computers before anything changes; up; ready, or
//// back to the old version with the data restored.

import gleam/int
import gleam/list
import gleam/string
import gleeunit/should
import instalar_sandbox as sandbox

fn host() -> sandbox.Host {
  sandbox.Host(..sandbox.good_host(), runsc: True, firewall: True)
}

const installed = [
  #("versao", "1.2.3\n"),
  #("docker-compose.yml", "image: supernova:1.2.3\n"),
  #(".env", "X='y'\n"),
  #("supernova.yaml", "app_name: x\n"),
  #("versoes/1.2.3/supernova-1.2.3.tar.gz", "x"),
]

fn index_of(text: String, part: String) -> Int {
  case string.split_once(text, part) {
    Ok(#(before, _)) -> string.length(before)
    Error(Nil) -> -1
  }
}

fn in_order(text: String, parts: List(String)) -> Bool {
  let positions = list.map(parts, index_of(text, _))
  !list.contains(positions, -1)
  && positions == list.sort(positions, int.compare)
}

fn update(
  args: List(String),
  extra: List(#(String, String)),
  files: List(#(String, String)),
) {
  sandbox.installed(
    host(),
    ["atualizar", ..args],
    [#("FAKE_READY", "1"), #("FAKE_VERSAO_NOVA", "1.2.4"), ..extra],
    "",
    files,
    ["versao", "docker-compose.yml"],
  )
}

pub fn an_update_that_comes_up_test() {
  let #(status, out, log, files) = update(["1.2.4"], [], installed)
  status |> should.equal(0)
  in_order(log, [
    "curl -fsSL -o supernova-1.2.4.tar.gz https://github.com/dono/supernova/releases/download/v1.2.4/supernova-1.2.4.tar.gz",
    "sha256sum --ignore-missing -c SHA256SUMS",
    "docker compose stop",
    "volume ls",
    "tar -C /backup -cf",
    "tar -xzf versoes/1.2.4/supernova-1.2.4.tar.gz",
    "docker compose pull",
    "docker compose up -d",
    "health/ready",
  ])
  |> should.be_true
  log
  |> string.contains("computador-abc:/backup/computador-abc:ro")
  |> should.be_true
  // Both ends of one pipe: their order in the log is not fixed.
  log |> string.contains("zstd -q -o") |> should.be_true
  log |> string.contains("backups/supernova-1.2.3-") |> should.be_true
  out |> string.contains("A Supernova está na versão 1.2.4.") |> should.be_true
  list.key_find(files, "versao") |> should.equal(Ok("1.2.4\n"))
}

pub fn an_update_that_does_not_come_up_goes_back_test() {
  let #(status, out, log, files) =
    update(["1.2.4"], [#("FAKE_QUEBRADA", "1.2.4")], installed)
  status |> should.equal(1)
  out |> string.contains("A versão 1.2.4 não ficou pronta") |> should.be_true
  in_order(log, [
    "tar -xzf versoes/1.2.4/supernova-1.2.4.tar.gz",
    "docker compose up -d",
    "health/ready",
    "docker compose down",
  ])
  |> should.be_true
  // After going down: the old version's files, its data, and up again.
  let assert Ok(#(_, depois)) = string.split_once(log, "docker compose down")
  in_order(depois, [
    "tar -xzf versoes/1.2.3/supernova-1.2.3.tar.gz",
    "tar -C /backup -xf",
    "docker compose up -d",
  ])
  |> should.be_true
  depois |> string.contains("zstd -dc") |> should.be_true
  out |> string.contains("A Supernova voltou à versão 1.2.3") |> should.be_true
  list.key_find(files, "versao") |> should.equal(Ok("1.2.3\n"))
  list.key_find(files, "docker-compose.yml")
  |> should.equal(Ok("image: supernova:1.2.3\n"))
}

pub fn without_a_version_it_takes_the_latest_test() {
  let #(status, _, log, _) = update([], [], installed)
  status |> should.equal(0)
  log
  |> string.contains("api.github.com/repos/dono/supernova/releases/latest")
  |> should.be_true
  log |> string.contains("supernova-1.2.4.tar.gz") |> should.be_true
}

pub fn the_same_version_changes_nothing_test() {
  let #(status, out, log, _) =
    update(["1.2.3"], [#("FAKE_VERSAO_NOVA", "1.2.3")], installed)
  status |> should.equal(0)
  out |> string.contains("já está na versão 1.2.3") |> should.be_true
  log |> string.contains("compose stop") |> should.be_false
}

pub fn a_download_that_does_not_check_out_changes_nothing_test() {
  let #(status, _, log, files) =
    update(["1.2.4"], [#("FAKE_SHA_RUIM", "1")], installed)
  status |> should.equal(1)
  log |> string.contains("compose stop") |> should.be_false
  list.key_find(files, "versao") |> should.equal(Ok("1.2.3\n"))
}

pub fn only_the_last_three_backups_stay_test() {
  let old =
    ["20260101-000000", "20260102-000000", "20260103-000000"]
    |> list.map(fn(stamp) {
      #("backups/supernova-1.2.2-" <> stamp <> ".tar.zst", "x")
    })
  let #(_, _, log, _) = update(["1.2.4"], [], list.append(installed, old))
  log
  |> string.contains("rm -f -- backups/supernova-1.2.2-20260101-000000.tar.zst")
  |> should.be_true
  log |> string.contains("20260102-000000.tar.zst") |> should.be_false
}

pub fn without_an_installation_there_is_nothing_to_update_test() {
  let #(status, out, _, _) = update(["1.2.4"], [], [])
  status |> should.equal(1)
  out |> string.contains("instalar.sh") |> should.be_true
}

pub fn the_update_is_readable_test() {
  let #(_, out, _, _) =
    update(["1.2.4"], [#("FAKE_QUEBRADA", "1.2.4")], installed)
  sandbox.assert_accessible(out)
}
