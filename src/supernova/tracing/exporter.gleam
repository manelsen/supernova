//// The production exporter: the OTLP payload goes out over HTTP.
////
//// A failed export leaves one log line and is dropped: tracing never fails the
//// turn that produced the span.

import gleam/int

import supernova/infra/safe_io
import supernova/tracing/otlp

@external(erlang, "supernova_otlp_ffi", "post_json")
fn post_json(url: String, body: String) -> Result(Int, String)

@external(erlang, "supernova_otlp_ffi", "ensure_transports")
fn ensure_transports() -> Nil

@external(erlang, "supernova_otlp_ffi", "running_transports")
fn running_transports() -> List(String)

@external(erlang, "supernova_otlp_ffi", "stop_tls")
fn stop_tls() -> Nil

/// Brings up the OTP applications the transport posts through, and reports
/// the ones that are up.
///
/// `httpc` needs `inets` for any URL and `ssl` for an `https://` one.
pub fn bring_up_transports() -> List(String) {
  ensure_transports()
  running_transports()
}

/// Takes `ssl` down, so a test can start from the state a fresh container is
/// in. Nothing else in the node promises `ssl` is up or down, and the
/// transport test needs the "not up" case to prove its own claim.
///
/// Production never calls this: an `https` collector needs `ssl` for good.
pub fn stop_tls_for_the_test() -> Nil {
  stop_tls()
}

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
