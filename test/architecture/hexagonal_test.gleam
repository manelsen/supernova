//// The hexagonal rules on the real `src/` (PRD Hexagonal, E1).

import architecture/hexagonal
import gleeunit/should

/// R1: what promises purity keeps it. A violation names the function and
/// the next step of the chain that reaches the effect.
pub fn no_impure_function_in_pure_or_types_modules_of_the_core_test() {
  hexagonal.modulos()
  |> hexagonal.impuras(
    hexagonal.registro(hexagonal.read_file(hexagonal.registro_path)),
  )
  |> hexagonal.explicadas_r1
  |> should.equal([])
}
