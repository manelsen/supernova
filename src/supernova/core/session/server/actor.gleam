//// Session Server — manages state for a single session.
////
//// Each session holds conversation history, status, and configuration.
//// The session server is an actor that processes messages asynchronously.
//// The types are in `session/server/types` and the decisions in
//// `session/server/pure`; this module keeps the state, reads the clock and
//// the stored conversation, and writes what a decision asked for.
////
//// ## Usage
////
//// ```gleam
//// let assert Ok(session) = server.new("user_123")
//// let status = server.get_status(session)
//// let assert Ok(Nil) = server.set_model(session, "gpt-4")
//// let assert Ok(Nil) = server.stop(session)
//// ```

import gleam/list
import gleam/option.{type Option}
import gleam/otp/actor
import gleam/result
import supernova/core/session/history_store.{type HistoryStore}
import supernova/core/session/server/pure
import supernova/core/session/server/types.{
  type ChatMessage, type Effect, type Session, type SessionMessage,
  type SessionPreferences, type SessionState, type SessionStatus, AppendMessages,
  ClearLLMConfig, ClearModel, GetHistory, GetLLMConfig, GetLastUserAt, GetModel,
  GetPreferences, GetSessionId, GetStatus, SetLLMConfig, SetModel,
  SetPreferences, Stop, WriteConversation,
}
import supernova/infra/safe_io
import supernova/llm/provider

// ============================================================================
// Actor Handler
// ============================================================================

/// Handle session messages.
fn handle_session_message(
  state: SessionState,
  message: SessionMessage,
) -> actor.Next(SessionState, SessionMessage) {
  let state = load_if_needed(state)
  case message {
    GetSessionId(reply_to) -> {
      actor.send(reply_to, state.session_id)
      actor.continue(state)
    }

    GetStatus(reply_to) -> {
      actor.send(reply_to, state.status)
      actor.continue(state)
    }

    GetHistory(reply_to) -> {
      actor.send(reply_to, state.history)
      actor.continue(state)
    }

    GetLastUserAt(reply_to) -> {
      actor.send(reply_to, state.last_user_at)
      actor.continue(state)
    }

    GetModel(reply_to) -> {
      actor.send(reply_to, state.model_override)
      actor.continue(state)
    }

    GetLLMConfig(reply_to) -> {
      actor.send(reply_to, state.llm_config_override)
      actor.continue(state)
    }

    GetPreferences(reply_to) -> {
      actor.send(reply_to, state.preferences)
      actor.continue(state)
    }

    SetModel(reply_to, model) -> {
      let new_state = pure.set_model(state, model)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    SetLLMConfig(reply_to, llm_config) -> {
      let new_state = pure.set_llm_config(state, llm_config)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    ClearModel(reply_to) -> {
      let new_state = pure.clear_overrides(state)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    ClearLLMConfig(reply_to) -> {
      let new_state = pure.clear_overrides(state)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    SetPreferences(reply_to, preferences) -> {
      let new_state = pure.set_preferences(state, preferences)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    AppendMessages(reply_to, messages) -> {
      let #(new_state, effects) = pure.add_messages(state, messages, now_ms())
      carry_out(effects)
      actor.send(reply_to, Ok(Nil))
      actor.continue(new_state)
    }

    Stop(reply_to) -> {
      actor.send(reply_to, Ok(Nil))
      actor.stop()
    }
  }
}

/// Read the stored conversation on the session's first message, if there is
/// one to read.
fn load_if_needed(state: SessionState) -> SessionState {
  case pure.needs_load(state), state.store {
    True, option.Some(store) ->
      pure.with_loaded(state, history_store.load(store, state.session_id))
    _, _ -> state
  }
}

/// Do what a decision asked for. A write that fails is logged and the turn
/// goes on with the conversation in memory.
fn carry_out(effects: List(Effect)) -> Nil {
  list.each(effects, fn(effect) {
    case effect {
      WriteConversation(store:, session_id:, messages:) ->
        history_store.append(store, session_id, messages)
        |> result.map_error(fn(reason) {
          safe_io.println(
            "warn: conversation not saved session="
            <> session_id
            <> " error="
            <> reason,
          )
        })
        |> result.unwrap(Nil)
    }
  })
}

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn now_ms() -> Int

// ============================================================================
// Public API
// ============================================================================

/// Create a new session with the given ID, kept only in memory.
///
/// Returns the session actor subject on success.
pub fn new(session_id: String) -> Result(Session, actor.StartError) {
  start_with(session_id, option.None, [])
}

/// Create a session whose conversation is kept in `store`: on its first
/// message it reads what the store holds for this session, so a restart
/// does not cut it.
pub fn new_with_store(
  session_id: String,
  store: HistoryStore,
) -> Result(Session, actor.StartError) {
  start_with(session_id, option.Some(store), [])
}

fn start_with(
  session_id: String,
  store: Option(HistoryStore),
  history: List(ChatMessage),
) -> Result(Session, actor.StartError) {
  pure.initial_state(session_id, store, history)
  |> actor.new
  |> actor.on_message(handle_session_message)
  |> actor.start
  |> result.map(fn(started) { started.data })
}

/// Get the session ID.
pub fn get_session_id(session: Session) -> String {
  actor.call(session, waiting: 5000, sending: GetSessionId)
}

/// Get the current session status.
pub fn get_status(session: Session) -> SessionStatus {
  actor.call(session, waiting: 5000, sending: GetStatus)
}

/// Get the conversation history.
pub fn get_history(session: Session) -> List(ChatMessage) {
  actor.call(session, waiting: 5000, sending: GetHistory)
}

/// When the person last wrote in this session (Unix ms), if they ever did.
pub fn last_user_at(session: Session) -> Option(Int) {
  actor.call(session, waiting: 5000, sending: GetLastUserAt)
}

/// Get the model override (if any).
pub fn get_model(session: Session) -> Option(String) {
  actor.call(session, waiting: 5000, sending: GetModel)
}

/// Get the persisted LLM config override (if any).
pub fn get_llm_config(session: Session) -> Option(provider.ProviderConfig) {
  actor.call(session, waiting: 5000, sending: GetLLMConfig)
}

/// Get session preferences.
pub fn get_preferences(session: Session) -> SessionPreferences {
  actor.call(session, waiting: 5000, sending: GetPreferences)
}

/// Set the model override.
pub fn set_model(session: Session, model: String) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: SetModel(_, model))
}

/// Set the persisted LLM config override.
pub fn set_llm_config(
  session: Session,
  llm_config: provider.ProviderConfig,
) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: SetLLMConfig(_, llm_config))
}

/// Replace session preferences.
pub fn set_preferences(
  session: Session,
  preferences: SessionPreferences,
) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: SetPreferences(_, preferences))
}

/// Clear the model override.
pub fn clear_model(session: Session) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: ClearModel)
}

/// Clear the persisted LLM config override.
pub fn clear_llm_config(session: Session) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: ClearLLMConfig)
}

/// Append one or more messages to the session history.
pub fn append_messages(
  session: Session,
  messages: List(ChatMessage),
) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: AppendMessages(_, messages))
}

/// Stop the session.
pub fn stop(session: Session) -> Result(Nil, Nil) {
  actor.call(session, waiting: 5000, sending: Stop)
}
