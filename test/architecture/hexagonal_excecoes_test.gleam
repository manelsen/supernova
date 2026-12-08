//// The list of exceptions to the hexagonal rules (PRD Hexagonal, E1-03).
//// It holds what is wrong today, and it only shrinks.

import architecture/hexagonal.{Confronto}
import gleeunit/should

pub fn excecoes_are_read_without_their_reasons_test() {
  hexagonal.excecoes(
    "# today\n\nR2 supernova/core/x -> supernova/tools/web   # own PRD\nR2  supernova/a   ->  supernova/b\n",
  )
  |> should.equal([
    "R2 supernova/core/x -> supernova/tools/web",
    "R2 supernova/a -> supernova/b",
  ])
}

pub fn a_violation_outside_the_list_is_new_test() {
  hexagonal.confronta(["R2 a -> b", "R2 c -> d"], ["R2 a -> b"])
  |> should.equal(Confronto(novas: ["R2 c -> d"], vencidas: []))
}

/// An exception that matches no violation was fixed: it leaves the list in
/// the same change, or the list would hide the next violation of its kind.
pub fn an_exception_that_matches_nothing_is_expired_test() {
  hexagonal.confronta(["R2 a -> b"], ["R2 a -> b", "R2 c -> d"])
  |> should.equal(Confronto(novas: [], vencidas: ["R2 c -> d"]))
}

/// Each rule answers to its own exceptions: an R1 line must not look
/// expired to R2, nor the other way round.
pub fn exceptions_are_confronted_rule_by_rule_test() {
  let excecoes = ["R1 m.f", "R2 a -> b"]
  hexagonal.confronta(["R1 m.f"], hexagonal.da_regra(excecoes, "R1"))
  |> should.equal(Confronto(novas: [], vencidas: []))
  hexagonal.confronta(["R2 a -> b"], hexagonal.da_regra(excecoes, "R2"))
  |> should.equal(Confronto(novas: [], vencidas: []))
  hexagonal.confronta([], hexagonal.da_regra(excecoes, "R1"))
  |> should.equal(Confronto(novas: [], vencidas: ["R1 m.f"]))
}

pub fn the_summary_counts_exceptions_by_rule_test() {
  hexagonal.resumo(["R2 a -> b", "R1 m.f", "R2 c -> d"])
  |> should.equal("exceções: R1 1, R2 2")
}
