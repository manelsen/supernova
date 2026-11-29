//// PRD-W, W-02: instalar.sh looks at the host before anything else.
//// Every command it calls is fake (test/instalar_test_ffi.erl).

import gleam/list
import gleam/string
import gleeunit/should
import instalar_sandbox as sandbox

pub fn a_good_host_passes_test() {
  let #(status, out) = sandbox.detect(sandbox.good_host())
  status |> should.equal(0)
  out |> string.contains("Ubuntu 24.04") |> should.be_true
  out |> string.contains("amd64") |> should.be_true
  out |> string.contains("4 vagas") |> should.be_true
}

pub fn without_docker_it_stops_and_says_how_to_install_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), docker: False))
  status |> should.equal(1)
  out |> string.contains("Falta: o Docker") |> should.be_true
  out
  |> string.contains("https://docs.docker.com/engine/install/")
  |> should.be_true
}

pub fn an_old_compose_stops_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), compose: "2.29.7"))
  status |> should.equal(1)
  out |> string.contains("2.33.1") |> should.be_true
  out |> string.contains("2.29.7") |> should.be_true
}

pub fn an_old_engine_stops_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), engine: "27.5.1"))
  status |> should.equal(1)
  out |> string.contains("28") |> should.be_true
}

pub fn a_docker_the_user_cannot_reach_stops_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), daemon: False))
  status |> should.equal(1)
  out |> string.contains("usermod -aG docker") |> should.be_true
}

pub fn another_distribution_stops_with_an_explanation_test() {
  let #(status, out) =
    sandbox.detect(
      sandbox.Host(
        ..sandbox.good_host(),
        os_release: "ID=fedora\nNAME=\"Fedora Linux\"\nVERSION_ID=41\n",
      ),
    )
  status |> should.equal(1)
  out |> string.contains("Fedora Linux") |> should.be_true
  out |> string.contains("Debian e Ubuntu") |> should.be_true
}

pub fn debian_passes_test() {
  let #(status, _) =
    sandbox.detect(
      sandbox.Host(
        ..sandbox.good_host(),
        os_release: "ID=debian\nNAME=\"Debian GNU/Linux\"\nVERSION_ID=\"13\"\n"
          <> "PRETTY_NAME=\"Debian GNU/Linux 13 (trixie)\"\n",
      ),
    )
  status |> should.equal(0)
}

pub fn arm64_passes_and_riscv_stops_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), arch: "aarch64"))
  status |> should.equal(0)
  out |> string.contains("arm64") |> should.be_true

  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), arch: "riscv64"))
  status |> should.equal(1)
  out |> string.contains("riscv64") |> should.be_true
}

pub fn without_runsc_the_next_step_installs_it_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), runsc: False))
  status |> should.equal(0)
  out |> string.contains("gVisor") |> should.be_true
  out |> string.contains("o próximo passo instala") |> should.be_true
}

pub fn without_kvm_it_goes_on_and_says_so_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), kvm: False))
  status |> should.equal(0)
  out |> string.contains("KVM") |> should.be_true
}

pub fn memory_sets_the_computers_places_test() {
  // min(4, floor((GB - 1.5) / 1.5)), PRD-W section 3.1.
  [#(16_384_000, "4 vagas"), #(5_000_000, "2 vagas"), #(3_300_000, "1 vaga")]
  |> list.each(fn(case_) {
    let #(kb, expected) = case_
    let #(status, out) =
      sandbox.detect(sandbox.Host(..sandbox.good_host(), mem_kb: kb))
    status |> should.equal(0)
    out |> string.contains(expected) |> should.be_true
  })
}

pub fn under_3_gb_the_computer_stays_off_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), mem_kb: 2_000_000))
  status |> should.equal(0)
  out |> string.contains("computador fica desligado") |> should.be_true
}

pub fn little_disk_stops_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), disk_kb: 4_000_000))
  status |> should.equal(1)
  out |> string.contains("10 GB") |> should.be_true
}

pub fn a_busy_port_is_named_test() {
  let #(status, out) =
    sandbox.detect(sandbox.Host(..sandbox.good_host(), busy_ports: ["3000"]))
  status |> should.equal(0)
  out |> string.contains("3000") |> should.be_true
  out |> string.contains("WhatsApp") |> should.be_true
}

pub fn every_detection_is_readable_test() {
  [
    sandbox.good_host(),
    sandbox.Host(..sandbox.good_host(), docker: False),
    sandbox.Host(..sandbox.good_host(), runsc: False, kvm: False),
    sandbox.Host(..sandbox.good_host(), mem_kb: 2_000_000),
    sandbox.Host(..sandbox.good_host(), busy_ports: ["3000", "9090"]),
  ]
  |> list.each(fn(host) {
    let #(_, out) = sandbox.detect(host)
    sandbox.assert_accessible(out)
  })
}
