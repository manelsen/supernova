//// The architecture documents against the repository.
////
//// AGENTS.md asks every PR that creates a directory under `src/supernova/`, a
//// service in `docker-compose.yml` or an LLM provider to update
//// `docs/architecture/` and the Key Directories table. Asking is not enough:
//// the table listed a part of the tree for weeks. These tests read the real
//// tree and the real documents, so drift fails here instead of in review.

import gleam/dict
import gleam/list
import gleam/result
import gleam/string
import gleeunit/should
import yay

@external(erlang, "isolation_test_ffi", "gleam_files_under")
fn gleam_files_under(dir: String) -> List(String)

@external(erlang, "isolation_test_ffi", "read_file")
fn read_file(path: String) -> String

/// The first-level directories under `src/supernova/`, from the files that
/// live in them: a directory with no `.gleam` file in it does not exist for
/// the compiler, and does not belong in the table.
fn source_directories() -> List(String) {
  gleam_files_under("src/supernova")
  |> list.filter_map(fn(path) {
    let rest =
      path
      |> string.drop_start(string.length("src/supernova/"))
    // Two parts means the file lives in a directory; one part means it sits
    // directly under `src/supernova/`, and a file is not a directory.
    case string.split(rest, "/") {
      [directory, _, ..] -> Ok(directory)
      _ -> Error(Nil)
    }
  })
  |> list.unique
  |> list.sort(string.compare)
}

fn provider_modules() -> List(String) {
  gleam_files_under("src/supernova/llm/providers")
  |> list.map(fn(path) {
    path
    |> string.split("/")
    |> list.last()
    |> result.unwrap("")
    |> string.drop_end(string.length(".gleam"))
  })
  |> list.sort(string.compare)
}

/// The services of `docker-compose.yml`: the keys of its `services` mapping.
/// Volumes are not services, and parsing beats a pattern over the text.
fn compose_services() -> List(String) {
  let assert Ok([document]) = yay.parse_string(read_file("docker-compose.yml"))
  let root = yay.document_root(document)
  let assert Ok(services) =
    yay.extract_map_with(root, "services", fn(_) { Ok(Nil) })
  services |> dict.keys |> list.sort(string.compare)
}

/// The Key Directories table, and nothing after it: a directory named in some
/// later section is not in the table. The section ends at the next heading.
fn key_directories_table() -> String {
  case string.split(read_file("AGENTS.md"), "### Key Directories") {
    [_, rest, ..] ->
      case string.split(rest, "\n## ") {
        [table, ..] -> table
        [] -> rest
      }
    _ -> ""
  }
}

/// A directory counts as documented when the document names it as a path —
/// `core/`, `sim/` —, not when the word happens to appear inside another one.
/// `sim` is satisfied by `sim/` and not by "simulation".
fn mentions_directory(text: String, directory: String) -> Bool {
  string.contains(text, directory <> "/")
}

/// A module or a service counts as documented when it is named in backticks,
/// the way the documents name them. `openai` is satisfied by `` `openai` `` and
/// not by `` `openai_compatible` ``.
fn mentions_module(text: String, module: String) -> Bool {
  string.contains(text, "`" <> module <> "`")
}

fn undocumented_directories(names: List(String), text: String) -> List(String) {
  list.filter(names, fn(name) { !mentions_directory(text, name) })
}

fn undocumented_modules(names: List(String), text: String) -> List(String) {
  list.filter(names, fn(name) { !mentions_module(text, name) })
}

// A directory of the source tree that no document names is a directory the
// next person has to reverse engineer.
pub fn every_source_directory_is_in_the_architecture_documents_test() {
  let directories = source_directories()
  directories |> should.not_equal([])

  let components = read_file("docs/architecture/COMPONENTS.md")
  undocumented_directories(directories, components)
  |> should.equal([])

  let architecture = read_file("docs/architecture/ARCHITECTURE.md")
  undocumented_directories(directories, architecture)
  |> should.equal([])
}

// And the table the agents read first.
pub fn every_source_directory_is_in_the_key_directories_table_test() {
  let table = key_directories_table()
  table |> should.not_equal("")
  undocumented_directories(source_directories(), table) |> should.equal([])
}

// Every service of the compose file is a process someone has to know runs.
pub fn every_compose_service_is_in_the_architecture_document_test() {
  let services = compose_services()
  services |> should.not_equal([])
  undocumented_modules(services, read_file("docs/architecture/ARCHITECTURE.md"))
  |> should.equal([])
}

// A provider nobody documents is a model nobody knows the role of.
pub fn every_provider_is_in_the_architecture_document_test() {
  let providers = provider_modules()
  providers |> should.not_equal([])
  undocumented_modules(
    providers,
    read_file("docs/architecture/ARCHITECTURE.md"),
  )
  |> should.equal([])
}
