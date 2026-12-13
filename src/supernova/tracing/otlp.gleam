//// OTLP/HTTP: the payload a collector reads and the decision to send it.
////
//// Everything here is pure except the exporter the caller passes in, so the
//// payload and the "send or do not send" rule are testable without a socket.

import gleam/int
import gleam/json
import gleam/list
import gleam/option
import gleam/string

import supernova/tracing/types

/// What a collector receives, as OTLP/HTTP JSON.
///
/// ## Arguments
/// - `service_name`: goes on the resource, as `service.name`
/// - `spans`: the spans of this request, in the order given
pub fn encode(service_name: String, spans: List(types.Span)) -> String {
  json.object([
    #(
      "resourceSpans",
      json.array([resource_span(service_name, spans)], fn(span) { span }),
    ),
  ])
  |> json.to_string
}

/// The URL the export posts to: `<endpoint>/v1/traces`, with a single slash
/// even when the endpoint ends in one.
pub fn traces_url(endpoint: String) -> String {
  let base = case string.ends_with(endpoint, "/") {
    True -> string.drop_end(endpoint, 1)
    False -> endpoint
  }
  base <> "/v1/traces"
}

/// Whether this batch goes out at all.
///
/// Nothing is sent when no endpoint is configured — no socket is opened by a
/// mistake — and nothing is sent for an empty batch. The tracer asks this
/// before it spawns the export, so an unconfigured collector costs no process.
pub fn should_export(endpoint: String, spans: List(types.Span)) -> Bool {
  endpoint != "" && !list.is_empty(spans)
}

/// Hands the payload to `send`, or does nothing.
///
/// The caller decides where this runs: it posts over the network, so the
/// tracer runs it off its own process (see `actor.end_span`).
pub fn export(
  endpoint: String,
  service_name: String,
  spans: List(types.Span),
  send: types.Exporter,
) -> Nil {
  case should_export(endpoint, spans) {
    True -> send(traces_url(endpoint), encode(service_name, spans))
    False -> Nil
  }
}

/// The one line a failed export leaves behind. Tracing never fails a turn.
pub fn failure_line(url: String, reason: String) -> String {
  "warn: otlp export failed url=" <> url <> " error=" <> reason
}

fn resource_span(service_name: String, spans: List(types.Span)) -> json.Json {
  json.object([
    #(
      "resource",
      json.object([
        #(
          "attributes",
          json.array([#("service.name", service_name)], pair_attribute),
        ),
      ]),
    ),
    #(
      "scopeSpans",
      json.array(
        [
          json.object([
            #("scope", json.object([#("name", json.string("supernova"))])),
            #("spans", json.array(spans, span)),
          ]),
        ],
        fn(scope) { scope },
      ),
    ),
  ])
}

fn span(span: types.Span) -> json.Json {
  let fields = [
    #("traceId", json.string(span.span_context.trace_id)),
    #("spanId", json.string(span.span_context.span_id)),
    #("name", json.string(span.name)),
    #("kind", json.int(kind_number(span.kind))),
    #("startTimeUnixNano", json.string(nanos(span.start_time_ms))),
    #("endTimeUnixNano", json.string(nanos(span.end_time_ms))),
    #("attributes", json.array(span.attributes, pair_attribute)),
    #("events", json.array(span.events, event)),
    #("status", status(span.status)),
  ]
  case span.parent_span_id {
    option.Some(parent) ->
      json.object(list.append(fields, [#("parentSpanId", json.string(parent))]))
    option.None -> json.object(fields)
  }
}

fn event(event: types.SpanEvent) -> json.Json {
  json.object([
    #("name", json.string(event.name)),
    #("timeUnixNano", json.string(nanos(event.timestamp_ms))),
    #("attributes", json.array(event.attributes, pair_attribute)),
  ])
}

fn pair_attribute(pair: #(String, String)) -> json.Json {
  attribute(pair.0, pair.1)
}

fn attribute(key: String, value: String) -> json.Json {
  json.object([
    #("key", json.string(key)),
    #("value", json.object([#("stringValue", json.string(value))])),
  ])
}

fn status(status: types.SpanStatus) -> json.Json {
  case status {
    types.SpanStatusUnset -> json.object([#("code", json.int(0))])
    types.SpanStatusOk -> json.object([#("code", json.int(1))])
    types.SpanStatusError(description) ->
      json.object([
        #("code", json.int(2)),
        #("message", json.string(description)),
      ])
  }
}

fn kind_number(kind: types.SpanKind) -> Int {
  case kind {
    types.SpanKindInternal -> 1
    types.SpanKindServer -> 2
    types.SpanKindClient -> 3
    types.SpanKindProducer -> 4
    types.SpanKindConsumer -> 5
  }
}

/// OTLP JSON carries 64-bit integers as decimal strings, in nanoseconds.
fn nanos(milliseconds: Int) -> String {
  int.to_string(milliseconds * 1_000_000)
}
