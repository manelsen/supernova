//// The decisions of a session: what a message changes in its state and what
//// has to be written to disk. The reads (the clock, the stored
//// conversation) happen in the actor and arrive here as arguments; the
//// effects leave as data in an `Effect`.

import gleam/list
import gleam/option.{type Option, None, Some}
import supernova/core/session/history_store.{
  type HistoryStore, type StoredMessage, StoredMessage,
}
import supernova/core/session/server/types.{
  type ChatMessage, type Effect, type SessionPreferences, type SessionState,
  ChatMessage, Idle, Normal, SessionPreferences, SessionState, WriteConversation,
}
import supernova/llm/provider

/// The preferences a session starts with: the configured model, no thinking,
/// pt-BR and a normal length.
pub fn default_preferences() -> SessionPreferences {
  SessionPreferences(
    model_override: None,
    thinking_enabled: False,
    reasoning_visible: False,
    language: "pt-BR",
    response_length: Normal,
  )
}

/// The state a new session starts in: nothing chosen, nothing read.
pub fn initial_state(
  session_id: String,
  store: Option(HistoryStore),
  history: List(ChatMessage),
) -> SessionState {
  SessionState(
    session_id: session_id,
    status: Idle,
    history: history,
    model_override: None,
    llm_config_override: None,
    preferences: default_preferences(),
    store: store,
    loaded: False,
    last_user_at: None,
  )
}

// ============================================================================
// The conversation that survives a restart
// ============================================================================

/// Whether the stored conversation still has to be read. A session reads it
/// on its first message, and only once: reading it again would duplicate the
/// conversation it already holds.
pub fn needs_load(state: SessionState) -> Bool {
  case state.loaded, state.store {
    True, _ | False, None -> False
    False, Some(_) -> True
  }
}

/// The state after reading the stored conversation: what was on disk comes
/// first, and the person's last message on disk dates the session only when
/// what it already holds does not.
pub fn with_loaded(
  state: SessionState,
  stored: List(StoredMessage),
) -> SessionState {
  let from_disk =
    list.map(stored, fn(message) {
      ChatMessage(role: message.role, content: message.content)
    })
  let stored_last =
    stored
    |> list.filter(fn(message) { message.role == "user" })
    |> list.last
    |> option.from_result
    |> option.map(fn(message) { message.at })
  SessionState(
    ..state,
    history: list.append(from_disk, state.history),
    loaded: True,
    last_user_at: case state.last_user_at {
      Some(_) -> state.last_user_at
      None -> stored_last
    },
  )
}

// ============================================================================
// The model the person picked
// ============================================================================

/// Choose a model. The full config travels with its new model, so the next
/// turn uses the provider the person picked and not the configured one; a
/// session with no config of its own only records the name.
pub fn set_model(state: SessionState, model: String) -> SessionState {
  let llm_config_override = case state.llm_config_override {
    Some(config) ->
      Some(provider.ProviderConfig(..config, default_model: model))
    None -> None
  }
  SessionState(
    ..state,
    model_override: Some(model),
    llm_config_override: llm_config_override,
    preferences: SessionPreferences(
      ..state.preferences,
      model_override: Some(model),
    ),
  )
}

/// Keep the whole config of the provider the person picked: its model is the
/// one the session shows from then on.
pub fn set_llm_config(
  state: SessionState,
  llm_config: provider.ProviderConfig,
) -> SessionState {
  SessionState(
    ..state,
    model_override: Some(llm_config.default_model),
    llm_config_override: Some(llm_config),
    preferences: SessionPreferences(
      ..state.preferences,
      model_override: Some(llm_config.default_model),
    ),
  )
}

/// Go back to the configured model: no override of model or config, and the
/// rest of the preferences untouched.
pub fn clear_overrides(state: SessionState) -> SessionState {
  SessionState(
    ..state,
    model_override: None,
    llm_config_override: None,
    preferences: SessionPreferences(..state.preferences, model_override: None),
  )
}

/// Replace the preferences. The model the person picked is not a preference
/// to be replaced along with them.
pub fn set_preferences(
  state: SessionState,
  preferences: SessionPreferences,
) -> SessionState {
  SessionState(..state, preferences: preferences)
}

// ============================================================================
// A turn
// ============================================================================

/// Add messages to the conversation. Only what the person said moves the
/// clock: the reply is written after the turn, so while the turn is built
/// this is still the previous message. With a store, the messages are also
/// returned to be written, with one time for all of them, and the
/// conversation is cut to the window the model sees.
pub fn add_messages(
  state: SessionState,
  messages: List(ChatMessage),
  now: Int,
) -> #(SessionState, List(Effect)) {
  let history = list.append(state.history, messages)
  let last_user_at = case
    list.any(messages, fn(message) { message.role == "user" })
  {
    True -> Some(now)
    False -> state.last_user_at
  }
  case state.store {
    None -> {
      let state =
        SessionState(..state, history: history, last_user_at: last_user_at)
      #(state, [])
    }
    Some(store) -> {
      let state =
        SessionState(
          ..state,
          history: cut(history, store.limit),
          last_user_at: last_user_at,
        )
      let to_write =
        list.map(messages, fn(message) {
          StoredMessage(role: message.role, content: message.content, at: now)
        })
      #(state, [
        WriteConversation(
          store: store,
          session_id: state.session_id,
          messages: to_write,
        ),
      ])
    }
  }
}

/// The window in blocks (PRD-T, T-03), opening with something the person
/// said.
fn cut(history: List(ChatMessage), limit: Int) -> List(ChatMessage) {
  history
  |> history_store.window(limit)
  |> list.drop_while(fn(message) { message.role != "user" })
}
