import gleam/int
import gleam/list
import gleam/string
import supernova/adapters/telegram_tool_window as window

const header = "Aguarde…\n<blockquote>"

pub fn renders_one_call_test() {
  let text =
    window.new()
    |> window.add_round([#("computador", "computador: ls -la ~/trabalho")])
    |> window.render
  assert text == header <> "⚙️ computador: ls -la ~/trabalho</blockquote>"
}

pub fn groups_only_adjacent_identical_lines_test() {
  let computer = #("computador", "computador: ls")
  let fetch = #("web_fetch", "web_fetch: example.org")
  let text =
    [computer, computer, computer, fetch, computer, computer]
    |> list.fold(window.new(), fn(state, call) {
      window.add_round(state, [call])
    })
    |> window.render
  assert text
    == header
    <> "⚙️ computador: ls ×3\n→ web_fetch: example.org\n→ computador: ls ×2</blockquote>"
}

pub fn keeps_the_last_eight_calls_before_grouping_test() {
  let call = #("tool", "tool: same")
  let text =
    [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    |> list.fold(window.new(), fn(state, index) {
      let entry = case index <= 4 {
        True -> call
        False -> #("tool", "tool: " <> int.to_string(index))
      }
      window.add_round(state, [entry])
    })
    |> window.render
  assert text
    == header
    <> "⚙️ tool: same ×2\n→ tool: 5\n→ tool: 6\n→ tool: 7\n→ tool: 8\n→ tool: 9\n→ tool: 10</blockquote>"
}

pub fn keeps_only_the_latest_parallel_note_and_escapes_html_test() {
  let text =
    window.new()
    |> window.add_round([#("old", "old"), #("old", "old")])
    |> window.add_round([#("a<b", "a<b: <tag> & &lt;"), #("b", "b")])
    |> window.add_round([#("last", "last")])
    |> window.render
  assert string.starts_with(
    text,
    header
      <> "⚡ Orquestração Paralela: Executando 2 tarefas simultâneas (a&lt;b, b).\n─────────────────────\n",
  )
  assert string.ends_with(
    text,
    "⚙️ old ×2\n→ a&lt;b: &lt;tag&gt; &amp; &amp;lt;\n→ b\n→ last</blockquote>",
  )
}
