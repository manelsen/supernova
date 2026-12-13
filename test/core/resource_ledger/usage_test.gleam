//// Tests for the Resource Ledger usage trail and persistence
////
//// Integration tests using temp directories under /tmp. No network, no DB.

import gleam/erlang/process
import gleam/float
import gleam/int
import gleam/list
import gleam/string
import gleeunit
import gleeunit/should
import supernova/core/resource_ledger/actor
import supernova/core/resource_ledger/pure
import supernova/core/resource_ledger/types.{LLMUsage, ToolUsage}
import supernova/llm/pricing

pub fn main() -> Nil {
  gleeunit.main()
}

// ============================================================================
// FFI
// ============================================================================

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "file_exists")
fn file_exists(path: String) -> Result(Bool, String)

@external(erlang, "file", "del_dir_r")
fn del_dir_r(path: String) -> Result(Nil, Nil)

@external(erlang, "erlang", "unique_integer")
fn unique_integer() -> Int

@external(erlang, "os", "getpid")
fn os_getpid() -> String

@external(erlang, "erlang", "list_to_binary")
fn list_to_binary(value: String) -> String

// ============================================================================
// Helpers
// ============================================================================

/// 2024-06-15T12:00:00Z
const now_ms: Int = 1_718_452_800_000

const day: String = "2024-06-15"

fn temp_dir() -> String {
  "/tmp/supernova_ledger_test_"
  <> list_to_binary(os_getpid())
  <> "_"
  <> int.to_string(unique_integer())
}

fn cleanup(dir: String) -> Nil {
  let _ = del_dir_r(dir)
  Nil
}

fn assert_close(actual: Float, expected: Float) -> Nil {
  should.be_true(float.absolute_value(actual -. expected) <. 1.0e-12)
}

fn file_exists_now(path: String) -> Bool {
  case file_exists(path) {
    Ok(exists) -> exists
    Error(_) -> False
  }
}

// ============================================================================
// Recording and querying the usage trail
// ============================================================================

pub fn record_usage_per_principal_test() {
  let dir = temp_dir()
  cleanup(dir)
  let assert Ok(ledger) =
    actor.start_persistent_with_clock(dir, fn() { now_ms })

  actor.record_llm_usage(ledger, "user_1", "openai", "gpt-4o", 100, 50, 0.01)
  actor.record_tool_usage(ledger, "user_1", "shell", True)
  actor.record_llm_usage(
    ledger,
    "user_2",
    "anthropic",
    "claude",
    200,
    100,
    0.02,
  )

  let user_1_usage = actor.get_usage(ledger, "user_1")
  list.length(user_1_usage)
  |> should.equal(2)

  case user_1_usage {
    [
      LLMUsage("user_1", "openai", "gpt-4o", 100, 0, 50, cost, timestamp, _),
      ToolUsage("user_1", "shell", True, tool_timestamp),
    ] -> {
      assert_close(cost, 0.01)
      timestamp
      |> should.equal(now_ms)
      tool_timestamp
      |> should.equal(now_ms)
    }
    _ -> should.fail()
  }

  list.length(actor.get_usage(ledger, "user_2"))
  |> should.equal(1)

  list.length(actor.get_usage(ledger, "nobody"))
  |> should.equal(0)

  list.length(actor.get_all_usage(ledger))
  |> should.equal(3)

  assert_close(actor.get_daily_cost(ledger, day), 0.03)
  assert_close(actor.get_daily_cost_for(ledger, day, "user_1"), 0.01)
  assert_close(actor.get_daily_cost_for(ledger, day, "user_2"), 0.02)
  assert_close(actor.get_daily_cost(ledger, "2000-01-01"), 0.0)

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

pub fn record_usage_on_non_persistent_ledger_test() {
  let assert Ok(ledger) = actor.start()

  actor.record_llm_usage(ledger, "user_1", "openai", "gpt-4o", 10, 5, 0.001)
  actor.record_tool_usage(ledger, "user_1", "calc", False)

  list.length(actor.get_usage(ledger, "user_1"))
  |> should.equal(2)

  // The event day depends on the wall clock, so derive it from the event.
  case actor.get_usage(ledger, "user_1") {
    [LLMUsage(cost_usd: cost_usd, timestamp: timestamp, ..), ToolUsage(..)] -> {
      assert_close(cost_usd, 0.001)

      let event_day = pricing.day_key(timestamp, "UTC")
      assert_close(actor.get_daily_cost_for(ledger, event_day, "user_1"), 0.001)
    }
    _ -> should.fail()
  }

  actor.stop(ledger)
  process.sleep(100)
}

// ============================================================================
// Persistence
// ============================================================================

pub fn persistence_survives_restart_test() {
  let dir = temp_dir()

  let assert Ok(ledger) =
    actor.start_persistent_with_clock(dir, fn() { now_ms })

  actor.record_llm_usage(ledger, "user_1", "openai", "gpt-4o", 100, 50, 0.01)
  actor.record_tool_usage(ledger, "user_1", "shell", True)
  actor.record_llm_usage(ledger, "user_2", "anthropic", "claude", 10, 5, 0.02)

  file_exists_now(dir <> "/" <> day <> ".jsonl")
  |> should.be_true

  actor.stop(ledger)
  process.sleep(100)

  // Restart from the same directory: events are rebuilt from the JSONL file.
  let assert Ok(restarted) =
    actor.start_persistent_with_clock(dir, fn() { now_ms })

  list.length(actor.get_all_usage(restarted))
  |> should.equal(3)

  list.length(actor.get_usage(restarted, "user_1"))
  |> should.equal(2)

  assert_close(actor.get_daily_cost(restarted, day), 0.03)
  assert_close(actor.get_daily_cost_for(restarted, day, "user_1"), 0.01)

  case actor.get_usage(restarted, "user_2") {
    [LLMUsage("user_2", "anthropic", "claude", 10, 0, 5, cost, timestamp, _)] -> {
      assert_close(cost, 0.02)
      timestamp
      |> should.equal(now_ms)
    }
    _ -> should.fail()
  }

  actor.stop(restarted)
  process.sleep(100)
  cleanup(dir)
}

// ============================================================================
// Rotation
// ============================================================================

pub fn rotation_deletes_old_files_and_keeps_recent_test() {
  let dir = temp_dir()
  let assert Ok(_) = ensure_dir(dir)

  // Older than the 30 day window.
  let assert Ok(_) = write_file(dir <> "/2024-05-01.jsonl", "")
  // Exactly 30 days old: kept.
  let assert Ok(_) = write_file(dir <> "/2024-05-16.jsonl", "")
  // Recent.
  let assert Ok(_) = write_file(dir <> "/2024-06-14.jsonl", "")
  // Not a trail file: never rotated.
  let assert Ok(_) = write_file(dir <> "/notes.txt", "keep me")

  let assert Ok(ledger) =
    actor.start_persistent_with_clock(dir, fn() { now_ms })

  file_exists_now(dir <> "/2024-05-01.jsonl")
  |> should.be_false
  file_exists_now(dir <> "/2024-05-16.jsonl")
  |> should.be_true
  file_exists_now(dir <> "/2024-06-14.jsonl")
  |> should.be_true
  file_exists_now(dir <> "/notes.txt")
  |> should.be_true

  // Explicit rotation removes stale files created after start.
  let assert Ok(_) = write_file(dir <> "/2024-01-01.jsonl", "")
  let assert Ok(_) = write_file(dir <> "/2024-06-15.jsonl", "")

  actor.rotate_old_files(ledger, now_ms)

  file_exists_now(dir <> "/2024-01-01.jsonl")
  |> should.be_false
  file_exists_now(dir <> "/2024-06-15.jsonl")
  |> should.be_true

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

pub fn rotation_uses_utc_day_key_test() {
  // 2024-06-15T23:30:00Z
  let late_ms = 1_718_494_200_000
  pricing.day_key(late_ms, "UTC")
  |> should.equal("2024-06-15")

  let cutoff_ms = late_ms - { 30 * 86_400_000 }
  pricing.day_key(cutoff_ms, "UTC")
  |> should.equal("2024-05-16")
}

pub fn spend_today_returns_day_and_total_test() {
  let dir = temp_dir()
  cleanup(dir)
  let assert Ok(ledger) =
    actor.start_persistent_with_clock_and_day_key(
      dir,
      fn() { now_ms },
      fn(timestamp) { pricing.day_key(timestamp, "UTC") },
    )

  actor.record_llm_usage(ledger, "user_1", "openai", "gpt-4o", 100, 50, 0.25)

  let assert Ok(#(current_day, total)) = actor.try_spend_today(ledger, now_ms)
  current_day |> should.equal(day)
  assert_close(total, 0.25)

  let assert Ok(#(next_day, next_total)) =
    actor.try_spend_today(ledger, now_ms + 86_400_000)
  next_day |> should.equal("2024-06-16")
  assert_close(next_total, 0.0)

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

pub fn concurrent_admissions_respect_the_cap_test() {
  let assert Ok(ledger) = actor.start()

  actor.admit_llm_call(ledger, "call-a", 1.0, 0.6)
  |> should.be_ok
  actor.admit_llm_call(ledger, "call-b", 1.0, 0.6)
  |> should.be_error

  // Releasing an unrecorded reservation restores the credit.
  actor.admit_llm_call(ledger, "call-c", 1.0, 0.4)
  |> should.be_ok
  actor.admit_llm_call(ledger, "call-d", 1.0, 0.2)
  |> should.be_error
  actor.release_reservation(ledger, "call-c")
  actor.admit_llm_call(ledger, "call-d", 1.0, 0.2)
  |> should.be_ok

  actor.stop(ledger)
  process.sleep(100)
}

pub fn duplicate_call_id_records_once_test() {
  let assert Ok(ledger) = actor.start()

  let _ =
    actor.try_record_llm_usage_with_call_id(
      ledger,
      "user_1",
      "openai",
      "gpt-4o",
      10,
      5,
      0.01,
      "call-once",
    )
  actor.try_record_llm_usage_with_call_id(
    ledger,
    "user_1",
    "openai",
    "gpt-4o",
    10,
    5,
    0.01,
    "call-once",
  )
  |> should.be_ok

  list.length(actor.get_all_usage(ledger)) |> should.equal(1)

  actor.stop(ledger)
  process.sleep(100)
}

pub fn usage_retry_is_idempotent_test() {
  let assert Ok(ledger) = actor.start()

  let assert Ok(Nil) =
    actor.try_record_llm_usage_with_call_id(
      ledger,
      "user_1",
      "openai",
      "gpt-4o",
      100,
      50,
      0.01,
      "call-retry-1",
    )
  let assert Ok(Nil) =
    actor.try_record_llm_usage_with_call_id(
      ledger,
      "user_1",
      "openai",
      "gpt-4o",
      100,
      50,
      0.01,
      "call-retry-1",
    )

  list.length(actor.get_usage(ledger, "user_1")) |> should.equal(1)
  case actor.get_usage(ledger, "user_1") {
    [LLMUsage(timestamp: timestamp, ..)] ->
      assert_close(
        actor.get_daily_cost(ledger, pricing.day_key(timestamp, "UTC")),
        0.01,
      )
    _ -> should.fail()
  }

  actor.stop(ledger)
  process.sleep(100)
}

pub fn open_reservations_count_across_day_boundary_test() {
  let dir = temp_dir()
  let assert Ok(_) = ensure_dir(dir)
  // 2024-06-15T23:59:30Z and 2024-06-16T00:00:10Z.
  let before_midnight = 1_718_495_970_000
  let after_midnight = 1_718_496_010_000
  mock_clock_set(before_midnight)
  let read_clock = fn() { mock_clock_now() }

  let assert Ok(ledger) =
    actor.start_persistent_with_clock_and_day_key(
      dir,
      read_clock,
      fn(timestamp) { pricing.day_key(timestamp, "UTC") },
    )

  actor.admit_llm_call(ledger, "old-reservation", 2.0, 1.0)
  |> should.be_ok

  mock_clock_set(after_midnight)
  actor.record_llm_usage(ledger, "user_1", "openai", "gpt-4o", 10, 5, 1.0)

  // The old reservation is still open and may settle today, so it counts.
  actor.admit_llm_call(ledger, "new-reservation", 2.0, 1.0)
  |> should.be_error

  actor.release_reservation(ledger, "old-reservation")
  actor.admit_llm_call(ledger, "new-reservation", 2.0, 1.0)
  |> should.be_ok

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

pub fn settled_reservation_frees_admission_after_day_boundary_test() {
  let dir = temp_dir()
  let assert Ok(_) = ensure_dir(dir)
  let before_midnight = 1_718_495_970_000
  let after_midnight = 1_718_496_010_000
  mock_clock_set(before_midnight)
  let read_clock = fn() { mock_clock_now() }

  let assert Ok(ledger) =
    actor.start_persistent_with_clock_and_day_key(
      dir,
      read_clock,
      fn(timestamp) { pricing.day_key(timestamp, "UTC") },
    )

  actor.admit_llm_call(ledger, "old-reservation", 2.0, 1.0)
  |> should.be_ok
  mock_clock_set(after_midnight)

  // Settling the old reservation at half its estimate leaves room for one
  // more estimate of 1.0 under the 2.0 cap.
  actor.try_record_llm_usage_with_call_id(
    ledger,
    "user_1",
    "openai",
    "gpt-4o",
    10,
    5,
    0.5,
    "old-reservation",
  )
  |> should.be_ok
  let day = pricing.day_key(after_midnight, "UTC")
  actor.get_daily_cost(ledger, day) |> should.equal(0.5)
  actor.try_get_open_reservations_total(ledger) |> should.equal(Ok(0.0))
  actor.admit_llm_call(ledger, "new-reservation", 2.0, 1.0)
  |> should.be_ok

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

pub fn open_reservation_total_excludes_expired_test() {
  let dir = temp_dir()
  let assert Ok(_) = ensure_dir(dir)
  let start = 1_718_495_970_000
  mock_clock_set(start)
  let assert Ok(ledger) =
    actor.start_persistent_with_clock(dir, fn() { mock_clock_now() })

  actor.admit_llm_call(ledger, "expiring", 10.0, 1.0) |> should.be_ok
  mock_clock_set(start + 600_001)

  actor.try_get_open_reservations_total(ledger)
  |> should.equal(Ok(0.0))

  actor.stop(ledger)
  process.sleep(100)
  cleanup(dir)
}

/// A ledger that does not answer is what `record_llm_usage` hides: it
/// returns Nil and the spend never reaches the trail. Whoever must not lose
/// the spend has `try_record_llm_usage`, which says so and lets the caller
/// retry. A test setup that needs the spend reads it back.
pub fn a_lost_record_is_silent_and_the_fallible_one_says_so_test() {
  let assert Ok(ledger) = actor.start()
  actor.stop(ledger)

  actor.record_llm_usage(ledger, "user_1", "mock", "mock-model", 10, 10, 0.5)
  |> should.equal(Nil)

  actor.try_record_llm_usage(
    ledger,
    "user_1",
    "mock",
    "mock-model",
    10,
    10,
    0.5,
  )
  |> should.equal(Error("ledger unavailable"))
}

pub fn open_reservation_total_reports_unavailable_test() {
  let assert Ok(ledger) = actor.start()
  actor.stop(ledger)

  actor.try_get_open_reservations_total(ledger)
  |> should.equal(Error(Nil))
}

@external(erlang, "supernova_mock_ffi", "clock_set")
fn mock_clock_set(timestamp: Int) -> Nil

@external(erlang, "supernova_mock_ffi", "clock_now")
fn mock_clock_now() -> Int

// PRD-T, T-01: the cached tokens go in the trail.

pub fn cached_tokens_are_kept_in_the_trail_test() {
  let assert Ok(ledger) = actor.start()
  actor.try_record_llm_call(
    ledger,
    "user_1",
    "gemini",
    "gemini-3.8-flash",
    7000,
    6000,
    65,
    0.0014,
    "call-cache",
  )
  |> should.be_ok
  let assert [event] = actor.get_all_usage(ledger)
  let assert types.LLMUsage(cached_tokens: cached, prompt_tokens: prompt, ..) =
    event
  cached |> should.equal(6000)
  prompt |> should.equal(7000)
  actor.stop(ledger)
}

pub fn cached_tokens_round_trip_through_json_test() {
  let event =
    types.LLMUsage(
      principal_id: "p",
      provider: "gemini",
      model: "m",
      prompt_tokens: 7000,
      cached_tokens: 6000,
      completion_tokens: 65,
      cost_usd: 0.0014,
      timestamp: 1,
      call_id: "c",
    )
  let line = pure.event_to_json(event)
  line |> string.contains("\"cached_tokens\":6000") |> should.be_true
  pure.event_from_json(line) |> should.equal(Ok(event))
}

pub fn an_old_line_has_no_cached_tokens_test() {
  let assert Ok(types.LLMUsage(cached_tokens: cached, ..)) =
    pure.event_from_json(
      "{\"type\":\"llm\",\"principal_id\":\"p\",\"provider\":\"g\","
      <> "\"model\":\"m\",\"prompt_tokens\":10,\"completion_tokens\":5,"
      <> "\"cost_usd\":0.1,\"timestamp\":1,\"call_id\":\"c\"}",
    )
  cached |> should.equal(0)
}
