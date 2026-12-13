//// The OTLP/HTTP payload: what a collector reads out of a span Supernova
//// ended, and when nothing is sent at all.
////
//// The payload is decoded back into typed records, the way a collector would
//// read it, so a wrong field name or a number sent as a string shows up here.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleeunit
import gleeunit/should
import supernova/tracing/exporter
import supernova/tracing/otlp
import supernova/tracing/types
import tracing/collector_fake

pub fn main() {
  gleeunit.main()
}

pub type Exported {
  Exported(service: String, scope: String, spans: List(ExportedSpan))
}

pub type ExportedSpan {
  ExportedSpan(
    trace_id: String,
    span_id: String,
    parent_span_id: Option(String),
    name: String,
    kind: Int,
    start_nano: String,
    end_nano: String,
    attributes: List(#(String, String)),
    events: List(ExportedEvent),
    status_code: Int,
    status_message: Option(String),
  )
}

pub type ExportedEvent {
  ExportedEvent(
    name: String,
    time_nano: String,
    attributes: List(#(String, String)),
  )
}

fn span(
  name: String,
  kind: types.SpanKind,
  status: types.SpanStatus,
  parent: Option(String),
) -> types.Span {
  types.Span(
    name: name,
    span_context: types.SpanContext(
      trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
      span_id: "00f067aa0ba902b7",
      trace_flags: 1,
      trace_state: "",
    ),
    kind: kind,
    start_time_ms: 1_700_000_000_000,
    end_time_ms: 1_700_000_000_123,
    attributes: [#("http.request.method", "POST"), #("model", "deepseek")],
    events: [
      types.SpanEvent(
        name: "request_sent",
        timestamp_ms: 1_700_000_000_050,
        attributes: [#("attempt", "1")],
      ),
    ],
    status: status,
    parent_span_id: parent,
  )
}

fn simple_span() -> types.Span {
  span("llm.chat", types.SpanKindClient, types.SpanStatusOk, None)
}

fn body_of(spans: List(types.Span)) -> String {
  otlp.encode("supernova", spans)
}

// --- reading it back --------------------------------------------------------

fn attribute() -> decode.Decoder(#(String, String)) {
  use key <- decode.field("key", decode.string)
  use value <- decode.field("value", decode.at(["stringValue"], decode.string))
  decode.success(#(key, value))
}

fn event() -> decode.Decoder(ExportedEvent) {
  use name <- decode.field("name", decode.string)
  use time_nano <- decode.field("timeUnixNano", decode.string)
  use attributes <- decode.field("attributes", decode.list(attribute()))
  decode.success(ExportedEvent(name, time_nano, attributes))
}

fn status() -> decode.Decoder(#(Int, Option(String))) {
  use code <- decode.field("code", decode.int)
  use message <- decode.optional_field(
    "message",
    None,
    decode.optional(decode.string),
  )
  decode.success(#(code, message))
}

fn exported_span() -> decode.Decoder(ExportedSpan) {
  use trace_id <- decode.field("traceId", decode.string)
  use span_id <- decode.field("spanId", decode.string)
  use parent_span_id <- decode.optional_field(
    "parentSpanId",
    None,
    decode.optional(decode.string),
  )
  use name <- decode.field("name", decode.string)
  use kind <- decode.field("kind", decode.int)
  use start_nano <- decode.field("startTimeUnixNano", decode.string)
  use end_nano <- decode.field("endTimeUnixNano", decode.string)
  use attributes <- decode.field("attributes", decode.list(attribute()))
  use events <- decode.field("events", decode.list(event()))
  use span_status <- decode.field("status", status())
  decode.success(ExportedSpan(
    trace_id: trace_id,
    span_id: span_id,
    parent_span_id: parent_span_id,
    name: name,
    kind: kind,
    start_nano: start_nano,
    end_nano: end_nano,
    attributes: attributes,
    events: events,
    status_code: span_status.0,
    status_message: span_status.1,
  ))
}

fn scope() -> decode.Decoder(#(String, List(ExportedSpan))) {
  use name <- decode.field(
    "scope",
    decode.field("name", decode.string, decode.success),
  )
  use spans <- decode.field("spans", decode.list(exported_span()))
  decode.success(#(name, spans))
}

fn exported_resource() -> decode.Decoder(Exported) {
  use attributes <- decode.field(
    "resource",
    decode.field("attributes", decode.list(attribute()), decode.success),
  )
  use scopes <- decode.field("scopeSpans", decode.list(scope()))
  let assert Ok(service) =
    list.find(attributes, fn(pair) { pair.0 == "service.name" })
  let assert [#(scope_name, spans)] = scopes
  decode.success(Exported(service: service.1, scope: scope_name, spans: spans))
}

fn exported(body: String) -> Exported {
  let decoded =
    json.parse(
      from: body,
      using: decode.field(
        "resourceSpans",
        decode.list(exported_resource()),
        decode.success,
      ),
    )
  let assert Ok([resource]) = decoded
  resource
}

// --- the payload ------------------------------------------------------------

// A collector needs to know who sent the span: the service goes on the
// resource, the ids and the name on the span.
pub fn encodes_the_service_and_the_span_test() {
  let assert Exported(service, scope, [span]) =
    exported(body_of([simple_span()]))

  service |> should.equal("supernova")
  scope |> should.equal("supernova")
  span.trace_id |> should.equal("4bf92f3577b34da6a3ce929d0e0e4736")
  span.span_id |> should.equal("00f067aa0ba902b7")
  span.name |> should.equal("llm.chat")
}

// OTLP JSON wants 64-bit integers as decimal strings, in nanoseconds. A span
// sent in milliseconds shows at the epoch's first day.
pub fn encodes_times_in_nanoseconds_test() {
  let assert Exported(_, _, [span]) = exported(body_of([simple_span()]))
  span.start_nano |> should.equal("1700000000000000000")
  span.end_nano |> should.equal("1700000000123000000")
}

// The kind is a number in OTLP, not a name: a client span sent as internal
// disappears from the latency charts.
pub fn encodes_every_kind_as_the_otlp_number_test() {
  let kinds = [
    #(types.SpanKindInternal, 1),
    #(types.SpanKindServer, 2),
    #(types.SpanKindClient, 3),
    #(types.SpanKindProducer, 4),
    #(types.SpanKindConsumer, 5),
  ]
  list.each(kinds, fn(pair) {
    let #(kind, expected) = pair
    let assert Exported(_, _, [span]) =
      exported(body_of([span("s", kind, types.SpanStatusUnset, None)]))
    span.kind |> should.equal(expected)
  })
}

pub fn encodes_every_status_test() {
  let assert Exported(_, _, [unset]) =
    exported(
      body_of([span("s", types.SpanKindInternal, types.SpanStatusUnset, None)]),
    )
  unset.status_code |> should.equal(0)
  unset.status_message |> should.equal(None)

  let assert Exported(_, _, [ok]) =
    exported(
      body_of([span("s", types.SpanKindInternal, types.SpanStatusOk, None)]),
    )
  ok.status_code |> should.equal(1)

  let assert Exported(_, _, [failed]) =
    exported(
      body_of([
        span(
          "s",
          types.SpanKindInternal,
          types.SpanStatusError("timeout"),
          None,
        ),
      ]),
    )
  failed.status_code |> should.equal(2)
  failed.status_message |> should.equal(Some("timeout"))
}

// A root span has no parent, and `parentSpanId: ""` would make the collector
// look for a span that never existed.
pub fn leaves_out_the_parent_without_one_test() {
  let assert Exported(_, _, [root]) = exported(body_of([simple_span()]))
  root.parent_span_id |> should.equal(None)

  let assert Exported(_, _, [child]) =
    exported(
      body_of([
        span(
          "s",
          types.SpanKindInternal,
          types.SpanStatusOk,
          Some("00f067aa0ba902b7"),
        ),
      ]),
    )
  child.parent_span_id |> should.equal(Some("00f067aa0ba902b7"))
}

// Attributes and events are what make a span useful after the fact.
pub fn carries_attributes_and_events_test() {
  let assert Exported(_, _, [span]) = exported(body_of([simple_span()]))

  span.attributes
  |> should.equal([#("http.request.method", "POST"), #("model", "deepseek")])

  let assert [event] = span.events
  event.name |> should.equal("request_sent")
  event.time_nano |> should.equal("1700000000050000000")
  event.attributes |> should.equal([#("attempt", "1")])
}

// --- when the export happens -----------------------------------------------

fn spy(subject: process.Subject(#(String, String))) -> types.Exporter {
  fn(url: String, body: String) { process.send(subject, #(url, body)) }
}

pub fn export_posts_to_the_traces_path_test() {
  let subject = process.new_subject()
  otlp.export(
    "http://collector:4318",
    "supernova",
    [simple_span()],
    spy(subject),
  )
  let assert Ok(#(url, body)) = process.receive(subject, within: 0)
  url |> should.equal("http://collector:4318/v1/traces")
  let assert Exported(_, _, [span]) = exported(body)
  span.trace_id |> should.equal("4bf92f3577b34da6a3ce929d0e0e4736")
}

pub fn a_trailing_slash_does_not_double_test() {
  otlp.traces_url("http://collector:4318/")
  |> should.equal("http://collector:4318/v1/traces")
  otlp.traces_url("http://collector:4318")
  |> should.equal("http://collector:4318/v1/traces")
}

// Nobody configured a collector, or the batch is empty: the exporter is never
// called, so a mistake cannot open connections on its own.
pub fn export_stays_silent_without_a_collector_test() {
  let subject = process.new_subject()
  otlp.export("", "supernova", [simple_span()], spy(subject))
  otlp.export("http://collector:4318", "supernova", [], spy(subject))
  process.receive(subject, within: 0) |> should.be_error()
}

// A collector that is down must not fail the turn that produced the span.
pub fn a_failing_collector_only_leaves_a_line_test() {
  otlp.failure_line("http://collector:4318/v1/traces", "econnrefused")
  |> should.equal(
    "warn: otlp export failed url=http://collector:4318/v1/traces error=econnrefused",
  )
}

// --- the transport ----------------------------------------------------------

// What the collector answers decides the outcome, and the body it reads is the
// payload: this is the last step between a span and a trace viewer.
pub fn a_collector_that_accepts_is_not_a_failure_test() {
  let fake = collector_fake.start()
  let received = process.new_subject()
  collector_fake.answer(fake, 200, received)

  exporter.post(fake.url <> "/v1/traces", body_of([simple_span()]))
  |> should.equal(Ok(Nil))

  let assert Ok(body) = process.receive(received, within: 2000)
  let assert Exported(_, _, [span]) = exported(body)
  span.name |> should.equal("llm.chat")
}

pub fn a_collector_that_refuses_is_a_failure_test() {
  let fake = collector_fake.start()
  collector_fake.answer(fake, 503, process.new_subject())

  exporter.post(fake.url <> "/v1/traces", body_of([simple_span()]))
  |> should.equal(Error("status 503"))
}

// A collector that is not there at all: the reason travels, so the log line
// says what went wrong instead of a generic failure.
pub fn a_collector_that_is_down_is_a_failure_test() {
  let assert Error(reason) =
    exporter.post("http://127.0.0.1:1/v1/traces", body_of([simple_span()]))
  string.contains(reason, "econnrefused") |> should.be_true()
}

// `httpc` posts https through the `ssl` application. Bringing up only `inets`
// leaves every span of a hosted collector in the failure line, and nothing
// says why: the transport must declare both.
pub fn the_transport_brings_up_the_tls_application_test() {
  // A fresh container has neither application up, and nothing else in the node
  // promises `ssl` is up or down: start from the empty case.
  exporter.stop_tls_for_the_test()
  exporter.bring_up_transports() |> should.equal(["inets", "ssl"])
}
