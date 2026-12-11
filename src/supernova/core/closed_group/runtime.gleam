//// Closed Group — Runtime gate
////
//// All inbound messages pass here before any LLM, tool or memory work.
//// The gate enforces access, chat allowlists, rate limits, per-principal
//// budgets and the instance-wide daily cap, then handles admin commands.

import gleam/dict
import gleam/erlang/process
import gleam/float
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/channel/catalog
import supernova/channel/pairing
import supernova/config
import supernova/core/access/actor as access_actor
import supernova/core/access/codigo
import supernova/core/access/pure as access_pure
import supernova/core/access/types as access_types
import supernova/core/agent_identity
import supernova/core/alerts/group_actor as alerts_actor
import supernova/core/alerts/group_pure as alerts_pure
import supernova/core/audit_log/actor as audit_actor
import supernova/core/audit_log/types as audit_types
import supernova/core/budget_policy/actor as budget_actor
import supernova/core/budget_policy/types as budget_types
import supernova/core/closed_group/pure
import supernova/core/closed_group/types
import supernova/core/executor
import supernova/core/identity/aliases
import supernova/core/identity/linking
import supernova/core/instance_budget/actor as instance_budget
import supernova/core/instance_budget/pure as instance_pure
import supernova/core/principal
import supernova/core/rate_limit/actor as rate_limiter
import supernova/core/rate_limit/pure as rate_pure
import supernova/core/resource_ledger/actor as ledger_actor
import supernova/core/syscall/actor as syscall_actor
import supernova/llm/pricing
import supernova/llm/provider
import supernova/metrics/record

// ============================================================================
// Gate
// ============================================================================

/// Publish a channel's gate decisions at zero (see `record.declare`).
pub fn declare_gate_metrics(channel: String) -> Nil {
  list.each(pure.decision_labels, fn(decision) {
    record.declare("gate_decisions_total", [
      #("channel", channel),
      #("decision", decision),
    ])
  })
}

/// Publish the usage series of the default model at zero.
pub fn declare_usage_metrics(provider_name: String, model: String) -> Nil {
  let labels = [#("provider", provider_name), #("model", model)]
  record.declare("llm_tokens_total", [#("kind", "prompt"), ..labels])
  record.declare("llm_tokens_total", [#("kind", "completion"), ..labels])
  record.declare("llm_cost_usd_micros_total", labels)
}

/// Gate one inbound message before any LLM or tool work. Every decision is
/// counted in `gate_decisions_total`.
pub fn gate(
  runtime: types.Runtime,
  channel: String,
  chat_id: String,
  user_id: String,
  content: String,
) -> types.GateResult {
  let result = decide(runtime, channel, chat_id, user_id, content)
  record.count("gate_decisions_total", [
    #("channel", channel),
    #(
      "decision",
      pure.decision_label(result, content, runtime.config.access.denied_reply),
    ),
  ])
  result
}

fn decide(
  runtime: types.Runtime,
  channel: String,
  chat_id: String,
  user_id: String,
  content: String,
) -> types.GateResult {
  let now = runtime.clock()

  case principal.from_sender(channel, user_id) {
    Error(_) -> {
      io.println("warn: discarded message without an identifiable sender")
      types.Ignored("missing sender")
    }
    Ok(speaker) -> {
      // A linked identity is its person: access, budget and agent follow
      // the canonical identity (PRD-I).
      let identity = principal.principal_id(speaker)
      let principal_id = aliases.resolve(identity)
      let is_private = pure.is_private_chat(channel, chat_id)
      let chat_key = pure.chat_key(channel, chat_id)

      case
        pure.is_eu_command(content),
        link_command(runtime, identity, principal_id, is_private, content, now)
      {
        True, _ ->
          types.Reply(pure.eu_reply(principal_id, chat_key, is_private))
        False, Some(reply) -> types.Reply(reply)
        False, None -> {
          case access_actor.try_check(runtime.access, principal_id) {
            Error(_) -> fail_closed_gate(runtime, principal_id, "access")
            Ok(access_types.Denied) ->
              case is_private && codigo.parece_codigo(content) {
                True ->
                  redeem_code(runtime, principal_id, channel, content, now)
                False -> deny(runtime, principal_id, channel, now)
              }
            Ok(access_types.Allowed(role)) -> {
              case role {
                // Admins may manage the current chat even when it is not yet
                // authorized; all other commands wait for the chat check.
                access_types.Admin ->
                  case pure.is_chat_management_command(content) {
                    True ->
                      case
                        handle_command(runtime, principal_id, role, content)
                      {
                        Some(reply) -> types.Reply(reply)
                        None ->
                          after_chat(
                            runtime,
                            principal_id,
                            role,
                            content,
                            is_private,
                            chat_key,
                            now,
                          )
                      }
                    False ->
                      after_chat(
                        runtime,
                        principal_id,
                        role,
                        content,
                        is_private,
                        chat_key,
                        now,
                      )
                  }
                access_types.Member ->
                  case
                    check_chat(runtime, principal_id, chat_key, is_private, now)
                  {
                    Error(_) -> types.Ignored("chat denied")
                    Ok(Nil) ->
                      case allow_control_command(principal_id, role, content) {
                        Some(result) -> result
                        None ->
                          case
                            handle_command(runtime, principal_id, role, content)
                          {
                            Some(reply) -> types.Reply(reply)
                            None ->
                              after_chat_allowed(
                                runtime,
                                principal_id,
                                role,
                                now,
                              )
                          }
                      }
                  }
              }
            }
          }
        }
      }
    }
  }
}

fn deny(
  runtime: types.Runtime,
  principal_id: String,
  channel: String,
  now: Int,
) -> types.GateResult {
  audit_denied(runtime, principal_id, "access_denied", channel, now)
  maybe_abuse_alert(runtime, principal_id, now)
  case access_actor.take_denied_notice(runtime.access, principal_id) {
    True -> types.Reply(runtime.config.access.denied_reply)
    False -> types.Ignored("access denied")
  }
}

/// PRD-W, W-06: someone without access sends an access code in private.
/// A good one grants its role at once; anything else is a refusal like
/// any other, counted towards the abuse alert.
fn redeem_code(
  runtime: types.Runtime,
  principal_id: String,
  channel: String,
  content: String,
  now: Int,
) -> types.GateResult {
  case access_actor.redeem_code(runtime.access, principal_id, content) {
    Error(Nil) -> deny(runtime, principal_id, channel, now)
    Ok(role) -> {
      audit_action(
        runtime,
        principal_id,
        "acesso_codigo_usado",
        principal_id,
        audit_types.AuditSuccess,
        pure.role_name(role),
      )
      types.Reply(case role {
        access_types.Admin ->
          "Pronto: você é admin desta instância. Mande /ajuda para ver os comandos. Para dar acesso a outra pessoa, mande /acesso codigo."
        access_types.Member ->
          "Pronto: você é membro desta instância. Pode conversar."
      })
    }
  }
}

/// Gate an interaction callback: access and chat only.
///
/// Button clicks never consume rate limit or token budget; they also must not
/// edit a shared picker message when denied.
pub fn gate_interaction(
  runtime: types.Runtime,
  channel: String,
  chat_id: String,
  user_id: String,
) -> types.GateResult {
  let now = runtime.clock()
  case principal.from_sender(channel, user_id) {
    Error(_) -> types.Ignored("missing sender")
    Ok(speaker) -> {
      // A linked identity is its person: access, budget and agent follow
      // the canonical identity (PRD-I).
      let principal_id = aliases.resolve(principal.principal_id(speaker))
      let is_private = pure.is_private_chat(channel, chat_id)
      let chat_key = pure.chat_key(channel, chat_id)
      case access_actor.try_check(runtime.access, principal_id) {
        Error(_) -> fail_closed_gate(runtime, principal_id, "access")
        Ok(access_types.Denied) -> {
          audit_denied(runtime, principal_id, "access_denied", channel, now)
          maybe_abuse_alert(runtime, principal_id, now)
          case access_actor.take_denied_notice(runtime.access, principal_id) {
            True -> types.Reply(runtime.config.access.denied_reply)
            False -> types.Ignored("access denied")
          }
        }
        Ok(access_types.Allowed(role)) ->
          case check_chat(runtime, principal_id, chat_key, is_private, now) {
            Error(_) -> types.Ignored("chat denied")
            Ok(Nil) ->
              types.Allowed(types.PrincipalContext(
                principal_id: principal_id,
                role: pure.role_key(role),
              ))
          }
      }
    }
  }
}

fn check_chat(
  runtime: types.Runtime,
  principal_id: String,
  chat_key: String,
  is_private: Bool,
  now: Int,
) -> Result(Nil, Nil) {
  case
    access_actor.check_chat(runtime.access, principal_id, chat_key, is_private)
  {
    access_types.ChatAllowed -> Ok(Nil)
    access_types.ChatDenied -> {
      case access_actor.take_chat_denied_notice(runtime.access, chat_key) {
        True -> {
          audit_denied(runtime, principal_id, "chat_denied", chat_key, now)
          maybe_abuse_alert(runtime, chat_key, now)
        }
        False -> Nil
      }
      Error(Nil)
    }
  }
}

fn after_chat(
  runtime: types.Runtime,
  principal_id: String,
  role: access_types.Role,
  content: String,
  is_private: Bool,
  chat_key: String,
  now: Int,
) -> types.GateResult {
  case check_chat(runtime, principal_id, chat_key, is_private, now) {
    Error(_) -> types.Ignored("chat denied")
    Ok(Nil) ->
      case allow_control_command(principal_id, role, content) {
        Some(result) -> result
        None ->
          case handle_command(runtime, principal_id, role, content) {
            Some(reply) -> types.Reply(reply)
            None -> after_chat_allowed(runtime, principal_id, role, now)
          }
      }
  }
}

fn allow_control_command(
  principal_id: String,
  role: access_types.Role,
  content: String,
) -> Option(types.GateResult) {
  // /esquecer and /agenda are answered without any LLM call, so they skip the
  // rate limit and admission; a reached cap must not lock a person out of
  // forgetting or of removing an agenda entry.
  case pure.is_forget_command(content) || pure.is_agenda_command(content) {
    False -> None
    True ->
      Some(
        types.Allowed(types.PrincipalContext(
          principal_id: principal_id,
          role: pure.role_key(role),
        )),
      )
  }
}

fn after_chat_allowed(
  runtime: types.Runtime,
  principal_id: String,
  role: access_types.Role,
  now: Int,
) -> types.GateResult {
  case
    rate_limiter.check(
      runtime.rate,
      principal_id,
      pure.rate_limit_for(runtime.config.rate_limit, role),
    )
  {
    rate_pure.RateLimited(notify: True) -> types.Reply(pure.rate_limited_reply)
    rate_pure.RateLimited(notify: False) -> types.Ignored("rate limited")
    rate_pure.Allowed -> {
      let role_key = pure.role_key(role)
      let budget_config =
        pure.budget_config(pure.role_budget_config(
          runtime.config.role_budgets,
          role,
        ))
      budget_actor.set_budget(runtime.budget, principal_id, budget_config)
      case precheck(runtime, principal_id, now) {
        Error(reply) -> types.Reply(reply)
        Ok(Nil) ->
          types.Allowed(types.PrincipalContext(
            principal_id: principal_id,
            role: role_key,
          ))
      }
    }
  }
}

fn fail_closed_gate(
  runtime: types.Runtime,
  principal_id: String,
  component: String,
) -> types.GateResult {
  fail_closed_component(runtime, principal_id, component)
  types.Reply(pure.fail_closed_reply)
}

fn fail_closed_component(
  runtime: types.Runtime,
  principal_id: String,
  component: String,
) -> Nil {
  io.println(
    "error: fail_closed component="
    <> component
    <> " principal="
    <> principal_id,
  )
  audit_action(
    runtime,
    principal_id,
    "fail_closed",
    component,
    audit_types.AuditFailure,
    "component unavailable",
  )
  fail_closed_alert(runtime, component)
}

// ============================================================================
// Pre-LLM checks
// ============================================================================

/// Check per-principal tokens and the instance daily cap.
pub fn precheck(
  runtime: types.Runtime,
  principal_id: String,
  now: Int,
) -> Result(Nil, String) {
  case
    budget_actor.try_check(
      runtime.budget,
      principal_id,
      budget_types.BudgetTokens,
      1,
    )
  {
    Error(_) -> {
      fail_closed_component(runtime, principal_id, "budget_policy")
      Error(pure.fail_closed_reply)
    }
    Ok(Error(_)) -> Error(pure.budget_exhausted_reply(now))
    Ok(Ok(_)) ->
      case daily_spend_details(runtime) {
        Error(_) -> {
          fail_closed_component(runtime, principal_id, "resource_ledger")
          Error(pure.fail_closed_reply)
        }
        Ok(#(day, spend)) -> check_instance_cap(runtime, day, spend)
      }
  }
}

fn check_instance_cap(
  runtime: types.Runtime,
  day: String,
  spend: Float,
) -> Result(Nil, String) {
  case
    instance_budget.check(
      runtime.instance_budget,
      runtime.config.instance_budget.daily_usd,
      day,
      spend,
    )
  {
    instance_budget.Within(_) -> Ok(Nil)
    instance_budget.Reached(_) -> Error(pure.instance_cap_reply)
    instance_budget.StaleDay ->
      // Midnight crossed between the ledger read and the cap check. Fetch the
      // new day's total exactly once before deciding.
      case daily_spend_details(runtime) {
        Error(_) -> Error(pure.fail_closed_reply)
        Ok(#(fresh_day, fresh_spend)) ->
          case
            instance_budget.check(
              runtime.instance_budget,
              runtime.config.instance_budget.daily_usd,
              fresh_day,
              fresh_spend,
            )
          {
            instance_budget.Within(_) -> Ok(Nil)
            instance_budget.Reached(_) -> Error(pure.instance_cap_reply)
            instance_budget.StaleDay -> Error(pure.instance_cap_reply)
          }
      }
  }
}

/// Current day and its total, as kept by the ledger.
pub fn daily_spend_details(
  runtime: types.Runtime,
) -> Result(#(String, Float), Nil) {
  ledger_actor.try_spend_today(runtime.ledger, runtime.clock())
}

/// Estimated cost of all LLM calls in the configured local day.
pub fn daily_spend(runtime: types.Runtime) -> Result(Float, Nil) {
  case daily_spend_details(runtime) {
    Ok(#(_, spend)) -> Ok(spend)
    Error(_) -> Error(Nil)
  }
}

// ============================================================================
// Commands
// ============================================================================

fn handle_command(
  runtime: types.Runtime,
  principal_id: String,
  role: access_types.Role,
  content: String,
) -> Option(String) {
  let is_admin = role == access_types.Admin

  case string.trim(content), is_admin {
    "/parear", True -> Some(pairing_reply())
    _, _ -> handle_known_command(runtime, principal_id, is_admin, content)
  }
}

fn handle_known_command(
  runtime: types.Runtime,
  principal_id: String,
  is_admin: Bool,
  content: String,
) -> Option(String) {
  case access_pure.parse_command(content) {
    Some(command) ->
      Some(handle_access_command(runtime, principal_id, is_admin, command))
    None ->
      case pure.parse_usage_command(content) {
        Some(pure.UsageSelf) ->
          Some(pure.usage_self_reply(
            principal_id,
            ledger_actor.get_all_usage(runtime.ledger),
            runtime.clock(),
          ))
        Some(pure.UsageAll) ->
          case is_admin {
            True -> Some(usage_all_reply(runtime))
            False -> Some("Comando restrito a admins.")
          }
        None ->
          case pure.parse_teto_command(content) {
            Some(pure.RaiseCap(usd)) ->
              case is_admin {
                True -> Some(handle_teto(runtime, principal_id, usd))
                False -> Some("Comando restrito a admins.")
              }
            None ->
              case pure.parse_audit_command(content) {
                Some(query) ->
                  case is_admin {
                    True -> Some(handle_audit(runtime, query))
                    False -> Some("Comando restrito a admins.")
                  }
                None -> None
              }
          }
      }
  }
}

fn handle_access_command(
  runtime: types.Runtime,
  principal_id: String,
  is_admin: Bool,
  command: access_types.Command,
) -> String {
  case is_admin {
    False -> "Comando restrito a admins."
    True -> {
      let result = case command {
        access_types.ListAccess ->
          Ok(pure.access_list_reply(
            access_actor.list_admins(runtime.access),
            access_actor.list_members(runtime.access),
          ))
        access_types.ListChats ->
          Ok(pure.chat_list_reply(access_actor.list_chats(runtime.access)))
        access_types.IssueCode(role) ->
          case access_actor.issue_code(runtime.access, role) {
            Ok(code) ->
              Ok(
                "Código de acesso para "
                <> pure.role_name(role)
                <> ": "
                <> code
                <> " . Vale 30 minutos e uma vez: quem mandar ao bot, em conversa privada, vira "
                <> pure.role_name(role)
                <> ".",
              )
            Error(reason) -> Error(reason)
          }
        access_types.AddAccess(target, role) ->
          case principal.is_valid_id(target) {
            False -> Error("principal inválido: use canal:user_id")
            True ->
              case access_actor.add_member(runtime.access, target, role) {
                Ok(_) ->
                  Ok(
                    "Adicionado "
                    <> target
                    <> " como "
                    <> pure.role_name(role)
                    <> ".",
                  )
                Error(reason) -> Error(reason)
              }
          }
        access_types.RemoveAccess(target) ->
          case access_actor.remove_member(runtime.access, target) {
            Ok(_) -> Ok("Removido " <> target <> ".")
            Error(reason) -> Error(reason)
          }
        access_types.AddChat(chat_id) ->
          case valid_chat_id(chat_id) {
            False ->
              Error("chat inválido: use telegram:<id> ou discord:guild:<id>")
            True ->
              case access_actor.add_chat(runtime.access, chat_id) {
                Ok(_) -> Ok("Chat autorizado: " <> chat_id)
                Error(reason) -> Error(reason)
              }
          }
        access_types.RemoveChat(chat_id) ->
          case access_actor.remove_chat(runtime.access, chat_id) {
            Ok(_) -> Ok("Chat removido: " <> chat_id)
            Error(reason) -> Error(reason)
          }
      }

      audit_command(runtime, principal_id, command)
      case result {
        Ok(text) -> text
        Error(reason) -> "Erro: " <> reason
      }
    }
  }
}

fn valid_chat_id(chat_id: String) -> Bool {
  catalog.is_group_key(chat_id)
}

fn usage_all_reply(runtime: types.Runtime) -> String {
  pure.usage_all_reply(
    ledger_actor.get_all_usage(runtime.ledger),
    runtime.clock(),
    result.unwrap(daily_spend(runtime), 0.0),
    instance_budget.effective_cap(
      runtime.instance_budget,
      runtime.config.instance_budget.daily_usd,
    ),
  )
}

fn handle_teto(
  runtime: types.Runtime,
  principal_id: String,
  usd: Float,
) -> String {
  let cap =
    instance_budget.raise(
      runtime.instance_budget,
      runtime.config.instance_budget.daily_usd,
      usd,
    )
  audit_action(
    runtime,
    principal_id,
    "teto_liberar",
    "instance",
    audit_types.AuditSuccess,
    "usd=" <> float_to_string(usd),
  )
  "Teto de hoje elevado para US$ " <> float_to_string(cap) <> "."
}

fn handle_audit(runtime: types.Runtime, query: pure.AuditQuery) -> String {
  pure.audit_reply(audit_actor.get_all(runtime.audit), query)
}

// ============================================================================
// Executor context
// ============================================================================

/// Build the executor context for one authorized turn.
pub fn run_context(
  runtime: types.Runtime,
  context: types.PrincipalContext,
  ambiente ambiente: types.Ambiente,
) -> executor.RunContext {
  executor.RunContext(
    principal_id: context.principal_id,
    role: context.role,
    purpose: "turn",
    call_id_override: None,
    before_llm: Some(fn() {
      precheck(runtime, context.principal_id, runtime.clock())
    }),
    admit_llm: Some(fn(call_id, provider_name, model, prompt_tokens) {
      admit_llm_call(
        runtime,
        context.principal_id,
        call_id,
        provider_name,
        model,
        prompt_tokens,
      )
    }),
    on_llm_usage: Some(
      fn(call_id, provider_name, model, prompt, cached, completion) {
        record_llm_usage(
          runtime,
          context.principal_id,
          call_id,
          provider_name,
          model,
          prompt,
          cached,
          completion,
          ambiente:,
        )
      },
    ),
    on_llm_unconfirmed: Some(fn(call_id, provider_name, model, prompt_tokens) {
      record_unconfirmed_llm_usage(
        runtime,
        context.principal_id,
        call_id,
        provider_name,
        model,
        prompt_tokens,
        ambiente:,
      )
    }),
    on_llm_failure: Some(fn(call_id) {
      ledger_actor.release_reservation(live_ledger(runtime, ambiente:), call_id)
    }),
    invoke_tool: Some(fn(name, args) {
      syscall_actor.invoke_tool(
        runtime.gateway,
        context.principal_id,
        context.role,
        name,
        args,
      )
    }),
    on_tool_round: None,
    on_tool_result: Some(fn(name, ok) {
      let _ =
        ledger_actor.try_record_tool_usage(
          runtime.ledger,
          context.principal_id,
          name,
          ok,
        )
      Nil
    }),
    max_rounds: executor.max_recursion_depth,
  )
}

/// What a model call costs at this instance's prices, in US$.
pub fn llm_cost_usd(
  runtime: types.Runtime,
  model: String,
  prompt_tokens: Int,
  completion_tokens: Int,
) -> Float {
  pricing.cost_usd(
    model_price(runtime, model),
    prompt_tokens,
    completion_tokens,
  )
}

/// The output tokens reserved when admitting a call.
pub fn reserve_output_tokens(runtime: types.Runtime) -> Int {
  runtime.config.instance_budget.reserve_output_tokens
}

fn model_price(runtime: types.Runtime, model: String) -> pricing.Price {
  pricing.price_for(
    model,
    pricing.Price(
      input_per_mtok: runtime.config.pricing.default.input_per_mtok,
      output_per_mtok: runtime.config.pricing.default.output_per_mtok,
      cached_input_per_mtok: runtime.config.pricing.default.cached_input_per_mtok,
    ),
    model_prices(runtime.config.pricing.models),
  )
}

fn admit_llm_call(
  runtime: types.Runtime,
  principal_id: String,
  call_id: String,
  provider_name: String,
  model: String,
  prompt_tokens: Int,
) -> Result(Nil, String) {
  let cap =
    instance_budget.effective_cap(
      runtime.instance_budget,
      runtime.config.instance_budget.daily_usd,
    )
  let price = model_price(runtime, model)
  let estimate =
    pricing.cost_usd(
      price,
      prompt_tokens,
      runtime.config.instance_budget.reserve_output_tokens,
    )
  case ledger_actor.admit_llm_call(runtime.ledger, call_id, cap, estimate) {
    Ok(_) -> Ok(Nil)
    Error(reason) -> {
      audit_action(
        runtime,
        principal_id,
        "fail_closed",
        "ledger",
        audit_types.AuditFailure,
        "provider=" <> provider_name <> "; LLM admission failed: " <> reason,
      )
      Error(reason)
    }
  }
}

/// Tools visible to the principal's role.
pub fn tools_for(
  runtime: types.Runtime,
  role: String,
  tools: List(provider.ToolDefinition),
) -> List(provider.ToolDefinition) {
  pure.tools_for(
    runtime.config.capabilities,
    pure.role_from_string(role),
    tools,
  )
}

fn record_llm_usage(
  runtime: types.Runtime,
  principal_id: String,
  call_id: String,
  provider_name: String,
  model: String,
  prompt_tokens: Int,
  cached_tokens: Int,
  completion_tokens: Int,
  ambiente ambiente: types.Ambiente,
) -> Nil {
  let price = model_price(runtime, model)
  let cost =
    pricing.cost_usd_cached(
      price,
      prompt_tokens,
      cached_tokens,
      completion_tokens,
    )
  let labels = [#("provider", provider_name), #("model", model)]
  record.count_by("llm_tokens_total", prompt_tokens, [
    #("kind", "prompt"),
    ..labels
  ])
  record.count_by("llm_cached_tokens_total", cached_tokens, labels)
  record.count_by("llm_tokens_total", completion_tokens, [
    #("kind", "completion"),
    ..labels
  ])
  // Counters are integers: cost in millionths of a dollar.
  record.count_by(
    "llm_cost_usd_micros_total",
    float.round(cost *. 1_000_000.0),
    labels,
  )
  case
    ledger_actor.try_record_llm_call(
      live_ledger(runtime, ambiente:),
      principal_id,
      provider_name,
      model,
      prompt_tokens,
      cached_tokens,
      completion_tokens,
      cost,
      call_id,
    )
  {
    Ok(_) -> Nil
    Error(_) ->
      retry_llm_usage(
        runtime,
        principal_id,
        call_id,
        provider_name,
        model,
        prompt_tokens,
        cached_tokens,
        completion_tokens,
        cost,
        0,
        ambiente:,
      )
  }

  budget_actor.record_consumption(
    runtime.budget,
    principal_id,
    budget_types.BudgetTokens,
    prompt_tokens + completion_tokens,
  )
  maybe_budget_alert(runtime, principal_id)
  maybe_instance_alert(runtime)
  Nil
}

fn record_unconfirmed_llm_usage(
  runtime: types.Runtime,
  principal_id: String,
  call_id: String,
  provider_name: String,
  model: String,
  prompt_tokens: Int,
  ambiente ambiente: types.Ambiente,
) -> Nil {
  let completion_tokens = runtime.config.instance_budget.reserve_output_tokens
  let price = model_price(runtime, model)
  let cost = pricing.cost_usd(price, prompt_tokens, completion_tokens)
  let unconfirmed_id = call_id <> ":unconfirmed"
  // The reservation belongs to the failed attempt id; release it before
  // recording the estimated cost under the unconfirmed id.
  ledger_actor.release_reservation(live_ledger(runtime, ambiente:), call_id)
  let result =
    ledger_actor.try_record_llm_usage_with_call_id(
      live_ledger(runtime, ambiente:),
      principal_id,
      provider_name,
      model,
      prompt_tokens,
      completion_tokens,
      cost,
      unconfirmed_id,
    )
  case result {
    Ok(_) ->
      audit_action(
        runtime,
        principal_id,
        "llm_usage_unconfirmed",
        "llm_usage",
        audit_types.AuditSuccess,
        "estimated cost_usd=" <> float_to_string(cost),
      )
    Error(_) -> {
      audit_action(
        runtime,
        principal_id,
        "llm_usage_unconfirmed",
        "llm_usage",
        audit_types.AuditFailure,
        "estimated cost_usd=" <> float_to_string(cost),
      )
      retry_llm_usage(
        runtime,
        principal_id,
        unconfirmed_id,
        provider_name,
        model,
        prompt_tokens,
        0,
        completion_tokens,
        cost,
        0,
        ambiente:,
      )
    }
  }
}

const usage_retry_delays = [1000, 5000, 30_000]

fn retry_llm_usage(
  runtime: types.Runtime,
  principal_id: String,
  call_id: String,
  provider_name: String,
  model: String,
  prompt_tokens: Int,
  cached_tokens: Int,
  completion_tokens: Int,
  cost: Float,
  attempt: Int,
  ambiente ambiente: types.Ambiente,
) -> Nil {
  case list.drop(usage_retry_delays, attempt) {
    [] -> {
      ledger_actor.release_reservation(live_ledger(runtime, ambiente:), call_id)
      audit_action(
        runtime,
        principal_id,
        "ledger_write_lost",
        "llm_usage",
        audit_types.AuditFailure,
        "cost_usd=" <> float_to_string(cost),
      )
      fail_closed_alert(runtime, "ledger")
    }
    [delay, ..] -> {
      let _ =
        process.spawn_unlinked(fn() {
          process.sleep(delay)
          case
            ledger_actor.try_record_llm_call(
              live_ledger(runtime, ambiente:),
              principal_id,
              provider_name,
              model,
              prompt_tokens,
              cached_tokens,
              completion_tokens,
              cost,
              call_id,
            )
          {
            Ok(_) -> Nil
            Error(_) ->
              retry_llm_usage(
                runtime,
                principal_id,
                call_id,
                provider_name,
                model,
                prompt_tokens,
                cached_tokens,
                completion_tokens,
                cost,
                attempt + 1,
                ambiente:,
              )
          }
        })
      Nil
    }
  }
}

fn live_ledger(
  runtime: types.Runtime,
  ambiente ambiente: types.Ambiente,
) -> ledger_actor.ResourceLedger {
  case ambiente.ledger() {
    Some(ledger) -> ledger
    None -> runtime.ledger
  }
}

fn model_prices(
  models: dict.Dict(String, config.PricingEntry),
) -> dict.Dict(String, pricing.Price) {
  models
  |> dict.to_list
  |> list.map(fn(entry) {
    let #(name, price) = entry
    #(
      name,
      pricing.Price(
        input_per_mtok: price.input_per_mtok,
        output_per_mtok: price.output_per_mtok,
        cached_input_per_mtok: price.cached_input_per_mtok,
      ),
    )
  })
  |> dict.from_list
}

// ============================================================================
// Alerts and audits
// ============================================================================

fn maybe_budget_alert(runtime: types.Runtime, principal_id: String) -> Nil {
  let role = case access_actor.check(runtime.access, principal_id) {
    access_types.Allowed(role) -> role
    access_types.Denied -> access_types.Member
  }
  let role_config = pure.role_budget_config(runtime.config.role_budgets, role)
  let limit = role_config.tokens_per_hour
  case limit > 0 {
    False -> Nil
    True -> {
      let consumed =
        budget_actor.get_consumption(
          runtime.budget,
          principal_id,
          budget_types.BudgetTokens,
        )
      case consumed * 100 / limit >= 80 {
        True -> {
          let text = pure.budget_alert_text(principal_id)
          dispatch_alert(runtime, alerts_pure.Budget80, principal_id, text)
        }
        False -> Nil
      }
    }
  }
}

fn maybe_instance_alert(runtime: types.Runtime) -> Nil {
  let cap = runtime.config.instance_budget.daily_usd
  case cap <=. 0.0 {
    True -> Nil
    False -> {
      let spend = result.unwrap(daily_spend(runtime), 0.0)
      let percent = instance_pure.percentage(spend, cap)
      case percent >=. 100.0 {
        True ->
          dispatch_alert(
            runtime,
            alerts_pure.Instance100,
            "instance",
            pure.instance_alert_text(100, cap),
          )
        False ->
          case percent >=. 80.0 {
            True ->
              dispatch_alert(
                runtime,
                alerts_pure.Instance80,
                "instance",
                pure.instance_alert_text(80, cap),
              )
            False -> Nil
          }
      }
    }
  }
}

fn maybe_abuse_alert(runtime: types.Runtime, subject: String, now: Int) -> Nil {
  case alerts_actor.record_denial(runtime.alerts, subject, now) {
    True ->
      dispatch_alert(
        runtime,
        alerts_pure.Abuse,
        subject,
        pure.abuse_alert_text(subject),
      )
    False -> Nil
  }
}

pub fn fail_closed_alert(runtime: types.Runtime, component: String) -> Nil {
  dispatch_alert(
    runtime,
    alerts_pure.FailClosed,
    component,
    pure.fail_closed_alert_text(component),
  )
}

/// Tell the admins a channel is down: its account was logged out or
/// suspended. One alert per channel and reason within the dedup window.
pub fn channel_down_alert(
  runtime: types.Runtime,
  channel: String,
  reason: String,
  text: String,
) -> Nil {
  // Never through the channel that fell (PRD-A, A-12): admins whose
  // identity is on it are skipped, and the log says when nobody is left.
  let elsewhere = fn(admin: String) {
    case principal.parse(admin) {
      Ok(parsed) -> parsed.channel != channel
      Error(Nil) -> False
    }
  }
  dispatch_alert_to(
    runtime,
    alerts_pure.ChannelDown,
    channel <> ":" <> reason,
    text,
    elsewhere,
  )
}

/// `/parear` (admins): a new pairing code for the WhatsApp account.
fn pairing_reply() -> String {
  case pairing.request("whatsapp") {
    Ok(code) -> pairing.whatsapp_instructions(code)
    Error(why) -> "Não consegui pedir o código de pareamento: " <> why <> "."
  }
}

fn dispatch_alert(
  runtime: types.Runtime,
  kind: alerts_pure.GroupAlertKind,
  subject: String,
  text: String,
) -> Nil {
  dispatch_alert_to(runtime, kind, subject, text, fn(_) { True })
}

fn dispatch_alert_to(
  runtime: types.Runtime,
  kind: alerts_pure.GroupAlertKind,
  subject: String,
  text: String,
  reachable: fn(String) -> Bool,
) -> Nil {
  case alerts_actor.take(runtime.alerts, kind, subject, runtime.clock()) {
    False -> Nil
    True ->
      case access_actor.try_list_admins(runtime.access) {
        Ok([]) ->
          io.println(
            "warn: alert dropped because no effective admins are configured",
          )
        Ok(admins) ->
          case list.filter(admins, reachable) {
            [] ->
              io.println(
                "warn: alert dropped because no admin is reachable on another channel",
              )
            reached ->
              list.each(reached, fn(admin) { runtime.send_alert(admin, text) })
          }
        Error(_) -> {
          io.println("warn: alert dropped because access is unavailable")
          audit_action(
            runtime,
            "system",
            "alert_dropped",
            subject,
            audit_types.AuditFailure,
            "access unavailable",
          )
        }
      }
  }
}

// ============================================================================
// Linking channels (PRD-I, I-02)
// ============================================================================

/// The answer to `/vincular` and `/desvincular`. `identity` is the sender
/// on this channel; `person` its canonical identity. Redeeming a code is the
/// one command a sender without access may give: it is how access arrives.
fn link_command(
  runtime: types.Runtime,
  identity: String,
  person: String,
  is_private: Bool,
  content: String,
  now: Int,
) -> Option(String) {
  case linking.parse(content) {
    None -> None
    Some(linking.Redeem(code)) ->
      Some(redeem_link(runtime, identity, code, is_private, now))
    Some(command) ->
      case access_actor.try_check(runtime.access, person) {
        Ok(access_types.Allowed(_)) ->
          Some(case command {
            linking.Issue -> issue_link(person, is_private, now)
            linking.Unlink(target) ->
              unlink(runtime, identity, person, target, now)
            linking.Redeem(_) -> ""
          })
        // Without access the usual gate answers.
        _ -> None
      }
  }
}

fn issue_link(person: String, is_private: Bool, now: Int) -> String {
  case is_private {
    False ->
      "Mande /vincular no nosso privado: o código não pode aparecer num grupo."
    True -> {
      let code = linking.issue(person, now)
      "Seu código: "
      <> code
      <> "\nNo outro app, me mande /vincular "
      <> code
      <> " em até 10 minutos, no privado. Depois disso, é a mesma conversa nos dois."
    }
  }
}

fn redeem_link(
  runtime: types.Runtime,
  identity: String,
  code: String,
  is_private: Bool,
  now: Int,
) -> String {
  let data_dir = runtime.config.data_dir
  let already_person = aliases.aliases_of(identity) != []
  let has_agent =
    file_exists(agent_identity.agent_dir(data_dir, identity))
    |> result.unwrap(False)
  case is_private, aliases.resolve(identity) != identity {
    False, _ -> "Mande o código no nosso privado."
    True, True -> "Este app já está ligado a você."
    True, False ->
      case already_person, has_agent {
        True, _ ->
          "Outros apps já estão ligados a este. Gere o código aqui, com /vincular, e use no outro app."
        False, True ->
          "Neste app você já tem uma agente sua, e juntar duas agentes ainda não é possível."
        False, False ->
          case linking.redeem(identity, code, now) {
            Error(linking.TooManyTries) ->
              "Muitas tentativas erradas. Tente de novo daqui a uma hora."
            Error(linking.InvalidCode) ->
              "Código inválido ou vencido. Gere outro com /vincular no app em que já conversamos."
            Ok(person) -> {
              let channel = channel_of(identity)
              case aliases.link(data_dir, identity, person, channel, now) {
                Error(_) ->
                  "Não consegui ligar os dois apps agora. Tente de novo."
                Ok(Nil) -> {
                  audit_action(
                    runtime,
                    person,
                    "identity_link",
                    identity,
                    audit_types.AuditSuccess,
                    "channel=" <> channel,
                  )
                  runtime.send_alert(
                    person,
                    identity
                      <> " foi ligado a você agora. Se não foi você, mande /desvincular aqui.",
                  )
                  "Pronto: agora é a mesma conversa aqui e no "
                  <> channel_of(person)
                  <> "."
                }
              }
            }
          }
      }
  }
}

fn unlink(
  runtime: types.Runtime,
  identity: String,
  person: String,
  target: Option(String),
  now: Int,
) -> String {
  let data_dir = runtime.config.data_dir
  case identity == person, target {
    // On a linked channel: this channel leaves the person.
    False, _ -> {
      let _ = aliases.unlink(data_dir, identity)
      audit_unlink(runtime, person, identity, now)
      "Desliguei este app de você. Daqui pra frente, aqui não é mais a mesma conversa."
    }
    True, None ->
      case aliases.aliases_of(person) {
        [] -> "Nenhum outro app está ligado a você."
        linked ->
          "Ligados a você: "
          <> string.join(linked, ", ")
          <> ".\nPara desligar um, mande /desvincular seguido dele."
      }
    True, Some(alias) ->
      case list.contains(aliases.aliases_of(person), alias) {
        False -> "Esse app não está ligado a você."
        True -> {
          let _ = aliases.unlink(data_dir, alias)
          audit_unlink(runtime, person, alias, now)
          "Desliguei " <> alias <> "."
        }
      }
  }
}

fn audit_unlink(
  runtime: types.Runtime,
  person: String,
  alias: String,
  _now: Int,
) -> Nil {
  audit_action(
    runtime,
    person,
    "identity_unlink",
    alias,
    audit_types.AuditSuccess,
    "channel=" <> channel_of(alias),
  )
}

fn channel_of(identity: String) -> String {
  case principal.parse(identity) {
    Ok(parsed) -> parsed.channel
    Error(Nil) -> identity
  }
}

@external(erlang, "supernova_file_system_ffi", "file_exists")
fn file_exists(path: String) -> Result(Bool, Nil)

fn audit_denied(
  runtime: types.Runtime,
  agent_id: String,
  action: String,
  target: String,
  now: Int,
) -> Nil {
  let entry =
    audit_types.denied_entry(now, agent_id, action, target, "policy denied")
  audit_actor.log_entry(runtime.audit, entry)
}

fn audit_action(
  runtime: types.Runtime,
  agent_id: String,
  action: String,
  target: String,
  result: audit_types.AuditResult,
  details: String,
) -> Nil {
  let entry =
    audit_types.AuditEntry(
      timestamp: runtime.clock(),
      agent_id: agent_id,
      operation: action,
      target: target,
      result: result,
      details: details,
    )
  audit_actor.log_entry(runtime.audit, entry)
}

fn audit_command(
  runtime: types.Runtime,
  principal_id: String,
  command: access_types.Command,
) -> Nil {
  let #(action, target) = case command {
    access_types.ListAccess -> #("acesso_listar", "access")
    access_types.AddAccess(target, _) -> #("acesso_adicionar", target)
    access_types.RemoveAccess(target) -> #("acesso_remover", target)
    access_types.AddChat(target) -> #("acesso_chat_adicionar", target)
    access_types.RemoveChat(target) -> #("acesso_chat_remover", target)
    access_types.ListChats -> #("acesso_chat_listar", "access")
    // The code itself is never written down.
    access_types.IssueCode(role) -> #("acesso_codigo", pure.role_name(role))
  }
  audit_action(
    runtime,
    principal_id,
    action,
    target,
    audit_types.AuditSuccess,
    "ok",
  )
}

fn float_to_string(value: Float) -> String {
  float.to_string(value)
}
