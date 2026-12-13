import gleam/list
import gleam/string
import gleeunit
import gleeunit/should
import supernova/tools/file_system
import test_workspace

pub fn main() {
  gleeunit.main()
}

pub fn read_write_and_list_within_workspace_test() {
  let workspace = "/tmp"
  let file_name = "supernova_fs_test.txt"
  let content = "hello from filesystem test"

  file_system.write(workspace, file_name, content) |> should.equal(Ok(Nil))
  file_system.read(workspace, file_name) |> should.equal(Ok(content))

  case file_system.list(workspace, ".") {
    Ok(entries) -> list.contains(entries, file_name) |> should.equal(True)
    Error(reason) -> panic as reason
  }
}

pub fn path_traversal_is_blocked_test() {
  case file_system.read("/tmp", "../etc/passwd") {
    Ok(_) -> panic as "Expected path traversal to be blocked"
    Error(_) -> Nil
  }
}

pub fn absolute_path_is_blocked_test() {
  file_system.read("workspace", "/etc/passwd")
  |> should.equal(Error("Absolute path blocked: /etc/passwd"))

  file_system.write("workspace", "/etc/passwd", "x")
  |> should.equal(Error("Absolute path blocked: /etc/passwd"))

  file_system.list("workspace", "/etc")
  |> should.equal(Error("Absolute path blocked: /etc"))
}

pub fn tool_definition_has_expected_name_test() {
  let tool = file_system.tool()
  tool.name |> should.equal("file_system")
}

pub fn range_read_and_literal_search_use_line_numbers_and_a_cursor_test() {
  use dir <- test_workspace.with_isolated_workspace("file-lines")
  let path = dir <> "/fonte"
  let assert Ok(_) =
    file_system.write_at(path, "início\r\n[a] um\r\noutro\r\n[a] dois\r\n")
  let run = fn(args) { file_system.execute_at(path, args, False) }
  run("{\"action\":\"read\",\"start_line\":2,\"max_lines\":2}")
  |> should.equal(Ok("2: [a] um\n3: outro\n[next start_line=4]"))
  run("{\"action\":\"search\",\"query\":\"[a]\",\"max_lines\":1}")
  |> should.equal(Ok("2: [a] um\n[next start_line=4]"))
  run("{\"action\":\"search\",\"query\":\"[a]\",\"start_line\":4}")
  |> should.equal(Ok("4: [a] dois"))
  run("{\"action\":\"search\",\"query\":\"não existe\"}")
  |> should.equal(Ok("(no matches)"))
  run("{\"action\":\"read\",\"start_line\":5}")
  |> should.equal(Ok("(end of file)"))
  // The original unnumbered read is unchanged, including line endings.
  run("{\"action\":\"read\"}")
  |> should.equal(Ok("início\r\n[a] um\r\noutro\r\n[a] dois\r\n"))
  run("{\"action\":\"read\",\"start_line\":0}") |> should.be_error()
  run("{\"action\":\"search\",\"query\":\"\"}") |> should.be_error()
  run("{\"action\":\"read\",\"max_lines\":201}") |> should.be_error()
}

pub fn edit_replaces_one_literal_match_only_on_the_authorized_path_test() {
  use dir <- test_workspace.with_isolated_workspace("edit-once")
  let path = dir <> "/fonte"
  let assert Ok(_) = file_system.write_at(path, "a\ncoração\nfim\n")
  let edit =
    "{\"action\":\" EDIT \",\"path\":\"outra\",\"old_text\":\"coração\\nfim\",\"new_text\":\"sol\\nlua\"}"
  file_system.execute_at(path, edit, False)
  |> should.equal(Error("Write not authorized"))
  file_system.read_at(path) |> should.equal(Ok("a\ncoração\nfim\n"))
  file_system.execute_at(path, edit, True) |> should.equal(Ok("ok"))
  file_system.read_at(path) |> should.equal(Ok("a\nsol\nlua\n"))
  file_system.read_at(dir <> "/outra") |> should.be_error()
  file_system.execute_at(path, edit, True) |> should.be_error()
  file_system.read_at(path) |> should.equal(Ok("a\nsol\nlua\n"))
}

pub fn edits_reject_ambiguous_overlapping_or_missing_input_test() {
  use dir <- test_workspace.with_isolated_workspace("edit-ambiguous")
  let path = dir <> "/f"
  let assert Ok(_) = file_system.write_at(path, "aaa\nsol\nsol\n")
  list.each(
    [
      "{\"action\":\"edit\",\"old_text\":\"sol\",\"new_text\":\"x\"}",
      "{\"action\":\"edit\",\"old_text\":\"aa\",\"new_text\":\"x\"}",
      "{\"action\":\"edit\",\"old_text\":\"\",\"new_text\":\"x\"}",
      "{\"action\":\"edit\",\"old_text\":\"aaa\"}",
      "{\"action\":\"write\"}",
    ],
    fn(args) {
      file_system.execute_at(path, args, True) |> should.be_error()
      file_system.read_at(path) |> should.equal(Ok("aaa\nsol\nsol\n"))
    },
  )
}

pub fn bounded_text_operations_reject_binary_and_oversize_input_test() {
  use dir <- test_workspace.with_isolated_workspace("file-limits")
  let path = dir <> "/f"
  let run = fn() {
    file_system.execute_at(
      path,
      "{\"action\":\"read\",\"start_line\":1}",
      False,
    )
  }
  let assert Ok(_) = file_system.write_at(path, "a\u{0}b")
  run() |> should.be_error()
  let assert Ok(_) = file_system.write_at(path, string.repeat("x", 1_048_577))
  run() |> should.be_error()
  let assert Ok(_) = file_system.write_at(path, string.repeat("á", 40_000))
  let assert Ok(text) = run()
  { string.length(text) < 16_384 } |> should.be_true()
  text |> string.contains("…") |> should.be_true()
}
