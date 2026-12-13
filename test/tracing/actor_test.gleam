import gleam/dynamic
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import gleeunit/should
import supernova/tracing/actor as tracing_actor
import supernova/tracing/types as tracing_types

pub fn main() {
  gleeunit.main()
}

/// No collector in tests: the exporter is a stand-in, so nothing opens a
/// socket.
fn tracer_config() -> tracing_types.TracerConfig {
  tracing_types.TracerConfig(
    service_name: "supernova-test",
    otlp_endpoint: "",
    sampling_rate: 1.0,
    exporter: fn(_url, _body) { Nil },
  )
}

fn exporting_config(
  endpoint: String,
  subject: process.Subject(#(String, String)),
) -> tracing_types.TracerConfig {
  tracing_types.TracerConfig(
    service_name: "supernova-test",
    otlp_endpoint: endpoint,
    sampling_rate: 1.0,
    exporter: fn(url, body) { process.send(subject, #(url, body)) },
  )
}

pub fn start_span_event_attributes_end_and_flush_test() {
  let assert Ok(tracer) = tracing_actor.start(tracer_config())

  let assert Ok(root_span) =
    tracing_actor.start_span(
      tracer,
      "root",
      tracing_types.SpanKindInternal,
      None,
    )

  let assert Ok(child_span) =
    tracing_actor.start_span(
      tracer,
      "child",
      tracing_types.SpanKindClient,
      Some(root_span.span_context),
    )

  tracing_actor.add_span_event(
    tracer,
    child_span.span_context.span_id,
    "request_sent",
    [#("method", "POST")],
  )
  tracing_actor.set_span_attributes(tracer, child_span.span_context.span_id, [
    #("http.status_code", "200"),
  ])
  tracing_actor.end_span(
    tracer,
    child_span.span_context.span_id,
    tracing_types.SpanStatusOk,
  )
  tracing_actor.end_span(
    tracer,
    root_span.span_context.span_id,
    tracing_types.SpanStatusError("timeout"),
  )
  tracing_actor.force_flush(tracer) |> should.equal(Nil)
  tracing_actor.shutdown(tracer) |> should.equal(Nil)
}

pub fn operations_on_unknown_span_do_not_crash_test() {
  let assert Ok(tracer) = tracing_actor.start(tracer_config())
  tracing_actor.add_span_event(tracer, "missing", "ignored", [])
  tracing_actor.set_span_attributes(tracer, "missing", [#("k", "v")])
  tracing_actor.end_span(tracer, "missing", tracing_types.SpanStatusUnset)
  tracing_actor.shutdown(tracer) |> should.equal(Nil)
}

// A span that ends goes to the collector right away: waiting for a batch
// loses the span when the container restarts.
pub fn ending_a_span_exports_it_test() {
  let subject = process.new_subject()
  let assert Ok(tracer) =
    tracing_actor.start(exporting_config("http://collector:4318", subject))

  let assert Ok(span) =
    tracing_actor.start_span(
      tracer,
      "llm.chat",
      tracing_types.SpanKindClient,
      None,
    )
  tracing_actor.end_span(
    tracer,
    span.span_context.span_id,
    tracing_types.SpanStatusOk,
  )

  let assert Ok(#(url, body)) = process.receive(subject, within: 5000)
  url |> should.equal("http://collector:4318/v1/traces")
  body
  |> string.contains(span.span_context.span_id)
  |> should.be_true()
  tracing_actor.shutdown(tracer)
}

// The copy that lives in `active_spans` has no end time and no status: what
// leaves must be the ended span, not that copy.
pub fn the_exported_span_is_the_ended_one_test() {
  let subject = process.new_subject()
  let assert Ok(tracer) =
    tracing_actor.start(exporting_config("http://collector:4318", subject))

  let assert Ok(span) =
    tracing_actor.start_span(
      tracer,
      "tool.execute",
      tracing_types.SpanKindInternal,
      None,
    )
  tracing_actor.end_span(
    tracer,
    span.span_context.span_id,
    tracing_types.SpanStatusError("boom"),
  )

  let assert Ok(#(_url, body)) = process.receive(subject, within: 5000)
  let path = [
    dynamic.string("resourceSpans"),
    dynamic.int(0),
    dynamic.string("scopeSpans"),
    dynamic.int(0),
    dynamic.string("spans"),
    dynamic.int(0),
  ]
  let assert Ok(end_nano) =
    json.parse(
      from: body,
      using: decode.at(
        list.append(path, [dynamic.string("endTimeUnixNano")]),
        decode.string,
      ),
    )
  end_nano |> should.not_equal("0")
  let assert Ok(code) =
    json.parse(
      from: body,
      using: decode.at(
        list.append(path, [dynamic.string("status"), dynamic.string("code")]),
        decode.int,
      ),
    )
  code |> should.equal(2)
  let assert Ok(message) =
    json.parse(
      from: body,
      using: decode.at(
        list.append(path, [dynamic.string("status"), dynamic.string("message")]),
        decode.string,
      ),
    )
  message |> should.equal("boom")
  tracing_actor.shutdown(tracer)
}

// No endpoint, no connection: the span stays on stdout.
pub fn without_a_collector_nothing_leaves_test() {
  let subject = process.new_subject()
  let assert Ok(tracer) = tracing_actor.start(exporting_config("", subject))

  let assert Ok(span) =
    tracing_actor.start_span(
      tracer,
      "llm.chat",
      tracing_types.SpanKindClient,
      None,
    )
  tracing_actor.end_span(
    tracer,
    span.span_context.span_id,
    tracing_types.SpanStatusOk,
  )
  // force_flush is a barrier: the actor has handled the end by the time it
  // answers.
  tracing_actor.force_flush(tracer) |> should.equal(Nil)
  process.receive(subject, within: 0) |> should.be_error()
  tracing_actor.shutdown(tracer)
}
