//// PRD-W, W-05: instalar.sh end to end, every command fake. After the
//// host is prepared: the release is downloaded and checked, the
//// questions run inside the published image, and only a yes starts the
//// services; then it waits for /health/ready.

import gleam/int
import gleam/list
import gleam/string
import gleeunit/should
import instalar_sandbox as sandbox

fn host() -> sandbox.Host {
  sandbox.Host(..sandbox.good_host(), runsc: True, firewall: True)
}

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

pub fn a_full_installation_test() {
  let #(status, out, log) =
    sandbox.command(host(), "instalar", [#("FAKE_READY", "1")], "")
  status |> should.equal(0)
  in_order(log, [
    "curl -fsSL -o supernova-1.2.3.tar.gz https://github.com/dono/supernova/releases/download/v1.2.3/supernova-1.2.3.tar.gz",
    "curl -fsSL -o SHA256SUMS https://github.com/dono/supernova/releases/download/v1.2.3/SHA256SUMS",
    "sha256sum --ignore-missing -c SHA256SUMS",
    "tar -xzf versoes/1.2.3/supernova-1.2.3.tar.gz",
    "docker pull ghcr.io/dono/supernova:1.2.3@sha256:",
    "docker run --rm -i",
    "instalacao_main",
    "docker compose pull",
    "docker compose up -d",
    "health/ready",
  ])
  |> should.be_true
  out |> string.contains("A Supernova está no ar.") |> should.be_true
}

pub fn the_questions_get_what_the_host_allows_test() {
  let #(_, _, log) =
    sandbox.command(host(), "instalar", [#("FAKE_READY", "1")], "")
  log
  |> string.contains("SUPERNOVA_INSTALAR_COMPUTADOR=ligado")
  |> should.be_true
  log |> string.contains("SUPERNOVA_INSTALAR_VAGAS=4") |> should.be_true
  // The installation directory, and nothing else of the host.
  log |> string.contains("/files/opt:/instalacao") |> should.be_true
  log |> string.contains("docker.sock") |> should.be_false
}

pub fn a_computer_left_off_says_why_to_the_questions_test() {
  let #(_, _, log) =
    sandbox.command(
      sandbox.Host(..host(), mem_kb: 2_000_000),
      "instalar",
      [#("FAKE_READY", "1")],
      "",
    )
  log
  |> string.contains("SUPERNOVA_INSTALAR_COMPUTADOR=desligado")
  |> should.be_true
  log
  |> string.contains("SUPERNOVA_INSTALAR_MOTIVO=esta máquina tem menos")
  |> should.be_true
}

pub fn without_a_yes_nothing_starts_test() {
  let #(status, out, log) =
    sandbox.command(host(), "instalar", [#("FAKE_WIZARD", "3")], "")
  status |> should.equal(0)
  log |> string.contains("compose up") |> should.be_false
  out |> string.contains("Nada subiu") |> should.be_true
}

pub fn questions_that_fail_start_nothing_test() {
  let #(status, _, log) =
    sandbox.command(host(), "instalar", [#("FAKE_WIZARD", "1")], "")
  status |> should.equal(1)
  log |> string.contains("compose up") |> should.be_false
}

pub fn an_instance_that_never_gets_ready_says_where_to_look_test() {
  let #(status, out, _) =
    sandbox.command(host(), "instalar", [#("FAKE_READY", "0")], "")
  status |> should.equal(1)
  out |> string.contains("docker compose logs supernova") |> should.be_true
}

pub fn an_installer_not_from_a_release_stops_test() {
  let #(status, out, log) =
    sandbox.command(host(), "instalar", [#("INSTALAR_VERSAO", "")], "")
  status |> should.equal(1)
  out |> string.contains("página da versão") |> should.be_true
  log |> string.contains("curl") |> should.be_false
}

pub fn a_missing_directory_is_made_with_sudo_after_asking_test() {
  let #(_, out, log) =
    sandbox.command(
      host(),
      "instalar",
      [#("INSTALAR_DIR", "/nao-existe/supernova")],
      "s\n",
    )
  out
  |> string.contains("sudo mkdir -p /nao-existe/supernova")
  |> should.be_true
  log
  |> string.contains("sudo mkdir -p /nao-existe/supernova")
  |> should.be_true
}

pub fn the_installation_is_readable_test() {
  let #(_, out, _) =
    sandbox.command(host(), "instalar", [#("FAKE_READY", "1")], "")
  sandbox.assert_accessible(out)
}

// PRD-W, W-06: the first admin's code, shown once the instance is ready.
pub fn the_installation_ends_with_the_first_admins_code_test() {
  let #(status, out, log) =
    sandbox.command(host(), "instalar", [#("FAKE_READY", "1")], "")
  status |> should.equal(0)
  in_order(log, ["health/ready", "primeiro_admin_main"]) |> should.be_true
  in_order(out, ["A Supernova está no ar.", "SN-ABCD-EF23", "conversa privada"])
  |> should.be_true
  out |> string.contains("30 minutos") |> should.be_true
}

pub fn a_new_code_when_the_first_one_expired_test() {
  let #(status, out, log) = sandbox.command(host(), "codigo", [], "")
  status |> should.equal(0)
  out |> string.contains("SN-ABCD-EF23") |> should.be_true
  log |> string.contains("compose exec -T supernova") |> should.be_true
}

pub fn no_code_once_there_is_an_admin_test() {
  let #(status, out, _) =
    sandbox.command(host(), "codigo", [#("FAKE_ADMIN", "1")], "")
  status |> should.equal(0)
  out |> string.contains("já tem admin") |> should.be_true
  out |> string.contains("/acesso codigo") |> should.be_true
}

// PRD-W, W-07: the same installation without questions, from a respostas
// file. The host side reads only INSTALAR_SUDO and INSTALAR_COMPUTADOR
// from it; the questions get the file through docker run --env-file.

fn respostas_file(content: String) -> #(String, String) {
  let dir = sandbox.new_dir()
  #(dir, sandbox.write_file(dir, "respostas.env", content))
}

pub fn without_questions_the_answers_go_to_the_image_test() {
  let #(dir, file) =
    respostas_file(
      "INSTALAR_CHAVE=x\nINSTALAR_TELEGRAM=y\nINSTALAR_CONFIRMO=sim\n",
    )
  let #(status, _, log) =
    sandbox.command(
      host(),
      "instalar",
      [#("FAKE_READY", "1"), #("INSTALAR_RESPOSTAS", file)],
      "",
    )
  sandbox.cleanup(dir)
  status |> should.equal(0)
  log |> string.contains("--env-file " <> file) |> should.be_true
  log
  |> string.contains("SUPERNOVA_INSTALAR_MODO=nao-interativo")
  |> should.be_true
  // No terminal to attach.
  log |> string.contains(" -t ") |> should.be_false
}

pub fn without_questions_sudo_needs_a_yes_in_the_file_test() {
  let fresh = sandbox.Host(..host(), runsc: False, firewall: False)
  let #(dir, file) = respostas_file("INSTALAR_CHAVE=x\n")
  let #(_, out, log) =
    sandbox.command(
      fresh,
      "instalar",
      [#("FAKE_READY", "1"), #("INSTALAR_RESPOSTAS", file)],
      "",
    )
  sandbox.cleanup(dir)
  log |> string.contains("sudo") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_true

  let #(dir, file) = respostas_file("INSTALAR_SUDO=sim\n")
  let #(_, out, log) =
    sandbox.command(
      fresh,
      "instalar",
      [#("FAKE_READY", "1"), #("INSTALAR_RESPOSTAS", file)],
      "",
    )
  sandbox.cleanup(dir)
  log |> string.contains("sudo runsc install") |> should.be_true
  out |> string.contains("INSTALAR_SUDO=sim") |> should.be_true
}

pub fn without_questions_the_computer_can_stay_off_test() {
  let #(dir, file) = respostas_file("INSTALAR_COMPUTADOR=nao\n")
  let #(_, _, log) =
    sandbox.command(
      sandbox.Host(..host(), runsc: False),
      "instalar",
      [#("FAKE_READY", "1"), #("INSTALAR_RESPOSTAS", file)],
      "",
    )
  sandbox.cleanup(dir)
  log
  |> string.contains("SUPERNOVA_INSTALAR_COMPUTADOR=desligado")
  |> should.be_true
  log |> string.contains("sudo") |> should.be_false
}

pub fn a_missing_respostas_file_stops_test() {
  let #(status, out, _) =
    sandbox.command(
      host(),
      "instalar",
      [#("INSTALAR_RESPOSTAS", "/nao/existe.env")],
      "",
    )
  status |> should.equal(1)
  out |> string.contains("/nao/existe.env") |> should.be_true
}

pub fn the_answers_file_can_come_as_an_argument_test() {
  let #(dir, file) = respostas_file("INSTALAR_CONFIRMO=sim\n")
  let #(status, _, log) =
    sandbox.command_args(
      host(),
      ["--respostas", file],
      [#("FAKE_READY", "1")],
      "",
    )
  sandbox.cleanup(dir)
  status |> should.equal(0)
  log |> string.contains("--env-file " <> file) |> should.be_true
}
