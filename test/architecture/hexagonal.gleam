//// Support for the hexagonal architecture checks (PRD Hexagonal, E1).
////
//// The rules are about the source text, so this reads `src/` rather than
//// running anything. See docs/rfc/RFC-hexagonal.md, sections 3 and 4.

import gleam/list
import gleam/string

/// Where the registry of Erlang targets that only compute lives.
pub const registro_path = "scripts/arquitetura/ffi_puros.txt"

/// The targets listed in a registry text, one `module:function` per line.
/// Blank lines and everything after a `#` are ignored.
pub fn registro(text: String) -> List(String) {
  text
  |> string.split("\n")
  |> list.map(fn(line) {
    case string.split_once(line, "#") {
      Ok(#(before, _)) -> string.trim(before)
      Error(Nil) -> string.trim(line)
    }
  })
  |> list.filter(fn(line) { line != "" })
}

/// Every Erlang target some module under `src/` declares with `@external`.
pub fn alvos_declarados() -> List(String) {
  source_files()
  |> list.flat_map(fn(path) { external_targets(read_file(path)) })
  |> list.unique
}

/// The `.gleam` files under `src/`.
pub fn source_files() -> List(String) {
  gleam_files_under("src")
}

@external(erlang, "hexagonal_ffi", "external_targets")
pub fn external_targets(source: String) -> List(String)

@external(erlang, "isolation_test_ffi", "gleam_files_under")
fn gleam_files_under(dir: String) -> List(String)

@external(erlang, "isolation_test_ffi", "read_file")
pub fn read_file(path: String) -> String
