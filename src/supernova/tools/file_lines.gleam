//// Literal search and numbered pages of one authorized UTF-8 file.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

pub fn page(
  text: String,
  query: Option(String),
  first: Int,
  count: Int,
) -> Result(String, String) {
  case first, count, query {
    n, _, _ if n < 1 -> Error("start_line must be positive")
    _, n, _ if n < 1 || n > 200 -> Error("max_lines must be 1..200")
    _, _, Some("") -> Error("search needs a non-empty literal query")
    _, _, Some(q) ->
      case string.contains(q, "\n") || string.contains(q, "\r") {
        True -> Error("search needs a single line")
        False -> Ok(lines(text, query, 1, first, count, 12_000, []))
      }
    _, _, None -> Ok(lines(text, query, 1, first, count, 12_000, []))
  }
}

fn lines(
  text: String,
  query: Option(String),
  number: Int,
  first: Int,
  remaining: Int,
  budget: Int,
  acc: List(String),
) -> String {
  case text {
    "" ->
      case acc, query {
        [], None -> "(end of file)"
        [], Some(_) -> "(no matches)"
        _, _ -> string.join(list.reverse(acc), "\n")
      }
    _ -> {
      let #(raw, rest) = case string.split_once(text, "\n") {
        Ok(pair) -> pair
        Error(_) -> #(text, "")
      }
      let hit =
        number >= first
        && case query {
          None -> True
          Some(q) -> string.contains(raw, q)
        }
      case hit {
        False -> lines(rest, query, number + 1, first, remaining, budget, acc)
        True -> {
          let line = case string.ends_with(raw, "\r") {
            True -> string.drop_end(raw, 1)
            False -> raw
          }
          let preview = case string.length(line) > 1024 {
            True -> string.slice(line, 0, 1024) <> "…"
            False -> line
          }
          let n = int.to_string(number)
          let row = n <> ": " <> preview
          let cost = string.length(row) + 1
          case remaining == 0 || cost > budget {
            True ->
              string.join(
                list.reverse(["[next start_line=" <> n <> "]", ..acc]),
                "\n",
              )
            False ->
              lines(
                rest,
                query,
                number + 1,
                first,
                remaining - 1,
                budget - cost,
                [row, ..acc],
              )
          }
        }
      }
    }
  }
}
