//// The effects of the Best-of-3 (docs/rfc/RFC-best-of-3.md, 5): the three
//// generations of one turn, each in its own short process, and the wait that
//// ends at the turn's deadline.
////
//// The call itself — admission, ledger, span, retries — arrives as
//// `generate`, so this module never talks to a provider and a test never needs
//// a network.

import gleam/erlang/process
import gleam/int
import gleam/list
import supernova/best_of/types
import supernova/llm/provider

/// What one generation did, as a candidate that survived: the text as the
/// provider wrote it, and the response the executor needs to carry on.
pub fn generate_in_parallel(
  count: Int,
  deadline_ms: Int,
  now: fn() -> Int,
  generate: fn(Int) -> Result(provider.ChatResponse, provider.LLMError),
) -> Result(List(#(types.Candidate, provider.ChatResponse)), types.Failure) {
  let replies = process.new_subject()
  let indexes = indexes(count)
  let workers =
    indexes
    |> list.map(fn(index) {
      #(
        index,
        process.spawn_unlinked(fn() {
          process.send(replies, #(index, generate(index)))
        }),
      )
    })
  // One deadline for the turn, not one per wait: three slow generations do not
  // add up to three times the patience.
  let deadline = now() + deadline_ms
  let #(survivors, failures) = collect(replies, workers, [], [], deadline, now)
  case survivors {
    [] -> Error(types.NoCandidate(failures))
    _ -> Ok(survivors)
  }
}

/// Wait for whoever answers within `deadline_ms`, leaving out the ones that
/// fail or arrive late. The workers still running at the deadline are killed:
/// a slow provider never leaves a process behind.
fn collect(
  replies: process.Subject(
    #(Int, Result(provider.ChatResponse, provider.LLMError)),
  ),
  pending: List(#(Int, process.Pid)),
  survivors: List(#(types.Candidate, provider.ChatResponse)),
  failures: List(String),
  deadline: Int,
  now: fn() -> Int,
) -> #(List(#(types.Candidate, provider.ChatResponse)), List(String)) {
  case pending {
    [] -> #(list.reverse(survivors), list.reverse(failures))
    _ ->
      case process.receive(replies, left(deadline, now)) {
        Error(Nil) -> {
          list.each(pending, fn(worker) { process.kill(worker.1) })
          #(list.reverse(survivors), list.reverse(failures))
        }
        Ok(#(index, result)) -> {
          let pending = list.filter(pending, fn(worker) { worker.0 != index })
          case result {
            Ok(response) ->
              collect(
                replies,
                pending,
                [#(candidate(index, response), response), ..survivors],
                failures,
                deadline,
                now,
              )
            Error(error) ->
              collect(
                replies,
                pending,
                survivors,
                [int.to_string(index) <> ": " <> error_name(error), ..failures],
                deadline,
                now,
              )
          }
        }
      }
  }
}

/// How long is left until `deadline`, never negative: a spent deadline means
/// the waiting is over, not that it waits forever.
fn left(deadline: Int, now: fn() -> Int) -> Int {
  case deadline - now() {
    remaining if remaining > 0 -> remaining
    _ -> 0
  }
}

fn candidate(index: Int, response: provider.ChatResponse) -> types.Candidate {
  types.Candidate(index: index, text: response.content)
}

fn error_name(error: provider.LLMError) -> String {
  case error {
    provider.APIError(status, message) ->
      "HTTP " <> int.to_string(status) <> ": " <> message
    provider.NetworkError(reason) -> "rede: " <> reason
    provider.ConfigError(reason) -> "configuração: " <> reason
    provider.ProviderNotFound(name) -> "provedor desconhecido: " <> name
    provider.NotImplemented(reason) -> "não implementado: " <> reason
    provider.CircuitOpen(name) -> "circuito aberto: " <> name
  }
}

/// 0, 1, 2 — the order the generations are asked in, and the order that
/// settles an exact tie.
fn indexes(count: Int) -> List(Int) {
  indexes_until(0, count, [])
}

fn indexes_until(index: Int, count: Int, acc: List(Int)) -> List(Int) {
  case index >= count {
    True -> list.reverse(acc)
    False -> indexes_until(index + 1, count, [index, ..acc])
  }
}
