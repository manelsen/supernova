//// PRD-W, W-03: the steps with sudo. Each shows its commands, explains,
//// asks, runs and checks (W3). Every command is fake and only logged
//// (test/instalar_sandbox.gleam).

import gleam/int
import gleam/list
import gleam/string
import gleeunit/should
import instalar_sandbox as sandbox

fn fresh() -> sandbox.Host {
  sandbox.Host(..sandbox.good_host(), runsc: False, open_ports: ["22"])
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

pub fn a_fresh_host_gets_gvisor_then_the_firewall_test() {
  let #(status, out, log) = sandbox.prepare_host(fresh(), "s\ns\n")
  status |> should.equal(0)
  in_order(log, [
    "apt-get install -y runsc",
    "sudo runsc install",
    "sudo systemctl reload docker",
    "--runtime=runsc",
    "dmesg",
    "tee /usr/local/sbin/supernova-firewall",
    "tee /etc/systemd/system/supernova-firewall.service",
    "sudo systemctl daemon-reload",
    "sudo systemctl enable --now supernova-firewall.service",
    "iptables -C DOCKER-USER -i br-computador",
    "dev/tcp/172.30.0.1/22",
  ])
  |> should.be_true
  out |> string.contains("Certo: o gVisor funciona") |> should.be_true
  out |> string.contains("não alcança esta máquina") |> should.be_true
  out |> string.contains("computador fica desligado") |> should.be_false
}

pub fn every_command_is_shown_before_the_question_test() {
  let #(_, out, _) = sandbox.prepare_host(fresh(), "s\ns\n")
  in_order(out, [
    "sudo apt-get install -y runsc",
    "sudo runsc install",
    "Rodar estes comandos agora?",
  ])
  |> should.be_true
  // The firewall's script is shown whole, then its commands, then the
  // question.
  let assert Ok(#(_, firewall)) = string.split_once(out, "O script de firewall")
  in_order(firewall, [
    "regra INPUT -i \"$ponte\"",
    "WantedBy=multi-user.target",
    "sudo tee /usr/local/sbin/supernova-firewall",
    "sudo systemctl enable --now supernova-firewall.service",
    "Rodar estes comandos agora?",
  ])
  |> should.be_true
  out |> string.contains("Padrão: n") |> should.be_true
}

pub fn saying_no_runs_nothing_and_leaves_the_computer_off_test() {
  let #(status, out, log) = sandbox.prepare_host(fresh(), "n\n")
  status |> should.equal(0)
  log |> string.contains("sudo") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn no_answer_is_no_test() {
  let #(_, out, log) = sandbox.prepare_host(fresh(), "\n")
  log |> string.contains("sudo") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn without_the_firewall_the_computer_stays_off_test() {
  let #(_, out, log) = sandbox.prepare_host(fresh(), "s\nn\n")
  log |> string.contains("sudo runsc install") |> should.be_true
  log |> string.contains("supernova-firewall") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn a_gvisor_that_does_not_start_leaves_the_computer_off_test() {
  let #(_, out, log) =
    sandbox.prepare_host(sandbox.Host(..fresh(), gvisor_works: False), "s\ns\n")
  out |> string.contains("o gVisor não funcionou") |> should.be_true
  out |> string.contains("computador fica desligado") |> should.be_true
  log |> string.contains("supernova-firewall") |> should.be_false
}

pub fn a_computer_that_still_reaches_the_host_stays_off_test() {
  let #(_, out, _) =
    sandbox.prepare_host(
      sandbox.Host(..fresh(), host_reachable: True),
      "s\ns\n",
    )
  out |> string.contains("ainda alcança esta máquina") |> should.be_true
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn what_is_already_done_is_not_done_again_test() {
  let #(status, out, log) =
    sandbox.prepare_host(
      sandbox.Host(..sandbox.good_host(), runsc: True, firewall: True),
      "",
    )
  status |> should.equal(0)
  log |> string.contains("sudo runsc install") |> should.be_false
  log |> string.contains("tee ") |> should.be_false
  out |> string.contains("Rodar estes comandos agora?") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_false
}

pub fn with_no_places_there_is_nothing_to_prepare_test() {
  let #(_, out, log) =
    sandbox.prepare_host(sandbox.Host(..fresh(), mem_kb: 2_000_000), "")
  log |> string.contains("sudo") |> should.be_false
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn a_host_that_fails_detection_prepares_nothing_test() {
  let #(status, _, log) =
    sandbox.prepare_host(sandbox.Host(..fresh(), docker: False), "s\ns\n")
  status |> should.equal(1)
  log |> string.contains("sudo") |> should.be_false
}

pub fn the_steps_are_readable_test() {
  [
    #(fresh(), "s\ns\n"),
    #(fresh(), "n\n"),
    #(sandbox.Host(..fresh(), gvisor_works: False), "s\ns\n"),
  ]
  |> list.each(fn(case_) {
    let #(_, out, _) = sandbox.prepare_host(case_.0, case_.1)
    sandbox.assert_accessible(out)
  })
}
