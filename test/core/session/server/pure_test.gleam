//// Tests for the decisions of the session server.
////
//// Each test states what the session does for the person: when the clock of
//// the conversation moves, what reaches the disk, how a restart keeps the
//// conversation, and what a chosen model does to the persisted config.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleeunit/should
import supernova/core/session/history_store.{
  type HistoryStore, type StoredMessage, HistoryStore, StoredMessage,
}
import supernova/core/session/server/pure
import supernova/core/session/server/types.{
  type ChatMessage, ChatMessage, SessionPreferences, Verbose, WriteConversation,
}
import supernova/llm/provider

// ============================================================================
// Fixtures
// ============================================================================

fn store(limit: Int) -> HistoryStore {
  HistoryStore(data_dir: "/nao-existe", limit: limit)
}

fn said(role: String, content: String) -> ChatMessage {
  ChatMessage(role: role, content: content)
}

fn stored(role: String, content: String, at: Int) -> StoredMessage {
  StoredMessage(role: role, content: content, at: at)
}

fn open_exchange(n: Int) -> List(ChatMessage) {
  [
    said("user", "pergunta " <> int.to_string(n)),
    said("assistant", "resposta " <> int.to_string(n)),
  ]
}

fn config(model: String) -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "openai_compatible",
    api_key: None,
    base_url: None,
    default_model: model,
  )
}

// ============================================================================
// What reaches the disk
// ============================================================================

pub fn a_message_from_the_person_moves_the_clock_test() {
  let state = pure.initial_state("sim:chat:alice", Some(store(40)), [])

  let #(state, _) =
    pure.add_messages(state, [said("user", "oi")], 1_700_000_000_000)

  state.last_user_at
  |> should.equal(Some(1_700_000_000_000))

  state.history
  |> should.equal([said("user", "oi")])
}

pub fn a_reply_alone_keeps_the_clock_test() {
  // The reply is written after the turn: while the turn is built, the clock
  // still means the last thing the person said.
  let #(state, _) =
    pure.add_messages(
      pure.initial_state("sim:chat:alice", Some(store(40)), []),
      [said("user", "oi")],
      1_600_000_000_000,
    )

  let #(state, _) =
    pure.add_messages(state, [said("assistant", "olá")], 1_700_000_000_000)

  state.last_user_at
  |> should.equal(Some(1_600_000_000_000))
}

pub fn what_is_written_carries_one_time_and_the_session_test() {
  let state = pure.initial_state("sim:chat:alice", Some(store(40)), [])

  let #(state, effects) =
    pure.add_messages(
      state,
      [said("user", "oi"), said("assistant", "olá")],
      1_700_000_000_000,
    )

  state.history
  |> should.equal([said("user", "oi"), said("assistant", "olá")])

  effects
  |> should.equal([
    WriteConversation(store: store(40), session_id: "sim:chat:alice", messages: [
      stored("user", "oi", 1_700_000_000_000),
      stored("assistant", "olá", 1_700_000_000_000),
    ]),
  ])
}

pub fn a_session_without_a_store_writes_nothing_test() {
  // Kept only in memory: no limit, no disk.
  let state = pure.initial_state("sim:chat:alice", None, [])

  let messages =
    [
      open_exchange(1),
      open_exchange(2),
      open_exchange(3),
      open_exchange(4),
      open_exchange(5),
      open_exchange(6),
    ]
    |> list.flatten

  let #(state, effects) = pure.add_messages(state, messages, 1_700_000_000_000)

  effects
  |> should.equal([])

  state.history
  |> list.length
  |> should.equal(12)
}

pub fn a_long_conversation_is_cut_in_blocks_and_opens_with_the_person_test() {
  // PRD-T, T-03: past the limit the window keeps the last three quarters, so
  // its start only changes when it has to, and it opens with the person.
  let state = pure.initial_state("sim:chat:alice", Some(store(8)), [])

  let messages =
    [
      open_exchange(1),
      open_exchange(2),
      open_exchange(3),
      open_exchange(4),
      open_exchange(5),
      open_exchange(6),
    ]
    |> list.flatten

  let #(state, _) = pure.add_messages(state, messages, 1_700_000_000_000)

  state.history
  |> should.equal([
    said("user", "pergunta 4"),
    said("assistant", "resposta 4"),
    said("user", "pergunta 5"),
    said("assistant", "resposta 5"),
    said("user", "pergunta 6"),
    said("assistant", "resposta 6"),
  ])
}

// ============================================================================
// The conversation that survives a restart
// ============================================================================

pub fn reading_the_store_happens_once_test() {
  let state = pure.initial_state("sim:chat:alice", Some(store(40)), [])

  pure.needs_load(state) |> should.be_true()

  let loaded =
    pure.with_loaded(state, [stored("user", "de ontem", 1_600_000_000_000)])

  // Reading it again would duplicate the conversation.
  pure.needs_load(loaded) |> should.be_false()
}

pub fn a_session_without_a_store_never_reads_test() {
  pure.initial_state("sim:chat:alice", None, [])
  |> pure.needs_load
  |> should.be_false()
}

pub fn the_stored_conversation_comes_before_what_is_in_memory_test() {
  let state =
    pure.initial_state("sim:chat:alice", Some(store(40)), [
      said("user", "agora"),
    ])

  let state =
    pure.with_loaded(state, [
      stored("user", "ontem", 1_600_000_000_000),
      stored("assistant", "ontem também", 1_600_000_001_000),
    ])

  state.history
  |> should.equal([
    said("user", "ontem"),
    said("assistant", "ontem também"),
    said("user", "agora"),
  ])

  state.last_user_at
  |> should.equal(Some(1_600_000_000_000))
}

pub fn a_time_already_known_wins_over_the_stored_one_test() {
  let #(state, _) =
    pure.add_messages(
      pure.initial_state("sim:chat:alice", Some(store(40)), []),
      [said("user", "agora")],
      1_700_000_000_000,
    )

  let state =
    pure.with_loaded(state, [stored("user", "ontem", 1_600_000_000_000)])

  state.last_user_at
  |> should.equal(Some(1_700_000_000_000))
}

pub fn stored_replies_alone_leave_the_clock_alone_test() {
  let state =
    pure.with_loaded(pure.initial_state("sim:chat:alice", Some(store(40)), []), [
      stored("assistant", "sem pergunta", 1_600_000_000_000),
    ])

  state.last_user_at
  |> should.equal(None)
}

// ============================================================================
// The model the person picked
// ============================================================================

pub fn choosing_a_model_rewrites_the_persisted_config_test() {
  let state =
    pure.initial_state("sim:chat:alice", None, [])
    |> pure.set_llm_config(config("deepseek-v4.1-flash"))

  let state = pure.set_model(state, "gemini-4-hydrogen")

  state.model_override
  |> should.equal(Some("gemini-4-hydrogen"))

  // The full config keeps travelling with its new model: the next turn uses
  // the provider the person picked, not the configured one.
  state.llm_config_override
  |> should.equal(Some(config("gemini-4-hydrogen")))

  state.preferences.model_override
  |> should.equal(Some("gemini-4-hydrogen"))
}

pub fn choosing_a_model_invents_no_config_test() {
  let state =
    pure.initial_state("sim:chat:alice", None, [])
    |> pure.set_model("gpt-4")

  state.llm_config_override
  |> should.equal(None)
}

pub fn a_persisted_config_brings_its_own_model_test() {
  let state =
    pure.initial_state("sim:chat:alice", None, [])
    |> pure.set_llm_config(config("deepseek-v4.1-flash"))

  state.model_override
  |> should.equal(Some("deepseek-v4.1-flash"))

  state.preferences.model_override
  |> should.equal(Some("deepseek-v4.1-flash"))
}

pub fn clearing_returns_the_session_to_the_configured_model_test() {
  let preferences =
    SessionPreferences(
      model_override: None,
      thinking_enabled: True,
      reasoning_visible: False,
      language: "pt-BR",
      response_length: Verbose,
    )

  let state =
    pure.initial_state("sim:chat:alice", None, [])
    |> pure.set_preferences(preferences)
    |> pure.set_llm_config(config("deepseek-v4.1-flash"))
    |> pure.clear_overrides

  state.model_override |> should.equal(None)
  state.llm_config_override |> should.equal(None)
  state.preferences.model_override |> should.equal(None)

  // What the person chose about the conversation stays.
  state.preferences.thinking_enabled |> should.be_true()
  state.preferences.response_length |> should.equal(Verbose)
}

pub fn preferences_change_without_touching_the_chosen_model_test() {
  let state =
    pure.initial_state("sim:chat:alice", None, [])
    |> pure.set_model("gemini-4-hydrogen")
    |> pure.set_preferences(pure.default_preferences())

  state.model_override
  |> should.equal(Some("gemini-4-hydrogen"))
}
