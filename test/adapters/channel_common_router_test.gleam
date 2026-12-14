import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleeunit
import gleeunit/should
import supernova/adapters/channel_common_router as router
import supernova/casca/closed_group_global
import supernova/channel/port
import supernova/config
import supernova/core/executor
import supernova/core/session/supervisor as session_supervisor
import supernova/llm/provider
import test_workspace

pub fn main() {
  gleeunit.main()
}

fn default_llm_config() -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "mock",
    api_key: None,
    base_url: None,
    default_model: "mock-model",
  )
}

fn resolve_session_id(channel_id: String, user_id: String) -> String {
  channel_id <> ":" <> user_id
}

fn message(
  channel: String,
  channel_id: String,
  user_id: String,
  content: String,
  is_bot: Bool,
) -> port.ChannelMessage {
  port.ChannelMessage(
    id: "msg-" <> user_id,
    channel: channel,
    channel_id: channel_id,
    user_id: user_id,
    username: "user-" <> user_id,
    content: content,
    is_bot: is_bot,
    reply_to_id: None,
  )
}

fn interaction(
  channel: String,
  channel_id: String,
  user_id: String,
  action_id: String,
  values: List(String),
  source_message_id: option.Option(String),
  is_bot: Bool,
) -> port.ChannelInteractionMessage {
  port.ChannelInteractionMessage(
    channel: channel,
    channel_id: channel_id,
    user_id: user_id,
    username: "user-" <> user_id,
    is_bot: is_bot,
    event: port.ChannelInteractionEvent(
      id: "interaction-" <> user_id,
      action_id: action_id,
      values: values,
      source_message_id: source_message_id,
    ),
  )
}

pub fn new_interactive_state_starts_empty_test() {
  let state = router.new_interactive_state()
  router.is_empty_for(state, "telegram:1:1", "telegram:1") |> should.be_true()
}

pub fn handle_inbound_start_and_status_commands_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()
  let #(state1, start_result) =
    router.handle_inbound(
      "discord",
      port.inbound_message(message("discord", "c-10", "u-10", "/start", False)),
      cfg,
      state0,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case start_result {
    Ok(reply) ->
      string.contains(reply.content, "Session bootstrapped.")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(_, status_result) =
    router.handle_inbound(
      "discord",
      port.inbound_message(message("discord", "c-10", "u-10", "/status", False)),
      cfg,
      state1,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case status_result {
    Ok(reply) -> {
      string.contains(reply.content, "Sessão: pronta")
      |> should.equal(True)
      string.contains(reply.content, "Provedor: Mock") |> should.equal(True)
      string.contains(reply.content, "Modelo: mock-model")
      |> should.equal(True)
    }
    Error(_) -> should.fail()
  }
}

pub fn handle_inbound_model_command_supported_and_fallback_channels_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state = router.new_interactive_state()

  let #(_, discord_result) =
    router.handle_inbound(
      "discord",
      port.inbound_message(message("discord", "c-20", "u-20", "/model", False)),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  case discord_result {
    Ok(reply) ->
      case reply.interactive {
        Some(_) -> Nil
        None -> should.fail()
      }
    Error(_) -> should.fail()
  }

  let #(_, matrix_result) =
    router.handle_inbound(
      "matrix",
      port.inbound_message(message("matrix", "c-21", "u-21", "/model", False)),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  case matrix_result {
    Ok(reply) ->
      string.contains(reply.content, "Para trocar: /model <modelo>")
      |> should.equal(True)
    Error(_) -> should.fail()
  }
}

pub fn handle_inbound_interaction_rejects_unsupported_channel_and_action_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state = router.new_interactive_state()

  let #(_, unsupported_channel_result) =
    router.handle_inbound(
      "matrix",
      port.inbound_interaction(interaction(
        "matrix",
        "c-50",
        "u-50",
        "picker_model_select",
        ["mock|mock-model"],
        None,
        False,
      )),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  case unsupported_channel_result {
    Error(port.UnsupportedInteraction(reason)) ->
      string.contains(reason, "not supported for channel: matrix")
      |> should.equal(True)
    _ -> should.fail()
  }

  let #(_, unsupported_action_result) =
    router.handle_inbound(
      "discord",
      port.inbound_interaction(interaction(
        "discord",
        "c-51",
        "u-51",
        "unknown_action",
        [],
        None,
        False,
      )),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  case unsupported_action_result {
    Error(port.UnsupportedInteraction(reason)) ->
      string.contains(reason, "Unsupported interaction action: unknown_action")
      |> should.equal(True)
    _ -> should.fail()
  }
}

pub fn handle_inbound_for_handler_returns_immediate_and_stream_results_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()
  let stream_events = process.new_subject()

  let #(_, immediate_result) =
    router.handle_inbound_for_handler(
      "discord",
      port.inbound_message(message("discord", "c-60", "u-60", "/ping", False)),
      cfg,
      state0,
      resolve_session_id,
      stream_events,
      ambiente: closed_group_global.ambiente(),
    )
  case immediate_result {
    Ok(port.ImmediateReply(reply)) -> reply.content |> should.equal("pong")
    _ -> should.fail()
  }

  let #(_, stream_result) =
    router.handle_inbound_for_handler(
      "discord",
      port.inbound_message(message("discord", "c-61", "u-61", "hello", False)),
      cfg,
      state0,
      resolve_session_id,
      stream_events,
      ambiente: closed_group_global.ambiente(),
    )
  case stream_result {
    Ok(port.StreamReply(base_reply)) -> {
      base_reply.typing |> should.equal(True)
      base_reply.content |> should.equal("")
      drain_stream_until_done(stream_events)
    }
    _ -> should.fail()
  }
}

fn drain_stream_until_done(events: process.Subject(port.ChannelStreamEvent)) {
  case process.receive(events, within: 1000) {
    Ok(port.StreamUpdate(_)) | Ok(port.StreamToolRound(_)) ->
      drain_stream_until_done(events)
    Ok(port.StreamComplete(_)) -> process.sleep(20)
    Ok(port.StreamFailure(_)) -> process.sleep(20)
    Error(_) -> should.fail()
  }
}

pub fn handle_inbound_with_session_supervisor_wrappers_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let assert Ok(supervisor) = session_supervisor.start()
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()
  let stream_events = process.new_subject()

  let #(state1, reply_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message("discord", "c-70", "u-70", "/status", False)),
      cfg,
      state0,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case reply_result {
    Ok(reply) ->
      string.contains(reply.content, "Provedor:") |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(_, handler_result) =
    router.handle_inbound_with_session_supervisor_for_handler(
      "discord",
      port.inbound_message(message("discord", "c-70", "u-70", "/help", False)),
      cfg,
      state1,
      resolve_session_id,
      supervisor,
      stream_events,
      ambiente: closed_group_global.ambiente(),
    )
  case handler_result {
    Ok(port.ImmediateReply(reply)) ->
      string.contains(reply.content, "Supernova AI Agent Framework")
      |> should.equal(True)
    _ -> should.fail()
  }

  session_supervisor.stop(supervisor)
}

pub fn handle_inbound_ignores_bot_and_empty_message_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state = router.new_interactive_state()

  let #(_, bot_result) =
    router.handle_inbound(
      "discord",
      port.inbound_message(message("discord", "c-80", "u-80", "hello", True)),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  bot_result |> should.equal(Error(port.Ignored(reason: "bot message")))

  let #(_, empty_result) =
    router.handle_inbound(
      "discord",
      port.inbound_message(message("discord", "c-81", "u-81", "", False)),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  empty_result |> should.equal(Error(port.Ignored(reason: "empty content")))
}

pub fn handle_inbound_interaction_mismatch_and_bot_filters_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state = router.new_interactive_state()

  let #(_, mismatch_result) =
    router.handle_inbound(
      "discord",
      port.inbound_interaction(interaction(
        "telegram",
        "c-90",
        "u-90",
        "picker_model_select",
        ["mock|mock-model"],
        None,
        False,
      )),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  mismatch_result
  |> should.equal(Error(port.Ignored(reason: "channel mismatch: telegram")))

  let #(_, bot_result) =
    router.handle_inbound(
      "discord",
      port.inbound_interaction(interaction(
        "discord",
        "c-91",
        "u-91",
        "picker_model_select",
        ["mock|mock-model"],
        None,
        True,
      )),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )
  bot_result |> should.equal(Error(port.Ignored(reason: "bot message")))
}

pub fn handle_inbound_bootstrap_progression_with_reset_identity_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let assert Ok(supervisor) = session_supervisor.start()
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()

  let #(state1, reset_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "/reset-identity",
        False,
      )),
      cfg,
      state0,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case reset_result {
    Ok(reply) ->
      string.contains(reply.content, "Como você quer me chamar?")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(state2, soul_question_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "Nova",
        False,
      )),
      cfg,
      state1,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case soul_question_result {
    Ok(reply) ->
      string.contains(reply.content, "personalidade você quer")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(state3, style_question_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "Técnica e direta",
        False,
      )),
      cfg,
      state2,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case style_question_result {
    Ok(reply) ->
      string.contains(reply.content, "prefere que eu me comunique")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(state4, user_question_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "Respostas curtas",
        False,
      )),
      cfg,
      state3,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case user_question_result {
    Ok(reply) ->
      string.contains(reply.content, "devo te chamar") |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(state5, completed_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "Micelio",
        False,
      )),
      cfg,
      state4,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case completed_result {
    Ok(reply) ->
      string.contains(reply.content, "Pronto! Sou Nova") |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(_, status_result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-100",
        "u-bootstrap-100",
        "/status",
        False,
      )),
      cfg,
      state5,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )
  case status_result {
    Ok(reply) ->
      string.contains(reply.content, "Sessão: pronta")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  session_supervisor.stop(supervisor)
}

pub fn handle_inbound_can_skip_bootstrap_with_bracket_prefix_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let assert Ok(supervisor) = session_supervisor.start()
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()

  let #(state1, _) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-101",
        "u-bootstrap-101",
        "/reset-identity",
        False,
      )),
      cfg,
      state0,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )

  let #(_, result) =
    router.handle_inbound_with_session_supervisor(
      "discord",
      port.inbound_message(message(
        "discord",
        "c-101",
        "u-bootstrap-101",
        "[skip-bootstrap]",
        False,
      )),
      cfg,
      state1,
      resolve_session_id,
      supervisor,
      ambiente: closed_group_global.ambiente(),
    )

  case result {
    Ok(reply) -> reply.content |> should.equal("Mock response")
    Error(_) -> should.fail()
  }

  session_supervisor.stop(supervisor)
}

pub fn handle_inbound_commands_and_reasoning_shortcuts_toggle_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state0 = router.new_interactive_state()

  let #(state1, commands_result) =
    router.handle_inbound(
      "telegram",
      port.inbound_message(message(
        "telegram",
        "c-110",
        "u-110",
        "commands",
        False,
      )),
      cfg,
      state0,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case commands_result {
    Ok(reply) ->
      string.contains(reply.content, "Available Commands")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(state2, reasoning_on_result) =
    router.handle_inbound(
      "telegram",
      port.inbound_message(message(
        "telegram",
        "c-110",
        "u-110",
        "reasoning",
        False,
      )),
      cfg,
      state1,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case reasoning_on_result {
    Ok(reply) ->
      string.contains(reply.content, "Estado atual: on.")
      |> should.equal(True)
    Error(_) -> should.fail()
  }

  let #(_, reasoning_off_result) =
    router.handle_inbound(
      "telegram",
      port.inbound_message(message(
        "telegram",
        "c-110",
        "u-110",
        "reasoning",
        False,
      )),
      cfg,
      state2,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case reasoning_off_result {
    Ok(reply) ->
      string.contains(reply.content, "Estado atual: off.")
      |> should.equal(True)
    Error(_) -> should.fail()
  }
}

pub fn handle_inbound_models_alias_returns_interactive_for_slack_test() {
  use _ <- test_workspace.with_isolated_workspace("common-router")
  let cfg = default_llm_config()
  let state = router.new_interactive_state()

  let #(_, result) =
    router.handle_inbound(
      "slack",
      port.inbound_message(message("slack", "c-111", "u-111", "/models", False)),
      cfg,
      state,
      resolve_session_id,
      ambiente: closed_group_global.ambiente(),
    )

  case result {
    Ok(reply) -> {
      string.contains(reply.content, "Em uso: Mock / mock-model")
      |> should.equal(True)
      // One provider configured: no provider buttons, only its models.
      case reply.interactive {
        Some(interactive) ->
          interactive.blocks |> list.length |> should.equal(2)
        None -> should.fail()
      }
    }
    Error(_) -> should.fail()
  }
}

pub fn workspace_root_defaults_to_workspaces_and_respects_env_test() {
  let previous = test_workspace.get_workspace_root()
  test_workspace.reset_workspace_root()
  router.workspace_root() |> should.equal("workspaces")

  test_workspace.set_workspace_root("/tmp/custom-workspaces/")
  router.workspace_root() |> should.equal("/tmp/custom-workspaces")

  case previous {
    Ok(old) -> test_workspace.set_workspace_root(old)
    Error(_) -> test_workspace.reset_workspace_root()
  }
}

/// PRD-E, E-04: without the closed-group context, production refuses the
/// turn instead of running raw tools; development still runs it.
pub fn an_ungoverned_turn_is_refused_in_production_test() {
  router.ungoverned_turn(True, fn() { panic as "must not run" })
  |> should.equal(
    Error(executor.PolicyDenied("kernel policy unavailable for this turn")),
  )
  router.ungoverned_turn(False, fn() {
    Error(executor.MaxDepthExceeded(depth: 0))
  })
  |> should.equal(Error(executor.MaxDepthExceeded(depth: 0)))
}

// PRD-T, T-02: the fixed part in the system, the changing part at the end.

fn turn_at(
  now_line: String,
  state_block: String,
) -> List(provider.ChatMessage) {
  router.closed_turn_messages(
    "núcleo e orientação",
    router.turn_context_block(now_line, state_block),
    [
      provider.user_message("Oi"),
      provider.assistant_message("Olá!"),
      provider.user_message("Que horas são?"),
    ],
  )
}

pub fn the_system_does_not_change_with_the_hour_and_mood_test() {
  let first = turn_at("Agora: sábado, 22:10", "Humor: calma")
  let second = turn_at("Agora: sábado, 22:11", "Humor: animada")
  let assert [system_1, ..] = first
  let assert [system_2, ..] = second
  system_1.role |> should.equal("system")
  system_1 |> should.equal(system_2)
  string.contains(system_1.content, "Agora:") |> should.be_false
  string.contains(system_1.content, "Humor:") |> should.be_false
}

pub fn the_hour_and_mood_go_at_the_end_of_the_current_message_test() {
  let messages = turn_at("Agora: sábado, 22:10", "Humor: calma")
  let assert Ok(last) = list.last(messages)
  last.role |> should.equal("user")
  string.starts_with(last.content, "Que horas são?") |> should.be_true
  string.contains(last.content, "Agora: sábado, 22:10") |> should.be_true
  string.contains(last.content, "Humor: calma") |> should.be_true
  string.contains(last.content, "<contexto do sistema>") |> should.be_true
}

pub fn the_history_keeps_no_context_block_test() {
  let messages = turn_at("Agora: sábado, 22:10", "Humor: calma")
  messages
  |> list.filter(fn(m) { m.content == "Oi" || m.content == "Olá!" })
  |> list.length
  |> should.equal(2)
}

pub fn each_turn_ends_with_the_fidelity_check_test() {
  let block = router.turn_context_block("Agora: sábado, 22:10", "Humor: calma")
  string.contains(block, "Antes de responder, confira:") |> should.be_true
  string.contains(block, "chamou a ferramenta para isso neste turno")
  |> should.be_true
  string.contains(
    block,
    "Não cite combinados, lembranças, horários ou contagens",
  )
  |> should.be_true
  string.ends_with(block, "</contexto do sistema>") |> should.be_true
}

// --- /capacidades (PRD-extensoes, E5-01) -----------------------------------

fn trecho(text: String, needle: String) -> Bool {
  string.contains(text, needle)
}

fn telegram_on_token(token: Option(String)) -> config.Config {
  let base = config.default_config()
  config.Config(
    ..base,
    telegram: config.TelegramConfig(
      ..base.telegram,
      enabled: True,
      token: token,
    ),
  )
}

// The switch is not the whole answer: a channel switched on without its token
// names the field, and one with the token is operacional.
pub fn capabilities_say_which_field_a_switched_on_channel_is_missing_test() {
  let sem_token =
    router.capabilities_text(
      telegram_on_token(None),
      "telegram",
      config.default_capabilities_config().member,
      "membro",
    )
  trecho(sem_token, "- telegram: falta token") |> should.be_true()

  let com_token =
    router.capabilities_text(
      telegram_on_token(Some("123:abc")),
      "telegram",
      config.default_capabilities_config().member,
      "membro",
    )
  trecho(com_token, "- telegram: operacional") |> should.be_true()
}

// Someone talking through a channel the catalogue does not know: the matrix
// has to say so instead of leaving the line out.
pub fn capabilities_name_the_channel_the_catalogue_does_not_know_test() {
  let text =
    router.capabilities_text(
      config.default_config(),
      "chat_novo",
      config.default_capabilities_config().member,
      "membro",
    )
  trecho(text, "- chat_novo: sem adaptador") |> should.be_true()
}

// The same tools, answered per role: the member sees the denial on the tool
// that is denied, the admin sees it free.
pub fn capabilities_answer_the_tools_by_role_test() {
  let cfg = config.default_config()
  let membro =
    router.capabilities_text(
      cfg,
      "telegram",
      config.default_capabilities_config().member,
      "membro",
    )
  let admin =
    router.capabilities_text(
      cfg,
      "telegram",
      config.default_capabilities_config().admin,
      "admin",
    )

  trecho(membro, "Ferramentas (membro)") |> should.be_true()
  trecho(membro, "- safe_shell: negada") |> should.be_true()
  trecho(membro, "- file_system: liberada") |> should.be_true()
  trecho(admin, "- safe_shell: liberada") |> should.be_true()

  // The text with a real secret in the configuration: the field is named, the
  // value never is. Built from a config that carries one, so the assertion can
  // fail.
  let com_segredo =
    router.capabilities_text(
      telegram_on_token(Some("123:abc")),
      "telegram",
      config.default_capabilities_config().member,
      "membro",
    )
  trecho(com_segredo, "123:abc") |> should.be_false()
  trecho(com_segredo, "- telegram: operacional") |> should.be_true()
}

// A member reads the channel they are talking on, not the state of the
// deployment: which other channels are switched on, and which secret each one
// misses, is not theirs to see (RFC-extensoes, E5-01).
pub fn capabilities_hide_the_other_channels_from_a_member_test() {
  let cfg = config.default_config()
  let membro =
    router.capabilities_text(
      cfg,
      "telegram",
      config.default_capabilities_config().member,
      "membro",
    )
  let admin =
    router.capabilities_text(
      cfg,
      "telegram",
      config.default_capabilities_config().admin,
      "admin",
    )

  trecho(membro, "- telegram:") |> should.be_true()
  trecho(membro, "whatsapp") |> should.be_false()
  trecho(membro, "SUPERNOVA_WHATSAPP") |> should.be_false()

  trecho(admin, "- whatsapp:") |> should.be_true()
  trecho(admin, "- matrix:") |> should.be_true()
}
