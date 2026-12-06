import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/string

@external(erlang, "supernova_tool_description_ffi", "ordered_fields")
fn ordered_fields(json: String) -> Result(List(#(String, Dynamic)), Nil)

const sensitive = [
  "senha", "password", "token", "secret", "segredo", "credencial", "credential",
  "key", "apikey", "chave",
]

/// A field is sensitive when a whole part of its lowercased name, split on
/// `_`, `-` and `.`, is in the list: `api_key` is, `keyboard` is not.
fn is_sensitive(name: String) -> Bool {
  string.lowercase(name)
  |> string.replace("-", "_")
  |> string.replace(".", "_")
  |> string.split("_")
  |> list.any(list.contains(sensitive, _))
}

/// Describe a tool call in plain text without displaying sensitive fields.
pub fn describe(name: String, arguments: String) -> String {
  let fields =
    ordered_fields(arguments)
    |> result.unwrap([])
    |> list.filter(fn(field) { !is_sensitive(field.0) })
  let text = fn(key) {
    list.key_find(fields, key)
    |> result.try(fn(value) {
      decode.run(value, decode.string) |> result.map_error(fn(_) { Nil })
    })
  }
  let command = text("command")
  let action = text("action")
  let target = case name {
    "computador" -> result.lazy_or(text("path"), fn() { text("url") })
    _ -> text("path")
  }
  case name, command, action, target {
    "computador", Ok(command), _, _ | "safe_shell", Ok(command), _, _ ->
      name <> ": " <> preview(command, 70)
    "computador", _, Ok(action), Ok(target)
    | "file_system", _, Ok(action), Ok(target)
    -> name <> " " <> preview(action, 60) <> ": " <> preview(target, 60)
    "computador", _, Ok(action), _ | "file_system", _, Ok(action), _ ->
      name <> ": " <> preview(action, 60)
    _, _, _, _ ->
      case list.find_map(fields, fn(field) { scalar(field.1) }) {
        Ok(value) -> name <> ": " <> preview(value, 60)
        Error(_) -> name
      }
  }
}

fn scalar(value: Dynamic) -> Result(String, List(decode.DecodeError)) {
  decode.run(
    value,
    decode.one_of(decode.string, [
      decode.int |> decode.map(int.to_string),
      decode.float |> decode.map(float.to_string),
    ]),
  )
}

fn preview(value: String, limit: Int) -> String {
  let line =
    value
    |> string.replace("\r\n", " ")
    |> string.replace("\n", " ")
    |> string.replace("\r", " ")
  case string.length(line) > limit {
    True -> string.slice(line, 0, limit) <> "…"
    False -> line
  }
}
