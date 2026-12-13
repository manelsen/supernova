//// What a session is: its status, the conversation it keeps, the preferences
//// of the person and the messages the actor answers. The decisions live in
//// `session/server/pure` and the actor in `session/server/actor`; nothing here
//// has an effect.

import gleam/erlang/process.{type Subject}
import gleam/option.{type Option}
import supernova/core/session/history_store.{
  type HistoryStore, type StoredMessage,
}
import supernova/llm/provider

// ============================================================================
// The conversation
// ============================================================================

/// Session status.
pub type SessionStatus {
  /// Session is idle, waiting for input
  Idle
  /// Session is processing input
  Processing
  /// Session has encountered an error
  Error(reason: String)
}

/// A chat message in the session history.
pub type ChatMessage {
  ChatMessage(role: String, content: String)
}

pub type ResponseLength {
  Short
  Normal
  Verbose
}

pub type SessionPreferences {
  SessionPreferences(
    model_override: Option(String),
    thinking_enabled: Bool,
    reasoning_visible: Bool,
    language: String,
    response_length: ResponseLength,
  )
}

/// Messages that the session server handles.
pub type SessionMessage {
  /// Get the session ID
  GetSessionId(reply_to: Subject(String))
  /// Get the current session status
  GetStatus(reply_to: Subject(SessionStatus))
  /// Get the conversation history
  GetHistory(reply_to: Subject(List(ChatMessage)))
  /// When the person last wrote (Unix ms), if they ever did
  GetLastUserAt(reply_to: Subject(Option(Int)))
  /// Get the model override (if any)
  GetModel(reply_to: Subject(Option(String)))
  /// Get the full persisted LLM config override (if any)
  GetLLMConfig(reply_to: Subject(Option(provider.ProviderConfig)))
  /// Get session preferences
  GetPreferences(reply_to: Subject(SessionPreferences))
  /// Set the model override
  SetModel(reply_to: Subject(Result(Nil, Nil)), model: String)
  /// Set the full persisted LLM config override
  SetLLMConfig(
    reply_to: Subject(Result(Nil, Nil)),
    llm_config: provider.ProviderConfig,
  )
  /// Replace session preferences
  SetPreferences(
    reply_to: Subject(Result(Nil, Nil)),
    preferences: SessionPreferences,
  )
  /// Clear the model override
  ClearModel(reply_to: Subject(Result(Nil, Nil)))
  /// Clear the full persisted LLM config override
  ClearLLMConfig(reply_to: Subject(Result(Nil, Nil)))
  /// Append one or more messages to the conversation history
  AppendMessages(
    reply_to: Subject(Result(Nil, Nil)),
    messages: List(ChatMessage),
  )
  /// Stop the session
  Stop(reply_to: Subject(Result(Nil, Nil)))
}

/// The session handle (subject to send messages to).
pub type Session =
  Subject(SessionMessage)

// ============================================================================
// State and what has to happen
// ============================================================================

/// Internal session state.
pub type SessionState {
  SessionState(
    session_id: String,
    status: SessionStatus,
    history: List(ChatMessage),
    model_override: Option(String),
    llm_config_override: Option(provider.ProviderConfig),
    preferences: SessionPreferences,
    /// Where the conversation is kept on disk; None keeps it only in memory,
    /// with no limit.
    store: Option(HistoryStore),
    /// Whether the stored conversation was read. A session reads it itself,
    /// on its first message: reading it while starting held up the session
    /// supervisor, and with it every channel's router, for each new session.
    loaded: Bool,
    /// When the person last wrote (Unix ms): from the stored conversation,
    /// then from each turn added. A turn is recorded after the reply, so
    /// while a turn is built this is still the previous message.
    last_user_at: Option(Int),
  )
}

/// What the actor has to do after a decision: one constructor per effect.
pub type Effect {
  /// Write these messages to the conversation kept on disk.
  WriteConversation(
    store: HistoryStore,
    session_id: String,
    messages: List(StoredMessage),
  )
}
