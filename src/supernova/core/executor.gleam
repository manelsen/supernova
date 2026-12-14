//// Executor — the agent execution loop.
////
//// Runs the core agent cycle: input → LLM → tool_call? → execute → loop.
//// Handles recursion depth, tool dispatch, and result aggregation.
////
//// ## Usage
////
//// ```gleam
//// let messages = [provider.user_message("Hello")]
//// let config = provider.ProviderConfig(name: "openai", ...)
//// let result = executor.run(messages, config, tools)
//// ```

import gleam/dict
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import supernova/best_of/actor as best_of_actor
import supernova/best_of/metrics as best_of_metrics
import supernova/best_of/types as best_of_types
import supernova/core/budget_policy/actor as budget_actor
import supernova/core/budget_policy/types as budget_types
import supernova/core/checkpoint/actor as checkpoint_actor
import supernova/core/checkpoint/types as checkpoint_types
import supernova/core/closed_group/types as cg_types
import supernova/core/complexity_router
import supernova/core/context_window.{
  prompt_token_estimate, response_token_estimate,
}
import supernova/core/prompt_log
import supernova/core/tool_dispatch
import supernova/core/tool_limits
import supernova/core/tool_runner
import supernova/core/tool_slots
import supernova/core/turn_outcome
import supernova/decision/client as decision_client
import supernova/decision/pure as decision_pure
import supernova/decision/types as decision_types
import supernova/llm/circuit_breaker/actor as cb_actor
import supernova/llm/circuit_breaker/global as cb_global
import supernova/llm/client
import supernova/llm/provider
import supernova/llm/retry/types as retry
import supernova/llm/stream
import supernova/llm/tool_images
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global
import supernova/metrics/record
import supernova/tracing/global as tracing_global
import supernova/tracing/types as tracing_types

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn current_timestamp() -> Int

// ============================================================================
// Constants
// ============================================================================

pub const max_recursion_depth = 25

const default_retry_config =
  retry.RetryConfig(
    initial_delay_ms: 1000,
    max_delay_ms: 30_000,
    max_attempts: 3,
    jitter_factor: 0.2,
  )

/// Publish the default model's request series at zero (see `record.declare`).
///
/// The error series are declared too, one per error type: the alert on
/// model failures counts them with `increase`, which misses a series' first
/// sample.
pub fn declare_metrics(provider_name: String, model: String) -> Nil {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      metrics_actor.add_counter(metrics, "llm_requests_total", 0, [
        #("provider", provider_name),
        #("model", model),
        #("status", "success"),
      ])
      list.each(error_type_names, fn(error_type) {
        metrics_actor.add_counter(metrics, "llm_requests_total", 0, [
          #("provider", provider_name),
          #("model", model),
          #("status", "error"),
          #("error_type", error_type),
        ])
      })
    }
    option.None -> Nil
  }
}

/// Publish every tool's timeout and cancellation counters at zero (PRD-F,
/// F-04), so the first event after a restart is counted too.
pub fn declare_tool_metrics() -> Nil {
  record.declare("llm_context_compactions_total", [])
  record.declare("llm_context_estimated_tokens_saved_total", [])
  list.each(builtin_tools(), fn(tool) {
    record.declare("tool_timeouts_total", [#("tool", tool.name)])
    record.declare("tool_cancelled_total", [#("tool", tool.name)])
    record.gauge("tool_running", 0, [#("tool", tool.name)])
    record.gauge("tool_waiting", 0, [#("tool", tool.name)])
  })
}

fn record_llm_latency(provider_name: String, model: String, latency_ms: Int) {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      let labels = [#("provider", provider_name), #("model", model)]
      metrics_actor.observe_histogram(
        metrics,
        "llm_request_duration_seconds",
        int.to_float(latency_ms) /. 1000.0,
        labels,
      )
      metrics_actor.inc_counter(metrics, "llm_requests_total", [
        #("provider", provider_name),
        #("model", model),
        #("status", "success"),
      ])
    }
    option.None -> Nil
  }
}

fn record_llm_error(provider_name: String, model: String, error_type: String) {
  case metrics_global.get_metrics() {
    option.Some(metrics) ->
      metrics_actor.inc_counter(metrics, "llm_requests_total", [
        #("provider", provider_name),
        #("model", model),
        #("status", "error"),
        #("error_type", error_type),
      ])
    option.None -> Nil
  }
}

fn record_complexity_selection(
  score: Float,
  tier: complexity_router.ComplexityTier,
  model_used: String,
) {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      metrics_actor.observe_histogram(metrics, "complexity_score", score, [
        #("tier", complexity_router.tier_to_string(tier)),
      ])
      metrics_actor.inc_counter(metrics, "complexity_selected_tier_total", [
        #("tier", complexity_router.tier_to_string(tier)),
        #("model_used", model_used),
      ])
    }
    option.None -> Nil
  }
}

// ============================================================================
// Types
// ============================================================================

/// Executor result.
pub type ExecutorResult {
  ExecutorResult(
    /// Response role
    role: String,
    /// Response content
    content: String,
    /// Number of turns taken
    turns: Int,
  )
}

/// Executor error.
pub type ExecutorError {
  /// Max recursion depth exceeded
  MaxDepthExceeded(depth: Int)
  /// LLM error
  LLMError(reason: provider.LLMError)
  /// Tool execution error
  ToolError(name: String, reason: String)
  /// Agent was paused by scheduler for cooperative preemption
  YieldPaused(checkpoint_id: String)
  /// Agent was aborted by scheduler
  YieldAborted(reason: String)
  /// A kernel policy (access, budget, capability, instance cap) refused the turn
  PolicyDenied(message: String)
}

// ============================================================================
// Yield / Checkpoint
// ============================================================================

/// Configuration for cooperative yield integration.
pub type YieldConfig {
  YieldConfig(
    /// Session identifier for this execution
    session_id: String,
    /// Checkpoint store actor handle
    checkpoint_store: checkpoint_actor.CheckpointHandle,
    /// How often to check for yield (in iterations)
    yield_interval: Int,
    /// Optional wall-clock timeout for this execution
    timeout_ms: Option(Int),
    /// Start timestamp for timeout tracking
    started_at_ms: Int,
    /// Optional budget policy used to cooperatively pause on exhaustion
    budget_policy: Option(budget_actor.BudgetPolicy),
    /// Agent/session identity used against the budget policy
    budget_agent_id: Option(String),
  )
}

/// Context injected by the closed-group runtime for production turns.
///
/// `before_llm` runs before every provider call; `on_llm_usage` records
/// the usage of a successful call (call id, provider, model, prompt tokens,
/// of them cached, completion tokens): what the provider counted when it
/// says, an estimate when it does not (PRD-T, T-01); `invoke_tool` routes every
/// tool call through the syscall gateway.
pub type RunContext {
  RunContext(
    principal_id: String,
    role: String,
    /// Why this agent is calling the model: turn, reflection, birth or drift.
    purpose: String,
    call_id_override: Option(String),
    before_llm: Option(fn() -> Result(Nil, String)),
    admit_llm: Option(fn(String, String, String, Int) -> Result(Nil, String)),
    on_llm_usage: Option(fn(String, String, String, Int, Int, Int) -> Nil),
    on_llm_unconfirmed: Option(fn(String, String, String, Int) -> Nil),
    on_llm_failure: Option(fn(String) -> Nil),
    invoke_tool: Option(fn(String, String) -> Result(String, String)),
    on_tool_round: Option(fn(List(provider.ToolCall)) -> Nil),
    on_tool_result: Option(fn(String, Bool) -> Nil),
    /// The most model rounds of one run: 25 for a turn, more for a probe
    /// (PRD-S, S21).
    max_rounds: Int,
  )
}

/// An empty context: no policy callbacks, tools run locally.
///
/// Only used when the closed-group runtime is not enforced (tests and
/// library use). The role defaults to the least privileged one.
pub fn empty_run_context() -> RunContext {
  RunContext(
    principal_id: "",
    role: "member",
    purpose: "turn",
    call_id_override: None,
    before_llm: None,
    admit_llm: None,
    on_llm_usage: None,
    on_llm_unconfirmed: None,
    on_llm_failure: None,
    invoke_tool: None,
    on_tool_round: None,
    on_tool_result: None,
    max_rounds: max_recursion_depth,
  )
}

/// Get current timestamp in milliseconds (Erlang FFI).
@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn ffi_current_timestamp() -> Int

// ============================================================================
// Public API
// ============================================================================

/// Run the executor loop.
///
/// Takes messages, provider config, and available tools.
/// Returns the final response after the agent loop completes.
pub fn run(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  run_loop(messages, config, tools, 0, empty_run_context(), ambiente:)
}

/// Run the executor loop with kernel policy callbacks.
pub fn run_with_context(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  context: RunContext,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  run_loop(messages, config, tools, 0, context, ambiente:)
}

/// Built-in tool definitions wired by the executor.
pub fn builtin_tools() -> List(provider.ToolDefinition) {
  tool_dispatch.builtin_tools()
}

/// Run the executor loop with cooperative yield support.
///
/// At every `yield_config.yield_interval` iterations, consults the checkpoint
/// store for a yield decision. On Pause: saves checkpoint, returns YieldPaused.
/// On Abort: returns YieldAborted immediately.
pub fn run_with_checkpoint(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  yield_config: YieldConfig,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  run_loop_with_checkpoint(
    messages,
    config,
    tools,
    0,
    yield_config,
    empty_run_context(),
    ambiente:,
  )
}

/// Run the checkpoint loop with kernel policy callbacks.
pub fn run_with_checkpoint_and_context(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  yield_config: YieldConfig,
  context: RunContext,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  run_loop_with_checkpoint(
    messages,
    config,
    tools,
    0,
    yield_config,
    context,
    ambiente:,
  )
}

/// Request a cooperative manual pause for the current session.
pub fn request_manual_pause(yield_config: YieldConfig, reason: String) -> Nil {
  checkpoint_actor.force_yield(
    yield_config.checkpoint_store,
    yield_config.session_id,
    checkpoint_types.Pause("manual:" <> reason),
  )
}

// ============================================================================
// Internal Loop
// ============================================================================

/// Recursive execution loop.
fn run_loop(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  depth: Int,
  context: RunContext,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  // Check recursion depth
  case depth > context.max_rounds {
    True -> Error(MaxDepthExceeded(depth: depth))
    False -> {
      let decision =
        complexity_router.route(config, messages, list.length(tools), depth)
      let selected_config = decision.selected_config
      record_complexity_selection(
        decision.score,
        decision.tier,
        selected_config.default_model,
      )
      case before_llm(context) {
        Error(reason) -> Error(PolicyDenied(message: reason))
        Ok(Nil) -> {
          // Call LLM with metrics
          let start = current_timestamp()
          case
            run_provider_call(
              context,
              selected_config,
              messages,
              tools,
              depth,
              start,
              ambiente:,
            )
          {
            Ok(response) -> {
              // Classify the outcome
              let outcome = turn_outcome.classify(response)

              case outcome {
                turn_outcome.TextResponse -> Ok(response)
                turn_outcome.ToolCall(calls) -> {
                  // Execute tool calls and add results to history
                  let tool_results = execute_tool_calls(calls, tools, context)
                  let updated_history =
                    list.append(messages, [
                      provider.assistant_message_with_tools(
                        response.content,
                        calls,
                      ),
                    ])
                  let history_with_results =
                    append_tool_round(updated_history, tool_results)

                  // Recurse
                  run_loop(
                    history_with_results,
                    config,
                    tools,
                    depth + 1,
                    context,
                    ambiente:,
                  )
                }
                turn_outcome.Empty -> Ok(response)
                turn_outcome.Error(msg) ->
                  Error(
                    LLMError(reason: provider.APIError(status: 0, message: msg)),
                  )
              }
            }
            Error(error) -> Error(error)
          }
        }
      }
    }
  }
}

/// Inner loop body shared between yield-check and no-yield-check paths.
fn run_loop_inner_with_checkpoint(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  depth: Int,
  yield_config: YieldConfig,
  context: RunContext,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  let decision =
    complexity_router.route(config, messages, list.length(tools), depth)
  let selected_config = decision.selected_config
  record_complexity_selection(
    decision.score,
    decision.tier,
    selected_config.default_model,
  )
  case before_llm(context) {
    Error(reason) -> Error(PolicyDenied(message: reason))
    Ok(Nil) -> {
      let start = current_timestamp()
      case
        run_provider_call(
          context,
          selected_config,
          messages,
          tools,
          depth,
          start,
          ambiente:,
        )
      {
        Ok(response) -> {
          let outcome = turn_outcome.classify(response)
          case outcome {
            turn_outcome.TextResponse -> Ok(response)
            turn_outcome.ToolCall(calls) -> {
              let updated_history =
                list.append(messages, [
                  provider.assistant_message_with_tools(response.content, calls),
                ])
              case
                maybe_consume_tool_budget(
                  updated_history,
                  calls,
                  depth,
                  yield_config,
                )
              {
                Ok(Nil) -> {
                  let tool_results = execute_tool_calls(calls, tools, context)
                  let history_with_results =
                    append_tool_round(updated_history, tool_results)
                  run_loop_with_checkpoint(
                    history_with_results,
                    config,
                    tools,
                    depth + 1,
                    yield_config,
                    context,
                    ambiente:,
                  )
                }
                Error(error) -> Error(error)
              }
            }
            turn_outcome.Empty -> Ok(response)
            turn_outcome.Error(msg) ->
              Error(
                LLMError(reason: provider.APIError(status: 0, message: msg)),
              )
          }
        }
        Error(error) -> Error(error)
      }
    }
  }
}

/// Every label `error_type_name` can return.
const error_type_names = [
  "api_error", "network_error", "config_error", "provider_not_found",
  "not_implemented", "circuit_open",
]

fn error_type_name(err: provider.LLMError) -> String {
  case err {
    provider.APIError(_, _) -> "api_error"
    provider.NetworkError(_) -> "network_error"
    provider.ConfigError(_) -> "config_error"
    provider.ProviderNotFound(_) -> "provider_not_found"
    provider.NotImplemented(_) -> "not_implemented"
    provider.CircuitOpen(_) -> "circuit_open"
  }
}

fn with_llm_span(
  provider: String,
  model: String,
  depth: Int,
  f: fn() -> Result(provider.ChatResponse, provider.LLMError),
) -> Result(provider.ChatResponse, provider.LLMError) {
  case cb_global.check_and_call(provider) {
    cb_actor.Blocked(_) -> {
      Error(provider.CircuitOpen(provider: provider))
    }
    cb_actor.Allowed -> {
      case
        tracing_global.start_span(
          "llm.chat",
          tracing_types.SpanKindClient,
          option.None,
        )
      {
        option.Some(span) -> {
          tracing_global.set_span_attributes(span, [
            #("provider", provider),
            #("model", model),
            #("depth", int.to_string(depth)),
          ])
          let result = f()
          case result {
            Ok(_) -> {
              cb_global.record_success(provider)
              tracing_global.end_span(span, tracing_types.SpanStatusOk)
            }
            Error(err) -> {
              record_breaker_outcome(provider, err)
              tracing_global.end_span(
                span,
                tracing_types.SpanStatusError(error_type_name(err)),
              )
            }
          }
          result
        }
        option.None -> {
          let result = f()
          case result {
            Ok(_) -> cb_global.record_success(provider)
            Error(err) -> record_breaker_outcome(provider, err)
          }
          result
        }
      }
    }
  }
}

/// Only errors that say the provider is unavailable count against its
/// breaker: network failures, 5xx and 429. A 4xx caused by the request (too
/// long a context, a bad parameter) says nothing about the provider, and must
/// not block every person's turns.
fn record_breaker_outcome(provider: String, err: provider.LLMError) -> Nil {
  case provider_unavailable(err) {
    True -> cb_global.record_failure(provider)
    False -> Nil
  }
}

pub fn provider_unavailable(err: provider.LLMError) -> Bool {
  case err {
    provider.NetworkError(_) -> True
    provider.APIError(status, _) -> status >= 500 || status == 429
    _ -> False
  }
}

fn with_tool_span(tool_name: String, f: fn() -> String) -> String {
  case
    tracing_global.start_span(
      "tool.execute",
      tracing_types.SpanKindInternal,
      option.None,
    )
  {
    option.Some(span) -> {
      tracing_global.set_span_attributes(span, [#("tool", tool_name)])
      let result = f()
      case string.starts_with(result, "ERROR:") {
        True ->
          tracing_global.end_span(
            span,
            tracing_types.SpanStatusError("tool_error"),
          )
        False -> tracing_global.end_span(span, tracing_types.SpanStatusOk)
      }
      result
    }
    option.None -> f()
  }
}

/// Run the pre-LLM policy hook.
fn before_llm(context: RunContext) -> Result(Nil, String) {
  case context.before_llm {
    None -> Ok(Nil)
    Some(check) -> check()
  }
}

@external(erlang, "erlang", "unique_integer")
fn unique_integer() -> Int

fn next_call_id(depth: Int) -> String {
  "llm:"
  <> int.to_string(ffi_current_timestamp())
  <> ":"
  <> int.to_string(depth)
  <> ":"
  <> int.to_string(unique_integer())
}

fn admit_llm(
  context: RunContext,
  call_id: String,
  provider_name: String,
  model: String,
  prompt_tokens: Int,
) -> Result(Nil, String) {
  case context.admit_llm {
    None -> Ok(Nil)
    Some(admit) -> admit(call_id, provider_name, model, prompt_tokens)
  }
}

fn report_llm_failure(context: RunContext, call_id: String) -> Nil {
  case context.on_llm_failure {
    None -> Nil
    Some(report) -> report(call_id)
  }
}

/// Token estimates used by the usage callback (tests and diagnostics).
pub fn estimate_usage_for_test(
  messages: List(provider.ChatMessage),
  response: provider.ChatResponse,
  tools: List(provider.ToolDefinition),
) -> #(Int, Int) {
  #(prompt_token_estimate(messages, tools), response_token_estimate(response))
}

fn record_compaction(view: context_window.View) -> Nil {
  case view.saved_tokens > 0 {
    True -> {
      record.count("llm_context_compactions_total", [])
      record.count_by(
        "llm_context_estimated_tokens_saved_total",
        view.saved_tokens,
        [],
      )
    }
    False -> Nil
  }
}

fn run_provider_call(
  context: RunContext,
  config: provider.ProviderConfig,
  messages: List(provider.ChatMessage),
  tools: List(provider.ToolDefinition),
  depth: Int,
  start: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  let limit = case context.purpose, ambiente.config() {
    "turn", Some(cfg) -> cfg.conversation.prompt_token_limit
    "turn", None -> context_window.default_limit
    _, _ -> 0
  }
  let view = context_window.fit(messages, tools, limit, tool_images.caption)
  record_compaction(view)
  let base_call_id = case context.call_id_override {
    Some(call_id) -> call_id
    None -> next_call_id(depth)
  }
  // The Best-of-3 multiplies the opening call of a run (PRD-best-of-3, E3):
  // three independent answers to the same prompt, and the winner carries on.
  // The later rounds already hold the winner's tool results, and generate
  // three times over them would only buy the same answer three times.
  case ambiente.best_of(), depth {
    Some(settings), 0 ->
      run_best_of_call(
        context,
        config,
        view,
        tools,
        depth,
        start,
        base_call_id,
        settings,
        ambiente:,
      )
    _, _ ->
      run_provider_attempt(
        context,
        config,
        view,
        tools,
        depth,
        start,
        limit > 0,
        base_call_id,
        1,
        ambiente:,
      )
  }
}

/// Three generations of the same prompt, one judgement each, and the winner's
/// response to carry on with (PRD-best-of-3, E3-02; RFC, 5).
///
/// A candidate that fails, times out or is refused does not end the turn:
/// two of them still compete, and one of them is today's single call. When all
/// of them fail, the turn has nothing to deliver and says so.
fn run_best_of_call(
  context: RunContext,
  config: provider.ProviderConfig,
  view: context_window.View,
  tools: List(provider.ToolDefinition),
  depth: Int,
  start: Int,
  base_call_id: String,
  settings: best_of_types.Settings,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  let generate =
    generate_candidate(
      context,
      config,
      view,
      tools,
      depth,
      start,
      base_call_id,
      ambiente:,
    )
  // Whoever the deadline cut left an admission open: settle it here, with the
  // call id that generation was admitted under (AGENTS.md: every call is
  // charged).
  let killed_generation = fn(index: Int) {
    report_llm_failure(context, generation_call_id(base_call_id, index))
  }
  case
    best_of_actor.generate_in_parallel(
      settings.candidates,
      settings.generation_timeout_ms,
      current_timestamp,
      generate,
      killed_generation,
    )
  {
    Error(failure) -> {
      // No candidate at all is its own outcome: counting it as `single` would
      // report a failed turn as a saved one, and the E4 compares outcomes.
      best_of_metrics.turn("no_candidate")
      case failure {
        // Every generation was refused by admission: the call never happened,
        // so the turn says denied instead of blaming the network.
        best_of_types.Denied(reasons) ->
          Error(PolicyDenied(message: string.join(reasons, "; ")))
        _ -> Error(LLMError(provider.NetworkError(failure_summary(failure))))
      }
    }
    Ok([single]) -> {
      // One survivor is today's turn: nothing to choose, nothing to judge.
      best_of_metrics.turn("single")
      Ok(single.1)
    }
    Ok(candidates) ->
      judge_candidates(context, candidates, settings, base_call_id)
  }
}

/// One generation, admitted and charged on its own: three calls, three call
/// ids, three reservations (PRD-D5). A failure is not retried here — a retry
/// would duplicate a candidate — it is dropped by the actor, and the others
/// compete.
///
/// The circuit breaker and the fallback are untouched: the call goes through
/// `with_llm_span`, which asks `cb_global.check_and_call` for permission and
/// records the success or the failure of each generation. What this function
/// skips is the *retry*, on purpose, not the breaker.
fn generate_candidate(
  context: RunContext,
  config: provider.ProviderConfig,
  view: context_window.View,
  tools: List(provider.ToolDefinition),
  depth: Int,
  start: Int,
  base_call_id: String,
  ambiente ambiente: cg_types.Ambiente,
) -> fn(Int) -> Result(provider.ChatResponse, best_of_types.GenerationFailure) {
  fn(index) {
    let call_id = generation_call_id(base_call_id, index)
    case
      admit_llm(
        context,
        call_id,
        config.name,
        config.default_model,
        view.prompt_tokens,
      )
    {
      Error(reason) -> {
        // A denial is its own thing: the call never happened, and the turn
        // must not report it as a provider that failed.
        best_of_metrics.candidate("blocked")
        Error(best_of_types.Refused(reason))
      }
      Ok(Nil) ->
        case
          with_llm_span(config.name, config.default_model, depth, fn() {
            prompt_log.record(
              context.principal_id,
              context.purpose,
              view.messages,
              ambiente:,
            )
            client.chat(view.messages, config, tools)
          })
        {
          Ok(response) -> {
            let elapsed = current_timestamp() - start
            record_llm_latency(config.name, config.default_model, elapsed)
            record_llm_usage(
              context,
              config,
              view.messages,
              response,
              tools,
              call_id,
            )
            best_of_metrics.candidate("ok")
            Ok(response)
          }
          Error(err) -> {
            settle_failed_attempt(
              context,
              call_id,
              config,
              view.prompt_tokens,
              err,
            )
            record_llm_error(
              config.name,
              config.default_model,
              error_type_name(err),
            )
            best_of_metrics.candidate(candidate_label(err))
            Error(best_of_types.Failed(err))
          }
        }
    }
  }
}

/// Judge every candidate and deliver the one of least risk. The judgement is
/// admitted and charged like any other call, and a decider that fails is
/// counted by name: the reserve taking over is a `principal` failure (PRD-D9).
fn decision_call_id(
  base_call_id: String,
  decider: best_of_types.Decider,
  key: String,
) -> String {
  base_call_id <> ":d:" <> decider_name(decider) <> ":" <> key
}

fn generation_call_id(base_call_id: String, index: Int) -> String {
  base_call_id <> ":b" <> int.to_string(index + 1)
}

/// Every tool call proposed by a candidate that did not win. Its own counter,
/// with the tool's name, so "os perdedores não agiram" is a number on the
/// panel and not a sentence in a document (PRD-D4, E4-04).
fn count_discarded_tools(
  candidates: List(#(best_of_types.Candidate, provider.ChatResponse)),
  winner: Int,
) -> Nil {
  candidates
  |> list.filter(fn(entry) { entry.0.index != winner })
  |> list.each(fn(entry) {
    case entry.1.tool_calls {
      option.None -> Nil
      option.Some(calls) ->
        list.each(calls, fn(call) { best_of_metrics.discarded_tool(call.name) })
    }
  })
}

fn judge_candidates(
  context: RunContext,
  candidates: List(#(best_of_types.Candidate, provider.ChatResponse)),
  settings: best_of_types.Settings,
  base_call_id: String,
) -> Result(provider.ChatResponse, ExecutorError) {
  let judge = fn(
    decider: best_of_types.Decider,
    key: String,
    questions: List(decision_types.Question),
    input: String,
  ) -> Result(decision_types.Answers, decision_types.DecisionError) {
    case endpoint_of(settings, decider) {
      None ->
        Error(decision_types.HttpError(
          status: 0,
          summary: "nenhum decisor-reserva configurado",
        ))
      Some(endpoint) ->
        ask_decider(
          context,
          settings,
          endpoint,
          questions,
          input,
          decision_call_id(base_call_id, decider, key),
          decider,
        )
    }
  }
  // A judgement the deadline cut left an admission open: settle it, as with a
  // generation.
  // A judgement the deadline cut leaves its reservation open; it is released,
  // not charged, for the same reason as a generation: no double settlement, and
  // no charge for a call we cannot know was billed.
  let killed_decider = fn(decider: best_of_types.Decider, key: String) {
    // A judgement cut by the deadline is a failed judgement, and a principal
    // timeout is the failure D9 exists for: the metric has to see it.
    best_of_metrics.decider_failed(decider_name(decider))
    report_llm_failure(context, decision_call_id(base_call_id, decider, key))
  }
  case
    best_of_actor.choose(
      candidates,
      settings.margin,
      settings.decision_timeout_ms,
      current_timestamp,
      judge,
      killed_decider,
      option.is_some(settings.reserve),
    )
  {
    Ok(outcome) -> {
      best_of_metrics.turn(chosen_by_name(outcome.chosen_by))
      list.each(outcome.ranking, fn(entry) {
        best_of_metrics.risk(
          entry.0.index == outcome.winner.index,
          entry.1.total,
        )
      })
      // D4, made observable: the losers may have proposed tools, and not one
      // of them ran. Counting what they proposed is how the panel proves the
      // claim instead of repeating it.
      count_discarded_tools(candidates, outcome.winner.index)
      Ok(outcome.response)
    }
    Error(best_of_types.Denied(reasons)) ->
      // Every judgement was refused by admission: a denial, not a bad gateway.
      Error(PolicyDenied(message: string.join(reasons, "; ")))
    Error(best_of_types.JudgeFailed(reasons)) -> {
      // Both deciders failed: no candidate is delivered (PRD-D9).
      best_of_metrics.turn("decider_failed")
      Error(
        LLMError(provider.APIError(
          502,
          "ninguém julgou os candidatos: " <> string.join(reasons, "; "),
        )),
      )
    }
    Error(best_of_types.NoCandidate(reasons)) ->
      Error(
        LLMError(provider.APIError(
          502,
          "nada a entregar: " <> string.join(reasons, "; "),
        )),
      )
  }
}

fn ask_decider(
  context: RunContext,
  settings: best_of_types.Settings,
  endpoint: decision_types.Endpoint,
  questions: List(decision_types.Question),
  input: String,
  call_id: String,
  decider: best_of_types.Decider,
) -> Result(decision_types.Answers, decision_types.DecisionError) {
  let provider_name = decision_pure.provider_name(endpoint.provider)
  case
    admit_llm(
      context,
      call_id,
      provider_name,
      endpoint.decision_model,
      decision_pure.estimate_tokens(input),
    )
  {
    Error(reason) -> {
      best_of_metrics.decider_failed(decider_name(decider))
      // A denial is not a provider failure: the call never happened.
      Error(decision_types.Denied(reason))
    }
    Ok(Nil) ->
      case
        decision_client.decide(
          settings.transport,
          endpoint,
          input,
          questions,
          settings.decision_timeout_ms,
        )
      {
        Ok(answers) -> {
          charge_decision(
            context,
            call_id,
            provider_name,
            endpoint.decision_model,
            answers.input_tokens,
          )
          Ok(answers)
        }
        Error(error) -> {
          best_of_metrics.decider_failed(decider_name(decider))
          report_llm_failure(context, call_id)
          Error(error)
        }
      }
  }
}

fn failure_summary(failure: best_of_types.Failure) -> String {
  let reasons = case failure {
    best_of_types.NoCandidate(reasons) -> reasons
    best_of_types.Denied(reasons) -> reasons
    best_of_types.JudgeFailed(reasons) -> reasons
  }
  "nenhum candidato voltou: " <> string.join(reasons, "; ")
}

fn endpoint_of(
  settings: best_of_types.Settings,
  decider: best_of_types.Decider,
) -> Option(decision_types.Endpoint) {
  case decider {
    best_of_types.Principal -> Some(settings.decider)
    best_of_types.Reserve -> settings.reserve
  }
}

/// The label `best_of_decider_failed_total` carries (PRD-D9).
fn decider_name(decider: best_of_types.Decider) -> String {
  case decider {
    best_of_types.Principal -> "principal"
    best_of_types.Reserve -> "reserva"
  }
}

/// The label `best_of_turns_total` carries (RFC, 7).
fn chosen_by_name(chosen_by: best_of_types.ChosenBy) -> String {
  case chosen_by {
    best_of_types.LowestRisk -> "chosen"
    best_of_types.TieBreak -> "tie_break"
  }
}

/// The label `best_of_candidates_total` carries for a generation that failed:
/// a refusal by a safety filter is `blocked`, any other failure is `error`. A
/// generation that misses the deadline is counted by the actor, which is the
/// one that knows it arrived late.
fn candidate_label(error: provider.LLMError) -> String {
  case error {
    provider.APIError(_, message) ->
      case string.contains(string.lowercase(message), "sensitive") {
        True -> "blocked"
        False -> "error"
      }
    _ -> "error"
  }
}

/// A decision call is charged as the tokens it billed: the judgement reads the
/// candidates and writes probabilities, so the completion is zero here.
fn charge_decision(
  context: RunContext,
  call_id: String,
  provider_name: String,
  model: String,
  input_tokens: Int,
) -> Nil {
  case context.on_llm_usage {
    None -> Nil
    Some(record) -> record(call_id, provider_name, model, input_tokens, 0, 0)
  }
}

fn run_provider_attempt(
  context: RunContext,
  config: provider.ProviderConfig,
  view: context_window.View,
  tools: List(provider.ToolDefinition),
  depth: Int,
  start: Int,
  can_shrink: Bool,
  base_call_id: String,
  attempt: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  let messages = view.messages
  let prompt_tokens = view.prompt_tokens
  let call_id = case context.call_id_override {
    Some(_) ->
      case attempt {
        1 -> base_call_id
        _ -> base_call_id <> ":a" <> int.to_string(attempt)
      }
    None -> base_call_id <> ":a" <> int.to_string(attempt)
  }
  case
    admit_llm(
      context,
      call_id,
      config.name,
      config.default_model,
      prompt_tokens,
    )
  {
    Error(reason) -> Error(PolicyDenied(message: reason))
    Ok(Nil) ->
      case
        with_llm_span(config.name, config.default_model, depth, fn() {
          prompt_log.record(
            context.principal_id,
            context.purpose,
            messages,
            ambiente:,
          )
          client.chat(messages, config, tools)
        })
      {
        Ok(response) -> {
          let elapsed = current_timestamp() - start
          record_llm_latency(config.name, config.default_model, elapsed)
          record_llm_usage(context, config, messages, response, tools, call_id)
          Ok(response)
        }
        Error(err) -> {
          settle_failed_attempt(context, call_id, config, prompt_tokens, err)
          record_llm_error(
            config.name,
            config.default_model,
            error_type_name(err),
          )
          case retry_view(err, attempt, view, tools, can_shrink) {
            None -> Error(LLMError(reason: err))
            Some(next) ->
              run_provider_attempt(
                context,
                config,
                next,
                tools,
                depth,
                start,
                can_shrink && next.prompt_tokens == prompt_tokens,
                base_call_id,
                attempt + 1,
                ambiente:,
              )
          }
        }
      }
  }
}

/// One smaller prompt may recover from an explicit context rejection.
/// No tool round is replayed. A new attempt gets its own ledger reservation.
fn retry_view(
  error: provider.LLMError,
  attempt: Int,
  view: context_window.View,
  tools: List(provider.ToolDefinition),
  can_shrink: Bool,
) -> Option(context_window.View) {
  case attempt >= default_retry_config.max_attempts {
    True -> None
    False ->
      case retry.is_retryable(error) {
        retry.ShouldRetry -> {
          retry.wait_before_retry(default_retry_config, attempt)
          Some(view)
        }
        retry.DoNotRetry(_) ->
          case can_shrink && context_overflow(error) {
            False -> None
            True -> {
              let next =
                context_window.fit(
                  view.messages,
                  tools,
                  int.max(1, view.prompt_tokens / 2),
                  tool_images.caption,
                )
              case next.saved_tokens > 0 {
                False -> None
                True -> {
                  record_compaction(next)
                  Some(next)
                }
              }
            }
          }
      }
  }
}

fn context_overflow(error: provider.LLMError) -> Bool {
  case error {
    provider.APIError(status, message)
      if status == 400 || status == 413 || status == 422
    -> {
      let lower = string.lowercase(message)
      list.any(
        [
          "context_length_exceeded",
          "maximum context length",
          "prompt is too long",
          "context window exceeded",
        ],
        string.contains(lower, _),
      )
    }
    _ -> False
  }
}

/// A network failure may already have been billed by the provider. Record the
/// reserved estimate as unconfirmed usage; other failures release the reserve.
fn settle_failed_attempt(
  context: RunContext,
  call_id: String,
  config: provider.ProviderConfig,
  prompt_tokens: Int,
  err: provider.LLMError,
) -> Nil {
  case err {
    provider.NetworkError(_) ->
      case context.on_llm_unconfirmed {
        Some(record) ->
          record(call_id, config.name, config.default_model, prompt_tokens)
        None -> Nil
      }
    _ -> report_llm_failure(context, call_id)
  }
}

fn record_llm_usage(
  context: RunContext,
  config: provider.ProviderConfig,
  messages: List(provider.ChatMessage),
  response: provider.ChatResponse,
  tools: List(provider.ToolDefinition),
  call_id: String,
) -> Nil {
  case context.on_llm_usage {
    None -> Nil
    Some(record) -> {
      let #(prompt, cached, completion) = case response.usage {
        Some(usage) -> #(
          usage.input_tokens,
          usage.cached_tokens,
          usage.output_tokens,
        )
        None -> #(
          prompt_token_estimate(messages, tools),
          0,
          response_token_estimate(response),
        )
      }
      record(
        call_id,
        config.name,
        config.default_model,
        prompt,
        cached,
        completion,
      )
    }
  }
}

/// How many tool images stay in the history of one turn. Older ones are
/// dropped so a long tool loop does not resend every screenshot.
const kept_tool_images = 2

/// Execute tool calls and return result messages. Images a tool attached to
/// its result (see `tool_images`) go in one user message after the tool
/// results.
fn execute_tool_calls(
  calls: List(provider.ToolCall),
  tools: List(provider.ToolDefinition),
  context: RunContext,
) -> List(provider.ChatMessage) {
  case context.on_tool_round {
    option.Some(notify) -> notify(calls)
    option.None -> Nil
  }
  // The calls of one round are independent (the APIs ask for them together
  // when the model needs them all), so they run at the same time.
  // Every call of the round starts at once, each under a guard owned by
  // this turn (PRD-F, F-02) and in a slot of its tool (F-03); the outcomes
  // are collected in order.
  let results =
    calls
    |> list.map(begin_tool_call(_, tools, context))
    |> list.map(finish_tool_call(_, context))
    |> list.zip(calls, _)
    |> list.map(fn(pair) {
      let #(call, output) = pair
      let #(text, images) = tool_images.split(output)
      #(provider.tool_result_message(call.id, tool_limits.cap(text)), images)
    })
  list.append(
    list.map(results, fn(result) { result.0 }),
    tool_images.message(list.flat_map(results, fn(result) { result.1 })),
  )
}

/// Append one round of tool calls and their results to the history.
fn append_tool_round(
  history: List(provider.ChatMessage),
  tool_results: List(provider.ChatMessage),
) -> List(provider.ChatMessage) {
  list.append(history, tool_results)
  |> tool_images.keep_recent(kept_tool_images)
}

/// Expose tool execution with a run context for unit tests.
pub fn execute_tool_calls_with_context_for_test(
  calls: List(provider.ToolCall),
  tools: List(provider.ToolDefinition),
  context: RunContext,
) -> List(provider.ChatMessage) {
  execute_tool_calls(calls, tools, context)
}

/// Expose how a round of tool results joins the history, for unit tests.
pub fn append_tool_round_for_test(
  history: List(provider.ChatMessage),
  tool_results: List(provider.ChatMessage),
) -> List(provider.ChatMessage) {
  append_tool_round(history, tool_results)
}

/// Expose tool execution for unit tests.
pub fn execute_tool_calls_for_test(
  calls: List(provider.ToolCall),
  tools: List(provider.ToolDefinition),
) -> List(provider.ChatMessage) {
  execute_tool_calls(calls, tools, empty_run_context())
}

/// A call of the round: refused, or started under its guard.
type BegunCall {
  Undeclared(call: provider.ToolCall)
  Running(call: provider.ToolCall, pending: tool_runner.Pending, start: Int)
}

fn begin_tool_call(
  call: provider.ToolCall,
  tools: List(provider.ToolDefinition),
  context: RunContext,
) -> BegunCall {
  case is_declared_tool(call.name, tools) {
    False -> Undeclared(call)
    True -> {
      let limit_ms = tool_limits.timeout_ms(tool_limits.current(), call.name)
      Running(
        call: call,
        pending: tool_runner.start_in_slot(
          limit_ms,
          Some(tool_runner.SlotRequest(
            tool: call.name,
            agent: context.principal_id,
            wait_ms: tool_slots.default_wait_ms,
          )),
          fn() {
            case context.invoke_tool {
              Some(invoke) -> invoke(call.name, call.arguments)
              None -> dispatch_builtin_tool(call.name, call.arguments)
            }
          },
        ),
        start: current_timestamp(),
      )
    }
  }
}

fn finish_tool_call(begun: BegunCall, context: RunContext) -> String {
  case begun {
    Undeclared(call) -> {
      record_tool_error(call.name)
      "ERROR: Tool '" <> call.name <> "' is not declared for this turn"
    }
    Running(call, pending, start) ->
      with_tool_span(call.name, fn() {
        let result = case tool_runner.await(pending) {
          tool_runner.Done(result) -> result
          tool_runner.TimedOut(limit_ms) ->
            Error(
              "a ferramenta passou do tempo-limite de "
              <> int.to_string(limit_ms / 1000)
              <> " s e foi interrompida",
            )
        }
        case result {
          Ok(output) -> {
            record_tool_latency(call.name, current_timestamp() - start)
            report_tool_result(context, call.name, True)
            output
          }
          Error(reason) -> {
            record_tool_error(call.name)
            report_tool_result(context, call.name, False)
            "ERROR: " <> reason
          }
        }
      })
  }
}

fn report_tool_result(context: RunContext, tool_name: String, ok: Bool) -> Nil {
  case context.on_tool_result {
    None -> Nil
    Some(record) -> record(tool_name, ok)
  }
}

fn record_tool_latency(tool_name: String, latency_ms: Int) {
  case metrics_global.get_metrics() {
    option.Some(metrics) -> {
      metrics_actor.observe_histogram(
        metrics,
        "tool_execution_duration_seconds",
        int.to_float(latency_ms) /. 1000.0,
        [#("tool", tool_name)],
      )
      metrics_actor.inc_counter(metrics, "tool_executions_total", [
        #("tool", tool_name),
        #("status", "success"),
      ])
    }
    option.None -> Nil
  }
}

fn record_tool_error(tool_name: String) {
  case metrics_global.get_metrics() {
    option.Some(metrics) ->
      metrics_actor.inc_counter(metrics, "tool_executions_total", [
        #("tool", tool_name),
        #("status", "error"),
      ])
    option.None -> Nil
  }
}

fn is_declared_tool(
  name: String,
  tools: List(provider.ToolDefinition),
) -> Bool {
  list.any(tools, fn(tool) { tool.name == name })
}

fn dispatch_builtin_tool(
  name: String,
  args_json: String,
) -> Result(String, String) {
  tool_dispatch.execute(name, args_json)
}

// ============================================================================
// Checkpoint Loop
// ============================================================================

/// Recursive execution loop with cooperative yield checking.
fn run_loop_with_checkpoint(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
  depth: Int,
  yield_config: YieldConfig,
  context: RunContext,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(provider.ChatResponse, ExecutorError) {
  // Check recursion depth
  case depth > max_recursion_depth {
    True -> Error(MaxDepthExceeded(depth: depth))
    False -> {
      case maybe_pause_before_turn(messages, depth, yield_config) {
        Ok(Nil) ->
          run_loop_inner_with_checkpoint(
            messages,
            config,
            tools,
            depth,
            yield_config,
            context,
            ambiente:,
          )
        Error(error) -> Error(error)
      }
    }
  }
}

fn maybe_pause_before_turn(
  messages: List(provider.ChatMessage),
  depth: Int,
  yield_config: YieldConfig,
) -> Result(Nil, ExecutorError) {
  case maybe_pause_for_timeout(messages, depth, yield_config) {
    Error(error) -> Error(error)
    Ok(Nil) -> {
      let interval = normalize_yield_interval(yield_config.yield_interval)
      case depth % interval == 0 {
        False -> Ok(Nil)
        True -> {
          let decision =
            checkpoint_actor.should_yield(
              yield_config.checkpoint_store,
              yield_config.session_id,
            )
          case decision {
            checkpoint_types.Continue -> Ok(Nil)
            checkpoint_types.Pause(reason) -> {
              let #(kind, detail) = classify_pause_reason(reason)
              Error(save_pause_checkpoint(
                messages,
                None,
                depth,
                yield_config,
                kind,
                detail,
              ))
            }
            checkpoint_types.Abort(reason) ->
              Error(YieldAborted(reason: reason))
          }
        }
      }
    }
  }
}

fn maybe_pause_for_timeout(
  messages: List(provider.ChatMessage),
  depth: Int,
  yield_config: YieldConfig,
) -> Result(Nil, ExecutorError) {
  case yield_config.timeout_ms {
    None -> Ok(Nil)
    Some(timeout_ms) -> {
      let elapsed_ms = ffi_current_timestamp() - yield_config.started_at_ms
      case elapsed_ms >= timeout_ms {
        True ->
          Error(save_pause_checkpoint(
            messages,
            None,
            depth,
            yield_config,
            "timeout",
            "timeout exceeded",
          ))
        False -> Ok(Nil)
      }
    }
  }
}

fn maybe_consume_tool_budget(
  messages: List(provider.ChatMessage),
  calls: List(provider.ToolCall),
  depth: Int,
  yield_config: YieldConfig,
) -> Result(Nil, ExecutorError) {
  case calls {
    [] -> Ok(Nil)
    _ ->
      case yield_config.budget_policy, yield_config.budget_agent_id {
        Some(policy), Some(agent_id) -> {
          let amount = list.length(calls)
          case
            budget_actor.check(
              policy,
              agent_id,
              budget_types.BudgetToolCalls,
              amount,
            )
          {
            Ok(Nil) -> {
              budget_actor.record_consumption(
                policy,
                agent_id,
                budget_types.BudgetToolCalls,
                amount,
              )
              Ok(Nil)
            }
            Error(exceeded) ->
              Error(save_pause_checkpoint(
                messages,
                first_tool_call(calls),
                depth,
                yield_config,
                "budget_exhausted",
                exceeded.message,
              ))
          }
        }
        _, _ -> Ok(Nil)
      }
  }
}

fn save_pause_checkpoint(
  messages: List(provider.ChatMessage),
  pending_tool: Option(provider.ToolCall),
  depth: Int,
  yield_config: YieldConfig,
  reason_kind: String,
  reason_detail: String,
) -> ExecutorError {
  let metadata =
    dict.from_list([
      #("paused_at_depth", int.to_string(depth)),
      #("yield_reason", reason_kind),
      #("yield_detail", reason_detail),
    ])

  case
    checkpoint_actor.save(
      yield_config.checkpoint_store,
      yield_config.session_id,
      messages,
      pending_tool,
      metadata,
    )
  {
    Ok(checkpoint_id) -> YieldPaused(checkpoint_id: checkpoint_id)
    Error(_) -> YieldPaused(checkpoint_id: "unknown")
  }
}

fn classify_pause_reason(reason: String) -> #(String, String) {
  case string.starts_with(reason, "manual:") {
    True -> #("manual", string.drop_start(reason, 7))
    False ->
      case string.starts_with(reason, "timeout:") {
        True -> #("timeout", string.drop_start(reason, 8))
        False ->
          case string.starts_with(reason, "budget_exhausted:") {
            True -> #("budget_exhausted", string.drop_start(reason, 17))
            False -> #("external", reason)
          }
      }
  }
}

fn normalize_yield_interval(interval: Int) -> Int {
  int.max(1, interval)
}

fn first_tool_call(
  calls: List(provider.ToolCall),
) -> Option(provider.ToolCall) {
  case calls {
    [first, ..] -> Some(first)
    [] -> None
  }
}

// ============================================================================
// Streaming API
// ============================================================================

/// Run the executor in streaming mode.
///
/// Returns a Subject that receives StreamChunk messages as the LLM generates
/// responses. The stream emits partial text chunks as they arrive, allowing
/// real-time display of responses.
pub fn run_stream(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  tools: List(provider.ToolDefinition),
) -> Subject(stream.StreamChunk) {
  // The same span, circuit breaker and metrics as a non-streamed call.
  stream.start_stream_from(fn() {
    let start = current_timestamp()
    let result =
      with_llm_span(config.name, config.default_model, 0, fn() {
        client.chat(messages, config, tools)
      })
    case result {
      Ok(_) ->
        record_llm_latency(
          config.name,
          config.default_model,
          current_timestamp() - start,
        )
      Error(err) ->
        record_llm_error(
          config.name,
          config.default_model,
          error_type_name(err),
        )
    }
    result
  })
}

/// Run the executor in streaming mode with a mock provider.
///
/// For testing: emits chunks synchronously from a mock response.
pub fn run_stream_mock(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
  _tools: List(provider.ToolDefinition),
) -> Subject(stream.StreamChunk) {
  let subject = process.new_subject()

  case latest_user_content(messages) {
    Some(content) -> {
      case mock_delay_ms(content) {
        Some(delay) -> process.sleep(delay)
        None -> Nil
      }
      case string.contains(content, "[mock-crash]") {
        True -> panic as "simulated executor crash"
        False ->
          case string.contains(content, "[stream-timeout]") {
            True -> Nil
            False ->
              case string.contains(content, "[stream-error]") {
                True ->
                  process.send(
                    subject,
                    stream.StreamError(reason: "simulated mock stream error"),
                  )
                False ->
                  mock_stream_chunks(messages, config)
                  |> list.each(fn(chunk) { process.send(subject, chunk) })
              }
          }
      }
    }
    None ->
      mock_stream_chunks(messages, config)
      |> list.each(fn(chunk) { process.send(subject, chunk) })
  }

  subject
}

fn mock_delay_ms(content: String) -> Option(Int) {
  case string.split(content, "[mock-delay-ms=") {
    [_, rest] ->
      case string.split(rest, "]") {
        [digits, ..] ->
          case int.parse(digits) {
            Ok(value) -> Some(value)
            Error(_) -> None
          }
        [] -> None
      }
    _ -> None
  }
}

fn mock_stream_chunks(
  messages: List(provider.ChatMessage),
  config: provider.ProviderConfig,
) -> List(stream.StreamChunk) {
  case latest_user_content(messages) {
    Some(content) ->
      case string.contains(content, "[echo-model]") {
        True -> [
          stream.TextChunk(
            content: "Mock response via " <> config.default_model,
          ),
          stream.Done,
        ]
        False -> default_mock_stream_chunks()
      }
    None -> default_mock_stream_chunks()
  }
}

fn default_mock_stream_chunks() -> List(stream.StreamChunk) {
  [
    stream.TextChunk(content: "Mock "),
    stream.TextChunk(content: "streaming "),
    stream.TextChunk(content: "response"),
    stream.Done,
  ]
}

fn latest_user_content(messages: List(provider.ChatMessage)) -> Option(String) {
  latest_user_content_acc(messages, None)
}

fn latest_user_content_acc(
  messages: List(provider.ChatMessage),
  latest: Option(String),
) -> Option(String) {
  case messages {
    [] -> latest
    [message, ..rest] ->
      case message.role == "user" {
        True -> latest_user_content_acc(rest, Some(message.content))
        False -> latest_user_content_acc(rest, latest)
      }
  }
}
