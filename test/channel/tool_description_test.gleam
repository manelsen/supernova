import gleam/list
import gleam/string
import supernova/channel/tool_description

pub fn describes_tool_arguments_test() {
  [
    #("computador", "{\"command\":\"ls\",\"action\":\"run\"}", "computador: ls"),
    #(
      "computador",
      "{\"action\":\"open\",\"path\":\"/work\",\"url\":\"https://example.org\"}",
      "computador open: /work",
    ),
    #(
      "computador",
      "{\"action\":\"open\",\"url\":\"https://example.org\"}",
      "computador open: https://example.org",
    ),
    #("computador", "{\"action\":\"open\"}", "computador: open"),
    #("safe_shell", "{\"command\":\"ls\"}", "safe_shell: ls"),
    #(
      "file_system",
      "{\"action\":\"read\",\"path\":\"notes\"}",
      "file_system read: notes",
    ),
    #("file_system", "{\"action\":\"read\"}", "file_system: read"),
    #("web_fetch", "", "web_fetch"),
    #("web_fetch", "{}", "web_fetch"),
    #(
      "web_fetch",
      "{\"z\":false,\"url\":\"https://example.org\",\"a\":2}",
      "web_fetch: https://example.org",
    ),
    #("tool", "{\"number\":1.5}", "tool: 1.5"),
    #("tool", "{\"number\":42}", "tool: 42"),
    #("tool", "{", "tool"),
    #("tool", "{\"a\":1} extra", "tool"),
    #("tool", "[\"value\"]", "tool"),
  ]
  |> list.each(fn(example) {
    let #(name, arguments, expected) = example
    assert tool_description.describe(name, arguments) == expected
  })
}

pub fn keeps_sensitive_and_nested_values_out_of_the_preview_test() {
  let sensitive =
    "{\"SeNhA\":\"x\",\"PASSWORD\":\"x\",\"myToken\":\"x\",\"Secret\":\"x\",\"segredo\":\"x\",\"credencial\":\"x\",\"credential\":\"x\",\"apiKEY\":\"x\",\"Chave\":\"x\""
  assert tool_description.describe("tool", sensitive <> "}") == "tool"
  assert tool_description.describe(
      "tool",
      sensitive
        <> ",\"nested\":{\"token\":\"x\"},\"z\":\"public\",\"a\":\"later\"}",
    )
    == "tool: public"
}

pub fn normalizes_newlines_and_cuts_on_grapheme_boundaries_test() {
  let grapheme = "é👩🏽‍💻"
  let command = string.repeat(grapheme, 35)
  let path = string.repeat(grapheme, 30)
  assert tool_description.describe(
      "safe_shell",
      "{\"command\":\"" <> command <> "x\"}",
    )
    == "safe_shell: " <> command <> "…"
  assert tool_description.describe(
      "file_system",
      "{\"action\":\"read\",\"path\":\"" <> path <> "x\"}",
    )
    == "file_system read: " <> path <> "…"
  assert tool_description.describe("tool", "{\"a\":\"" <> path <> "\"}")
    == "tool: " <> path
  assert tool_description.describe(
      "safe_shell",
      "{\"command\":\"one\\r\\ntwo\\nthree\\rfour\"}",
    )
    == "safe_shell: one two three four"
}
