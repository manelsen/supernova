//// Warming the index after a turn (PENDENCIAS, 3.1): the excerpts a
//// conversation gained since the last run are embedded then, not when the
//// person asks something. The first `lembrar` after a busy week paid for the
//// whole week's embeddings and got close to its 15 s timeout.

import exception
import gleam/erlang/process
import gleam/list
import gleam/result
import gleam/string
import gleeunit/should
import supernova/core/session/history_store.{HistoryStore, StoredMessage}
import supernova/decision/pure
import supernova/decision/types
import supernova/memory/recall
import supernova/memory/runtime
import supernova/memory/warm
import test_workspace

// 2026-11-26 12:00 UTC, in milliseconds.
const base = 1_795_694_400_000

const minute = 60_000

fn with_dir(body: fn(String) -> a) -> a {
  let dir = test_workspace.create_temp_dir("warm")
  use <- exception.defer(fn() { test_workspace.remove_dir_recursive(dir) })
  body(dir)
}

fn say(dir: String, session: String, messages: List(#(String, String, Int))) {
  let store = HistoryStore(data_dir: dir, limit: 100)
  let stored =
    list.map(messages, fn(m) {
      StoredMessage(role: m.0, content: m.1, at: base + m.2 * minute)
    })
  let assert Ok(Nil) = history_store.append(store, session, stored)
  Nil
}

/// Three excerpts: one per closed exchange, in the seeding of
/// `recall_test.gleam`.
fn seed(dir: String) {
  say(dir, "telegram:-100:42", [
    #("user", "levei minha mãe no cardiologista", 30),
    #("assistant", "Como foi?", 31),
    #("user", "ela vai fazer um exame", 32),
  ])
}

/// Counts embedding calls by kind ("document" or "query") and answers a fixed
/// vector. `status` lets a test make the embedding fail.
fn embed_transport(
  calls: process.Subject(String),
  status: Int,
) -> types.Transport {
  fn(url, _headers, body) {
    case url == pure.embed_url(types.Gemini) {
      True -> {
        let kind = case string.contains(body, "RETRIEVAL_QUERY") {
          True -> "query"
          False -> "document"
        }
        process.send(calls, kind)
        case status {
          200 -> Ok(#(200, "{\"embedding\":{\"values\":[1,0]}}"))
          _ -> Ok(#(status, "{\"error\":\"nope\"}"))
        }
      }
      False -> {
        process.send(calls, "decide")
        Ok(#(
          200,
          "{\"answers\":{\"falado\":{\"noul\":0.9},\"t1\":{\"noul\":0.9},\"t2\":{\"noul\":0.9},\"t3\":{\"noul\":0.9}},\"usage\":{\"total_input_tokens\":700}}",
        ))
      }
    }
  }
}

fn settings(transport: types.Transport) -> runtime.Settings {
  runtime.Settings(
    transport: transport,
    temporal: False,
    endpoint: pure.endpoint(types.Gemini, "k"),
    thresholds: runtime.default_thresholds(types.Gemini),
    gate_timeout_ms: 2000,
    recall_timeout_ms: 5000,
    admit: runtime.no_ledger,
  )
}

fn drain(calls: process.Subject(String), acc: List(String)) -> List(String) {
  case process.receive(calls, 0) {
    Ok(kind) -> drain(calls, [kind, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

fn documents(calls: process.Subject(String)) -> Int {
  drain(calls, []) |> list.count(fn(kind) { kind == "document" })
}

// --- what warming does ------------------------------------------------------

pub fn warming_embeds_the_excerpts_the_index_lacks_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let result =
    warm.warm(settings(embed_transport(calls, 200)), dir, "telegram:42", -180)

  let assert Ok(warm.Warmed(embedded: 1, failures: 0, ..)) = result

  // Nothing asked yet: no query vector, and a vector line per excerpt.
  drain(calls, []) |> should.equal(["document"])
  let assert Ok(index) = read_file(recall.index_path(dir, "telegram:42"))
  string.split(index, "\n")
  |> list.filter(fn(l) { l != "" })
  |> list.length
  |> should.equal(1)
}

/// The point of the story: the first `lembrar` after the warm does not pay
/// for the conversation's embeddings.
pub fn after_warming_the_first_recall_embeds_only_the_question_test() {
  use dir <- with_dir
  seed(dir)
  let warm_calls = process.new_subject()
  let _ =
    warm.warm(
      settings(embed_transport(warm_calls, 200)),
      dir,
      "telegram:42",
      -180,
    )

  let recall_calls = process.new_subject()
  let outcome =
    recall.recall(
      settings(embed_transport(recall_calls, 200)),
      dir,
      "telegram:42",
      -180,
      "o cardiologista",
    )
  // Every excerpt already had a vector: the query is the only document-free
  // cost left, and it still answers.
  documents(recall_calls) |> should.equal(0)
  outcome.decision_tokens |> should.equal(700)
  outcome.text |> string.contains("cardiologista") |> should.be_true()
}

pub fn warming_again_embeds_nothing_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let settings = settings(embed_transport(calls, 200))
  let _ = warm.warm(settings, dir, "telegram:42", -180)
  let _ = drain(calls, [])

  warm.warm(settings, dir, "telegram:42", -180)
  |> should.equal(Ok(warm.NothingMissing))

  documents(calls) |> should.equal(0)
}

pub fn there_is_nothing_to_warm_without_conversations_test() {
  use dir <- with_dir
  let calls = process.new_subject()
  warm.warm(settings(embed_transport(calls, 200)), dir, "telegram:42", -180)
  |> should.equal(Ok(warm.NothingMissing))
  drain(calls, []) |> should.equal([])
}

// --- what warming refuses to do --------------------------------------------

// Fail closed: without admission the embeddings do not happen, and the index
// stays as it was.
pub fn without_admission_nothing_is_embedded_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let capped =
    runtime.Settings(
      ..settings(embed_transport(calls, 200)),
      admit: runtime.refuse,
    )

  warm.warm(capped, dir, "telegram:42", -180) |> should.equal(Ok(warm.Refused))
  drain(calls, []) |> should.equal([])
  read_file(recall.index_path(dir, "telegram:42"))
  |> result.is_ok
  |> should.be_false()
}

// A provider that refuses one batch does not corrupt the index nor stop the
// next attempt: the excerpts stay missing and are embedded later.
pub fn a_failed_batch_leaves_the_excerpts_missing_test() {
  use dir <- with_dir
  seed(dir)
  let failing = process.new_subject()
  let assert Ok(warm.Warmed(embedded: 0, failures: 1, ..)) =
    warm.warm(settings(embed_transport(failing, 500)), dir, "telegram:42", -180)

  read_file(recall.index_path(dir, "telegram:42"))
  |> result.is_ok
  |> should.be_false()

  let calls = process.new_subject()
  let assert Ok(warm.Warmed(embedded: 1, failures: 0, ..)) =
    warm.warm(settings(embed_transport(calls, 200)), dir, "telegram:42", -180)
  documents(calls) |> should.equal(1)
}

// --- the gate ---------------------------------------------------------------

// Warming is not free: at most once per interval, and the stamp is taken
// before the work, so two turns in a row do not start two of them.
pub fn should_warm_waits_the_interval_test() {
  warm.should_warm(now_ms: 1_000_000, last_ms: 0, interval_ms: 300_000)
  |> should.be_true()
  warm.should_warm(now_ms: 1_100_000, last_ms: 1_000_000, interval_ms: 300_000)
  |> should.be_false()
  warm.should_warm(now_ms: 1_300_000, last_ms: 1_000_000, interval_ms: 300_000)
  |> should.be_true()
  // A clock that went backwards does not lock the index forever.
  warm.should_warm(now_ms: 500_000, last_ms: 1_000_000, interval_ms: 300_000)
  |> should.be_true()
}

// The turn hook: with the memory off there is nothing to warm, no process
// starts and no stamp is taken.
pub fn without_the_memory_nothing_is_scheduled_test() {
  runtime.clear()
  warm.clear_stamp()
  warm.after_turn("telegram:42", "/tmp/does-not-exist", -180, now_ms: 1_000_000)
  |> should.be_false()
  warm.last_warm_at() |> should.equal(0)
}

// With the memory on the first turn after a while warms the index and stamps
// the clock; the next one, right after, stands aside.
pub fn one_warm_per_interval_test() {
  use dir <- with_dir
  let calls = process.new_subject()
  runtime.configure(settings(embed_transport(calls, 200)))
  use <- exception.defer(fn() {
    runtime.clear()
    warm.clear_stamp()
  })
  warm.clear_stamp()

  warm.after_turn("telegram:42", dir, -180, now_ms: 1_000_000)
  |> should.be_true()
  warm.last_warm_at() |> should.equal(1_000_000)

  warm.after_turn("telegram:42", dir, -180, now_ms: 1_100_000)
  |> should.be_false()
  warm.last_warm_at() |> should.equal(1_000_000)
}

// --- helpers ----------------------------------------------------------------

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)
