//// Warming the vector index after a turn (PENDENCIAS, 3.1).
////
//// `lembrar` embeds what the index lacks when it is called, inside its own
//// timeout. After a busy week that means embedding a week of excerpts in the
//// call the person is waiting for, and the first question of the day got
//// close to 15 s. Here the same work happens between turns, in the
//// background, at most once per interval.

import gleam/erlang/process
import gleam/list
import gleam/option

import supernova/infra/safe_io
import supernova/memory/decision
import supernova/memory/metrics
import supernova/memory/recall
import supernova/memory/runtime

/// How long between two warms. Long enough to be cheap, short enough that a
/// conversation hours old is already indexed when the person asks.
pub const interval_ms = 300_000

pub type WarmResult {
  /// Nothing new in the conversations: no call, no cost.
  NothingMissing
  /// The day's cap refused the embeddings. Fail closed: the index stays as it
  /// was, and `lembrar` will try again when the cap allows.
  Refused
  Warmed(
    /// Excerpts that got a vector now.
    embedded: Int,
    /// Embedding tokens billed for them.
    tokens: Int,
    /// Batches the provider refused; those excerpts stay missing.
    failures: Int,
  )
}

/// Embeds the excerpts the index does not have yet.
///
/// ## Arguments
/// - `settings`: the memory settings published at boot
/// - `data_dir`, `principal`: whose conversations
/// - `offset`: the person's timezone, for the dates in the excerpt
pub fn warm(
  settings: runtime.Settings,
  data_dir: String,
  principal: String,
  offset: Int,
) -> Result(WarmResult, String) {
  case recall.said(data_dir, principal) {
    Error(reason) -> Error(reason)
    Ok([]) -> Ok(NothingMissing)
    Ok(messages) -> {
      let path = recall.index_path(data_dir, principal)
      let compact =
        list.map(recall.excerpts(messages), recall.compact_text(_, offset))
      let known = recall.read_index(path)
      let keyed = recall.keyed(settings.endpoint.embed_model, compact, known)
      let missing = recall.missing(keyed, known)
      case missing {
        [] -> Ok(NothingMissing)
        _ ->
          case settings.admit(principal, estimate(missing)) {
            Error(Nil) -> Ok(Refused)
            Ok(settle) -> {
              let #(fresh, tokens, failures) =
                recall.embed_missing(settings, path, missing)
              // The ledger hears about the tokens actually billed.
              settle(0, tokens)
              Ok(Warmed(
                embedded: list.length(fresh),
                tokens: tokens,
                failures: failures,
              ))
            }
          }
      }
    }
  }
}

/// Is it time to warm again? The stamp is taken before the work, so a turn
/// that arrives while another warm runs does not start a second one. A clock
/// that went backwards warms instead of locking the index.
pub fn should_warm(
  now_ms now_ms: Int,
  last_ms last_ms: Int,
  interval_ms interval_ms: Int,
) -> Bool {
  now_ms < last_ms || now_ms - last_ms >= interval_ms
}

/// Warms the index after a turn, in the background, and says whether it did.
///
/// Returns at once. Does nothing when the memory is off (`conversation.recall`
/// disabled, no settings published), or when the last warm was recent.
pub fn after_turn(
  principal: String,
  data_dir: String,
  offset: Int,
  now_ms now_ms: Int,
) -> Bool {
  case runtime.get() {
    option.None -> False
    option.Some(settings) ->
      case should_warm(now_ms, last_warm_at(), interval_ms) {
        False -> False
        True -> {
          stamp(now_ms)
          let _ =
            process.spawn_unlinked(fn() {
              run(settings, data_dir, principal, offset)
            })
          True
        }
      }
  }
}

fn run(
  settings: runtime.Settings,
  data_dir: String,
  principal: String,
  offset: Int,
) -> Nil {
  case warm(settings, data_dir, principal, offset) {
    Ok(result) -> {
      let #(outcome, embedded, tokens) = case result {
        NothingMissing -> #("nothing_missing", 0, 0)
        Refused -> #("refused", 0, 0)
        Warmed(embedded, tokens, _) -> #("warmed", embedded, tokens)
      }
      metrics.record_warm(outcome, embedded, tokens)
    }
    Error(reason) ->
      safe_io.println("warn: the memory index could not be warmed: " <> reason)
  }
}

/// What admitting the batches reserves: the whole text of the missing
/// excerpts, estimated. Generous on purpose — the ledger refuses on the high
/// side, never the low.
fn estimate(missing: List(#(Int, String, String))) -> Int {
  missing
  |> list.map(fn(item) { decision.estimate_tokens(item.2) })
  |> list.fold(0, fn(sum, tokens) { sum + tokens })
}

// --- the stamp --------------------------------------------------------------

const key = "supernova_memory_warm_at"

/// When the index was last warmed, in milliseconds since the epoch; 0 when it
/// never was.
pub fn last_warm_at() -> Int {
  case global_has(key) {
    True -> global_get(key)
    False -> 0
  }
}

/// Tests restore the process to a state without a stamp.
pub fn clear_stamp() -> Nil {
  global_erase(key)
}

fn stamp(now_ms: Int) -> Nil {
  global_put(key, now_ms)
}

@external(erlang, "supernova_global_ffi", "global_put")
fn global_put(key: String, value: a) -> Nil

@external(erlang, "supernova_global_ffi", "global_get")
fn global_get(key: String) -> a

@external(erlang, "supernova_global_ffi", "global_has")
fn global_has(key: String) -> Bool

@external(erlang, "supernova_global_ffi", "global_erase")
fn global_erase(key: String) -> Nil
