//// The hexagonal rules on the real `src/` (PRD Hexagonal, E1). Each rule
//// answers to its own lines of the list of exceptions: no violation
//// outside them, and no line that matches nothing.

import architecture/hexagonal.{Confronto}
import gleeunit/should

/// R1: what promises purity keeps it. A violation names the function and
/// the next step of the chain that reaches the effect.
pub fn no_impure_function_in_pure_or_types_modules_of_the_core_test() {
  let excecoes = hexagonal.da_regra(excecoes(), "R1")
  let impuras =
    hexagonal.modulos()
    |> hexagonal.impuras(
      hexagonal.registro(hexagonal.read_file(hexagonal.registro_path)),
    )
  hexagonal.explicadas_r1(impuras, excecoes)
  |> should.equal([])
  hexagonal.confronta(hexagonal.violacoes_r1(impuras), excecoes)
  |> should.equal(Confronto(novas: [], vencidas: []))
}

/// R2: dependencies point inwards.
pub fn no_forbidden_dependency_outside_the_exceptions_test() {
  hexagonal.modulos()
  |> hexagonal.setas
  |> hexagonal.violacoes_r2
  |> hexagonal.confronta(hexagonal.da_regra(excecoes(), "R2"))
  |> should.equal(Confronto(novas: [], vencidas: []))
}

fn excecoes() -> List(String) {
  hexagonal.excecoes(hexagonal.read_file(hexagonal.excecoes_path))
}
