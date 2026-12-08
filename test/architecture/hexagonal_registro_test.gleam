//// The registry of `@external` targets that only compute (PRD Hexagonal,
//// E1-01). Every target outside it counts as an effect.

import architecture/hexagonal
import gleam/list
import gleam/string
import gleeunit/should

pub fn registro_ignores_comments_and_blank_lines_test() {
  hexagonal.registro(
    "# why\n\nerlang:element   # reads a tuple\n  crypto:hash\n#lists:seq\n",
  )
  |> should.equal(["erlang:element", "crypto:hash"])
}

pub fn external_targets_are_read_from_the_source_test() {
  hexagonal.external_targets(
    "@external(erlang, \"m_ffi\", \"f\")\nfn f() -> Nil\n\n@external(erlang, \"erlang\", \"element\")\nfn e() -> Nil\n",
  )
  |> should.equal(["erlang:element", "m_ffi:f"])
}

/// An entry nobody declares is dead weight, or a typo that leaves the real
/// target counted as an effect.
pub fn every_registered_target_is_declared_test() {
  let declared = hexagonal.alvos_declarados()
  let listed = hexagonal.registro(hexagonal.read_file(hexagonal.registro_path))
  should.be_true(listed != [])
  list.filter(listed, fn(target) { !list.contains(declared, target) })
  |> should.equal([])
}

/// A target that reads the clock, draws a number or returns a fresh value
/// is not a calculation, whatever it looks like.
pub fn no_registered_target_reads_clock_or_chance_test() {
  let marks = [
    "unique", "random", "rand", "timestamp", "monotonic", "now", "sleep", "halt",
    "system_time", "jwt",
  ]
  hexagonal.registro(hexagonal.read_file(hexagonal.registro_path))
  |> list.filter(fn(target) {
    list.any(marks, fn(mark) { string.contains(target, mark) })
  })
  |> should.equal([])
}
