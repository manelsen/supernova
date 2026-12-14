//// The shell of the decision port (docs/rfc/RFC-best-of-3.md, 3): it holds
//// the transport and the deadline, and nothing else.
////
//// Every call takes the transport, so tests never touch the network, and a
//// timeout of its own: the call runs in a separate process and is killed when
//// the time is up.

import gleam/erlang/process
import gleam/hackney
import gleam/http
import gleam/http/request
import gleam/list
import gleam/result
import gleam/string
import supernova/decision/pure
import supernova/decision/types

/// Ask closed questions about `input`.
pub fn decide(
  transport: types.Transport,
  endpoint: types.Endpoint,
  input: String,
  questions: List(types.Question),
  timeout_ms: Int,
) -> Result(types.Answers, types.DecisionError) {
  let body =
    pure.decision_body(
      endpoint.provider,
      endpoint.decision_model,
      input,
      questions,
    )
  use #(status, text) <- result.try(post(
    transport,
    pure.decisions_url(endpoint.provider),
    pure.headers(endpoint),
    body,
    timeout_ms,
  ))
  case status {
    200 -> pure.parse_answers(text)
    _ -> Error(pure.http_error(status, text))
  }
}

/// The vectors of `texts`, in order, and the tokens billed (estimated where
/// the provider does not say).
pub fn embed_many(
  transport: types.Transport,
  endpoint: types.Endpoint,
  texts: List(String),
  task: types.EmbedTask,
  timeout_ms: Int,
) -> Result(#(List(List(Float)), Int), types.DecisionError) {
  case endpoint.provider {
    types.Perplexity ->
      texts
      |> list.sized_chunk(types.embed_batch)
      |> list.try_map(embed_perplexity(transport, endpoint, _, task, timeout_ms))
      |> result.map(fn(batches) {
        #(
          list.flat_map(batches, fn(b) { b.0 }),
          list.fold(batches, 0, fn(sum, b) { sum + b.1 }),
        )
      })
    types.Gemini ->
      texts
      |> list.try_map(embed_gemini(transport, endpoint, _, task, timeout_ms))
      |> result.map(fn(vectors) {
        #(
          vectors,
          list.fold(texts, 0, fn(s, t) { s + pure.estimate_tokens(t) }),
        )
      })
  }
}

/// The vector of one text.
pub fn embed(
  transport: types.Transport,
  endpoint: types.Endpoint,
  text: String,
  task: types.EmbedTask,
  timeout_ms: Int,
) -> Result(List(Float), types.DecisionError) {
  use #(vectors, _) <- result.try(embed_many(
    transport,
    endpoint,
    [text],
    task,
    timeout_ms,
  ))
  case vectors {
    [vector] -> Ok(vector)
    _ -> Error(types.BadResponse("expected one vector"))
  }
}

fn embed_perplexity(
  transport: types.Transport,
  endpoint: types.Endpoint,
  texts: List(String),
  task: types.EmbedTask,
  timeout_ms: Int,
) -> Result(#(List(List(Float)), Int), types.DecisionError) {
  let body = pure.perplexity_embed_body(endpoint.embed_model, texts, task)
  use #(status, text) <- result.try(post(
    transport,
    pure.embed_url(types.Perplexity),
    pure.headers(endpoint),
    body,
    timeout_ms,
  ))
  case status {
    200 -> pure.parse_perplexity_embeddings(text)
    _ -> Error(pure.http_error(status, text))
  }
}

fn embed_gemini(
  transport: types.Transport,
  endpoint: types.Endpoint,
  text: String,
  task: types.EmbedTask,
  timeout_ms: Int,
) -> Result(List(Float), types.DecisionError) {
  let body = pure.gemini_embed_body(text, task)
  use #(status, response) <- result.try(post(
    transport,
    pure.embed_url(types.Gemini),
    pure.headers(endpoint),
    body,
    timeout_ms,
  ))
  case status {
    200 -> pure.parse_gemini_vector(response)
    _ -> Error(pure.http_error(status, response))
  }
}

/// The real transport.
pub fn hackney_transport() -> types.Transport {
  fn(url: String, headers: List(#(String, String)), body: String) {
    use req <- result.try(
      request.to(url) |> result.replace_error("invalid url: " <> url),
    )
    let req =
      req
      |> request.set_method(http.Post)
      |> request.set_body(body)
    let req =
      list.fold(headers, req, fn(r, header) {
        request.set_header(r, header.0, header.1)
      })
    hackney.send(req)
    |> result.map(fn(response) { #(response.status, response.body) })
    |> result.map_error(fn(error) { string.inspect(error) })
  }
}

fn post(
  transport: types.Transport,
  url: String,
  headers: List(#(String, String)),
  body: String,
  timeout_ms: Int,
) -> Result(#(Int, String), types.DecisionError) {
  case within(timeout_ms, fn() { transport(url, headers, body) }) {
    Error(Nil) -> Error(types.TimedOut)
    Ok(Error(reason)) -> Error(types.Unreachable(reason))
    Ok(Ok(answer)) -> Ok(answer)
  }
}

/// Run `work` in its own process and wait at most `timeout_ms`; a late
/// worker is killed, so a slow API never piles up processes.
pub fn within(timeout_ms: Int, work: fn() -> a) -> Result(a, Nil) {
  let reply = process.new_subject()
  let worker = process.spawn_unlinked(fn() { process.send(reply, work()) })
  case process.receive(reply, timeout_ms) {
    Ok(value) -> Ok(value)
    Error(Nil) -> {
      process.kill(worker)
      Error(Nil)
    }
  }
}
