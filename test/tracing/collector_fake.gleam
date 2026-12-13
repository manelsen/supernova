//// A local stand-in for an OTLP collector, for the transport tests.
////
//// It answers `POST /v1/traces` with the status the test queued and sends the
//// request body to the subject the test passed, so the test reads what would
//// have reached the collector. The queue lives in an actor: only the process
//// that owns a `Subject` may receive on it, and mist's handler is not the
//// test.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response, new, set_body, set_header}
import gleam/int
import gleam/list
import gleam/otp/actor
import gleam/result
import mist.{type Connection, type ResponseData}

pub type Fake {
  Fake(url: String, collector: Subject(Message))
}

pub type Message {
  /// Answer the next request with `status`, sending its body to `received`.
  Answering(status: Int, received: Subject(String))
  /// What the handler asks for: the status to answer and where to put the
  /// body.
  Next(reply_to: Subject(#(Int, Subject(String))))
}

type State {
  State(queue: List(#(Int, Subject(String))))
}

/// Starts the fake on a free port. Without a queued answer it replies 200.
pub fn start() -> Fake {
  let assert Ok(started) =
    actor.new(State(queue: [])) |> actor.on_message(handle) |> actor.start
  let urls = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request) { serve(started.data, request) })
    |> mist.bind("127.0.0.1")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) {
      process.send(urls, "http://127.0.0.1:" <> int.to_string(port))
    })
    |> mist.start
  let assert Ok(url) = process.receive(urls, within: 2000)
  Fake(url: url, collector: started.data)
}

/// Answer the next request with `status`, sending its body to `received`.
pub fn answer(fake: Fake, status: Int, received: Subject(String)) -> Nil {
  process.send(fake.collector, Answering(status: status, received: received))
}

fn handle(state: State, message: Message) -> actor.Next(State, Message) {
  case message {
    Answering(status: status, received: received) ->
      actor.continue(
        State(queue: list.append(state.queue, [#(status, received)])),
      )
    Next(reply_to) -> {
      let #(status, received, rest) = case state.queue {
        [#(status, received), ..rest] -> #(status, received, rest)
        [] -> #(200, process.new_subject(), [])
      }
      actor.send(reply_to, #(status, received))
      actor.continue(State(queue: rest))
    }
  }
}

fn serve(
  collector: Subject(Message),
  request: Request(Connection),
) -> Response(ResponseData) {
  let body =
    mist.read_body(request, 1_000_000)
    |> result.map(fn(read) {
      bit_array.to_string(read.body) |> result.unwrap("")
    })
    |> result.unwrap("")
  let #(status, received) =
    process.call(collector, 5000, fn(reply_to) { Next(reply_to) })
  process.send(received, body)
  new(status)
  |> set_header("content-type", "application/json")
  |> set_body(mist.Bytes(bytes_tree.from_string("{}")))
}
