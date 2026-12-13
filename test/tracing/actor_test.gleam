import gleam/dynamic
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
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

// A collector that never answers: no RST, so the POST hangs until the
// timeout. The tracer must keep answering while that hangs — a turn that
// starts a span cannot wait for a dead collector.
pub fn a_stuck_collector_does_not_hold_the_tracer_test() {
  let export_started = process.new_subject()
  let config =
    tracing_types.TracerConfig(
      service_name: "supernova-test",
      otlp_endpoint: "http://collector:4318",
      sampling_rate: 1.0,
      exporter: fn(_url, _body) {
        process.send(export_started, Nil)
        // Nobody answers this subject: the export sits there, like a POST to
        // a collector that stopped answering.
        let _ = process.receive(process.new_subject(), 3000)
        Nil
      },
    )
  let assert Ok(tracer) = tracing_actor.start(config)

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

  // The export is under way and has not returned.
  let assert Ok(Nil) = process.receive(export_started, within: 5000)

  let reply = process.new_subject()
  actor.send(tracer, tracing_types.ForceFlush(reply_to: reply))
  process.receive(reply, within: 500) |> should.equal(Ok(Nil))
  tracing_actor.shutdown(tracer)
}

// An exporter that blows up cannot take the tracer with it: the turn that
// produced the span already went through.
pub fn a_crashing_collector_does_not_take_the_tracer_down_test() {
  let config =
    tracing_types.TracerConfig(
      service_name: "supernova-test",
      otlp_endpoint: "http://collector:4318",
      sampling_rate: 1.0,
      exporter: fn(_url, _body) { panic as "collector on fire" },
    )
  let assert Ok(tracer) = tracing_actor.start(config)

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

  let reply = process.new_subject()
  actor.send(tracer, tracing_types.ForceFlush(reply_to: reply))
  process.receive(reply, within: 500) |> should.equal(Ok(Nil))
  tracing_actor.shutdown(tracer)
}
