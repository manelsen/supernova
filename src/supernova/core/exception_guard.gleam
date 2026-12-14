//// Exception boundary for work that must always report a terminal event.
////
//// Gleam has no try/catch; this tiny FFI wrapper keeps a crashing executor
//// from silently killing the process that owns a channel stream.

@external(erlang, "supernova_exception_guard_ffi", "run")
fn ffi_run(body: fn() -> Nil) -> Result(Nil, String)

/// Run `body`, returning a typed error instead of crashing on an exception.
pub fn run(body: fn() -> Nil) -> Result(Nil, String) {
  ffi_run(body)
}

@external(erlang, "supernova_exception_guard_ffi", "attempt")
fn ffi_attempt(body: fn() -> a) -> Result(a, String)

/// Run `body` and keep its value: a crash comes back as an error with the
/// class, the reason and the stack, so whoever was waiting on it still gets an
/// answer.
pub fn attempt(body: fn() -> a) -> Result(a, String) {
  ffi_attempt(body)
}
