//// The production exporter: the OTLP payload goes out over HTTP.
////
//// A failed export leaves one log line and is dropped: tracing never fails the
//// turn that produced the span.

import gleam/int

import supernova/infra/safe_io
import supernova/tracing/otlp

@external(erlang, "supernova_otlp_ffi", "post_json")
fn post_json(url: String, body: String) -> Result(Int, String)

/// Posts one payload and reports what went wrong, if anything.
///
/// 2xx means the collector took the batch: OTLP/HTTP answers 200 with an empty
/// `ExportTraceServiceResponse`.
pub fn post(url: String, body: String) -> Result(Nil, String) {
  case post_json(url, body) {
    Ok(status) ->
      case status >= 200 && status < 300 {
        True -> Ok(Nil)
        False -> Error("status " <> int.to_string(status))
      }
    Error(reason) -> Error(reason)
  }
}

/// What the tracer calls: post, and leave one line when it does not land.
pub fn export(url: String, body: String) -> Nil {
  case post(url, body) {
    Ok(Nil) -> Nil
    Error(reason) -> safe_io.println(otlp.failure_line(url, reason))
  }
}
