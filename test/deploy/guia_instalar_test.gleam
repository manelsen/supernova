//// PRD-W, W-09: every command the installation guide cites exists. The
//// guide is read by people who cannot ask the code what it means.

import gleam/list
import gleam/string
import gleeunit/should

@external(erlang, "isolation_test_ffi", "read_file")
fn read_file(path: String) -> String

fn guide() -> String {
  read_file("docs/operations/INSTALAR.md")
}

fn script() -> String {
  read_file("scripts/instalar/instalar.sh")
}

fn words(text: String) -> List(String) {
  text
  |> string.replace("\n", " ")
  |> string.replace("`", " ")
  |> string.split(" ")
  |> list.filter(fn(w) { w != "" })
}

/// The commands instalar.sh understands: the cases of `principal`.
fn commands() -> List(String) {
  let assert Ok(#(_, body)) = string.split_once(script(), "\nprincipal() {")
  body
  |> string.split("\n")
  |> list.map(string.trim)
  |> list.filter_map(fn(line) {
    case string.split_once(line, ")") {
      Ok(#(name, _)) ->
        case
          name != ""
          && string.lowercase(name) == name
          && !string.contains(name, " ")
          && !string.contains(name, "$")
          && !string.contains(name, "*")
          && !string.contains(name, "-")
        {
          True -> Ok(name)
          False -> Error(Nil)
        }
      Error(_) -> Error(Nil)
    }
  })
}

/// What follows each "bash .../instalar.sh" in the guide.
fn cited() -> List(String) {
  let ws = words(guide())
  list.zip(ws, list.zip(list.drop(ws, 1), list.drop(ws, 2)))
  |> list.filter_map(fn(triple) {
    let #(before, #(word, after)) = triple
    case before == "bash" && string.ends_with(word, "instalar.sh") {
      True -> Ok(after)
      False -> Error(Nil)
    }
  })
}

pub fn every_command_in_the_guide_exists_test() {
  let known = commands()
  known |> list.contains("atualizar") |> should.be_true
  cited()
  |> list.filter(fn(word) {
    !string.starts_with(word, "--") && string.lowercase(word) == word
  })
  |> list.filter(fn(word) { !list.contains(known, word) })
  |> should.equal([])
}

pub fn every_option_in_the_guide_exists_test() {
  let options =
    cited() |> list.filter(string.starts_with(_, "--")) |> list.unique
  options |> should.not_equal([])
  options
  |> list.filter(fn(option) { !string.contains(script(), option <> ")") })
  |> should.equal([])
}

pub fn every_answer_in_the_guide_exists_test() {
  let sources =
    script()
    <> read_file("src/supernova/instalacao/nao_interativo.gleam")
    <> read_file("src/supernova/instalacao_main.gleam")
  let answers =
    words(guide())
    |> list.flat_map(string.split(_, "="))
    |> list.map(fn(w) {
      w
      |> string.replace(":", "")
      |> string.replace(",", "")
      |> string.replace(".", "")
    })
    |> list.filter(string.starts_with(_, "INSTALAR_"))
    |> list.unique
  list.length(answers) |> fn(n) { n >= 15 } |> should.be_true
  answers
  |> list.filter(fn(name) { !string.contains(sources, name) })
  |> should.equal([])
}

pub fn the_chat_commands_in_the_guide_exist_test() {
  let usage = read_file("src/supernova/core/closed_group/commands.gleam")
  guide() |> string.contains("/acesso codigo") |> should.be_true
  usage |> string.contains("/acesso codigo [membro|admin]") |> should.be_true
}

pub fn the_supernova_command_is_made_by_the_installer_test() {
  guide()
  |> string.contains("/opt/supernova/supernova atualizar")
  |> should.be_true
  script() |> string.contains("> \"$DIR/supernova\"") |> should.be_true
}
