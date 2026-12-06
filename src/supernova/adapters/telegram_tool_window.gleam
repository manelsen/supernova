import gleam/int
import gleam/list
import gleam/string

pub opaque type Window {
  Window(recent: List(String), parallel_note: String)
}

/// Start with no calls.
pub fn new() -> Window {
  Window([], "")
}

/// Append a round of tool names and their plain-text descriptions.
pub fn add_round(window: Window, calls: List(#(String, String))) -> Window {
  let recent =
    list.reverse(calls)
    |> list.map(fn(call) { call.1 })
    |> list.append(window.recent)
    |> list.take(8)
  let parallel_note = case calls {
    [_, _, ..] -> {
      let names = list.map(calls, fn(call) { call.0 }) |> string.join(", ")
      "⚡ Orquestração Paralela: Executando "
      <> int.to_string(list.length(calls))
      <> " tarefas simultâneas ("
      <> escape_html(names)
      <> ").\n─────────────────────\n"
    }
    _ -> window.parallel_note
  }
  Window(recent, parallel_note)
}

/// Render the latest calls as Telegram HTML.
pub fn render(window: Window) -> String {
  let lines =
    window.recent
    |> list.fold([], fn(groups, line) {
      case groups {
        [#(previous, count), ..rest] if previous == line -> [
          #(line, count + 1),
          ..rest
        ]
        _ -> [#(line, 1), ..groups]
      }
    })
    |> list.index_map(fn(group, index) {
      let #(line, count) = group
      let prefix = case index {
        0 -> "⚙️ "
        _ -> "→ "
      }
      let suffix = case count {
        1 -> ""
        _ -> " ×" <> int.to_string(count)
      }
      prefix <> escape_html(line) <> suffix
    })
    |> string.join("\n")
  "Aguarde…\n<blockquote>" <> window.parallel_note <> lines <> "</blockquote>"
}

/// Keep a shortened preview of the newest call after a size refusal.
pub fn render_shorter(window: Window) -> String {
  let recent = case window.recent {
    [line, ..] -> [
      string.slice(line, 0, int.min(30, string.length(line) / 2)) <> "…",
    ]
    [] -> []
  }
  render(Window(recent, ""))
}

fn escape_html(text: String) -> String {
  text
  |> string.replace("&", "&amp;")
  |> string.replace("<", "&lt;")
  |> string.replace(">", "&gt;")
}
