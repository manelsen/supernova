//// The person's Google Calendar, by its secret address in iCal format
//// (PRD-G, fase 1). Whoever has the address reads the calendar, so it is
//// kept like a password: sealed under `SUPERNOVA_COFRE_KEY`, out of the
//// model, the history and the logs. It arrives pasted in the private chat,
//// and is read only to fetch the calendar for the `agenda_google` tool.
////
//// `<self>/agenda_google.json`: `{"selado": "..."}`.

import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/core/agent_identity

/// The address, with its scheme.
const prefixo = "https://calendar.google.com/calendar/ical/"

/// What marks the address anywhere in a message, with or without a scheme
/// and glued to whatever comes before it.
const marca = "calendar.google.com/calendar/ical/"

/// What is kept in a message instead of the address.
pub const omitido = "[endereço da agenda omitido]"

pub fn path(data_dir: String, principal: String) -> String {
  agent_identity.self_dir(data_dir, principal) <> "/agenda_google.json"
}

/// The first Google Calendar iCal address in a message, if any:
/// `https://calendar.google.com/calendar/ical/<agenda>/<private-...|public>/basic.ics`.
pub fn reconhecer(texto: String) -> Option(String) {
  candidatos(texto)
  |> list.map(fn(c) { "https://" <> c })
  |> list.find(endereco_valido)
  |> option.from_result
}

/// A message with something that looks like the address, valid or not:
/// a secret may be in it, so it is kept from the model too.
pub fn parece_endereco(texto: String) -> Bool {
  string.contains(texto, marca)
}

/// The message with every such address taken out, even a malformed one,
/// wherever it starts: the same scan as `parece_endereco`, so whatever
/// is detected is also removed.
pub fn ocultar(texto: String) -> String {
  case string.split(texto, marca) {
    [] | [_] -> texto
    [antes, ..partes] ->
      list.fold(partes, sem_esquema(antes), fn(acc, parte) {
        let #(_, depois) = corta(parte)
        acc <> omitido <> sem_esquema(depois)
      })
  }
}

/// Each address in a message, from the mark to its end, without scheme.
fn candidatos(texto: String) -> List(String) {
  case string.split(texto, marca) {
    [] | [_] -> []
    [_, ..partes] ->
      list.map(partes, fn(parte) {
        let #(endereco, _) = corta(parte)
        marca <> endereco
      })
  }
}

/// What follows the mark: the rest of the address, then the rest of the
/// message. The address ends after `basic.ics` or at the first character
/// that cannot be in it.
fn corta(parte: String) -> #(String, String) {
  corta_loop(string.to_graphemes(parte), [])
}

fn corta_loop(resto: List(String), dentro: List(String)) -> #(String, String) {
  case resto {
    [] -> #(string.concat(list.reverse(dentro)), "")
    ["b", "a", "s", "i", "c", ".", "i", "c", "s", ..depois] -> #(
      string.concat(list.reverse(["basic.ics", ..dentro])),
      string.concat(depois),
    )
    [c, ..depois] ->
      case fim_do_endereco(c) {
        True -> #(string.concat(list.reverse(dentro)), string.concat(resto))
        False -> corta_loop(depois, [c, ..dentro])
      }
  }
}

fn fim_do_endereco(c: String) -> Bool {
  string.trim(c) == ""
  || list.contains(
    [
      " ", "\u{00A0}", "\u{2007}", "\u{202F}", "\"", "'", "`", "<", ">", "(",
      ")", "[", "]", "{", "}", "|",
    ],
    c,
  )
}

/// A scheme left right before the mark goes with the address.
fn sem_esquema(texto: String) -> String {
  case string.ends_with(texto, "https://"), string.ends_with(texto, "http://") {
    True, _ -> string.drop_end(texto, string.length("https://"))
    _, True -> string.drop_end(texto, string.length("http://"))
    _, _ -> texto
  }
}

fn endereco_valido(endereco: String) -> Bool {
  case string.split(string.drop_start(endereco, string.length(prefixo)), "/") {
    [agenda, chave, "basic.ics"] ->
      agenda != ""
      && !string.contains(agenda, "?")
      && {
        chave == "public"
        || {
          string.starts_with(chave, "private-")
          && string.length(chave) > string.length("private-")
        }
      }
    _ -> False
  }
}

pub fn guardar(
  data_dir: String,
  principal: String,
  key: String,
  endereco: String,
) -> Result(Nil, String) {
  let text =
    json.object([#("selado", json.string(seal(key, endereco)))])
    |> json.to_string
  let target = path(data_dir, principal)
  use _ <- result.try(ensure_dir(agent_identity.self_dir(data_dir, principal)))
  use _ <- result.try(write_file(target <> ".tmp", text))
  rename(target <> ".tmp", target)
}

/// The address, when the person connected the calendar.
pub fn endereco(
  data_dir: String,
  principal: String,
  key: String,
) -> Result(Option(String), String) {
  let target = path(data_dir, principal)
  case file_exists(target) {
    Error(reason) -> Error(reason)
    Ok(False) -> Ok(None)
    Ok(True) -> {
      use text <- result.try(read_file(target))
      use selado <- result.try(
        json.parse(text, decode.at(["selado"], decode.string))
        |> result.replace_error("the calendar file is damaged"),
      )
      open(key, selado)
      |> result.map(Some)
      |> result.replace_error("the vault cannot open the calendar address")
    }
  }
}

/// Forget the address. True when there was one.
pub fn apagar(data_dir: String, principal: String) -> Result(Bool, String) {
  let target = path(data_dir, principal)
  case file_exists(target) {
    Error(reason) -> Error(reason)
    Ok(False) -> Ok(False)
    Ok(True) -> delete_file(target) |> result.replace(True)
  }
}

@external(erlang, "supernova_cofre_ffi", "seal")
fn seal(key: String, plain: String) -> String

@external(erlang, "supernova_cofre_ffi", "open")
fn open(key: String, sealed: String) -> Result(String, Nil)

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "file_exists")
fn file_exists(path: String) -> Result(Bool, String)

@external(erlang, "supernova_file_system_ffi", "delete_file")
fn delete_file(path: String) -> Result(Nil, String)

@external(erlang, "supernova_self_ffi", "rename_file")
fn rename(from: String, to: String) -> Result(Nil, String)
