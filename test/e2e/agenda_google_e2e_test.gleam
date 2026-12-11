//// PRD-G, fase 1 (iCal), through the router as a person uses it: the
//// secret address is kept only from the private chat, answered by the
//// code, and never reaches the model or the disk in the clear.

import e2e/e2e_support as support
import envoy
import exception
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/adapters/channel_router
import supernova/casca/closed_group_global
import supernova/channel/inbox
import supernova/channel/port
import supernova/config
import supernova/core/session/history_store
import supernova/core/session/supervisor as session_supervisor
import supernova/llm/provider
import supernova/self/agenda_google

const segredo = "private-0f1e2d3c4b5a69788796a5b4c3d2e1f0"

fn endereco() -> String {
  "https://calendar.google.com/calendar/ical/carol%40gmail.com/"
  <> segredo
  <> "/basic.ics"
}

fn say(
  router: channel_router.ChannelRouter,
  chat_id: String,
  content: String,
) -> String {
  let events = process.new_subject()
  let message =
    port.ChannelMessage(
      id: chat_id <> "-" <> content,
      channel: "sim",
      channel_id: chat_id,
      user_id: "carol",
      username: "carol",
      content: content,
      is_bot: False,
      reply_to_id: None,
    )
  case
    channel_router.route_inbound_for_handler(
      router,
      port.InboundMessage(message),
      events,
    )
  {
    Ok(port.ImmediateReply(reply)) -> reply.content
    Ok(port.StreamReply(_)) -> await_stream(events)
    other -> "UNEXPECTED " <> string.inspect(other)
  }
}

fn await_stream(events: process.Subject(port.ChannelStreamEvent)) -> String {
  case process.receive(events, 5000) {
    Ok(port.StreamComplete(reply)) -> reply.content
    Ok(port.StreamUpdate(_)) | Ok(port.StreamToolRound(_)) ->
      await_stream(events)
    Ok(port.StreamFailure(_)) | Error(_) -> ""
  }
}

@external(erlang, "supernova_mock_ffi", "prompts")
fn prompt_texts() -> List(String)

@external(erlang, "supernova_mock_ffi", "clear_prompts")
fn clear_all_prompts() -> Nil

@external(erlang, "k_i3_ffi", "files_containing")
fn files_containing(dir: String, needle: String) -> List(String)

pub fn the_calendar_address_never_reaches_the_model_or_the_disk_test() {
  let _ =
    envoy.set(
      "SUPERNOVA_CONSTELLATION_PATH",
      "test/fixtures/constellation_small.json",
    )
  let _ = envoy.set("SUPERNOVA_COFRE_KEY", "chave-de-teste-do-cofre")
  use <- exception.defer(fn() {
    envoy.unset("SUPERNOVA_CONSTELLATION_PATH")
    envoy.unset("SUPERNOVA_COFRE_KEY")
  })
  let cfg =
    config.Config(
      ..support.channel_config(),
      access: config.AccessConfig(
        ..support.access_config([], ["sim:carol"]),
        allowed_chats: ["sim:grupo-1"],
      ),
    )
  support.with_runtime_root(cfg, fn(root) {
    let assert Ok(box) = inbox.start(root)
    inbox.set_global(box)
    let llm =
      provider.ProviderConfig(
        thinking_level: None,
        name: "mock",
        api_key: None,
        base_url: None,
        default_model: "mock-model",
      )
    let store = history_store.HistoryStore(data_dir: root, limit: 40)
    let assert Ok(sessions) = session_supervisor.start_with_history(store)
    let assert Ok(router) =
      channel_router.start_with_session_supervisor(
        "sim",
        sessions,
        llm,
        ambiente: closed_group_global.ambiente(),
      )
    let _ = say(router, "dm-carol", "oi")
    let _ = say(router, "dm-carol", "Lua")
    let _ = say(router, "dm-carol", "sim")
    clear_all_prompts()

    // How to connect.
    say(router, "dm-carol", "/conectar agenda")
    |> string.contains("Endereço secreto no formato iCal")
    |> should.be_true

    // In a group: refused, nothing kept, and told to reset it.
    say(router, "grupo-1", "minha agenda: " <> endereco())
    |> string.contains("redefina o endereço secreto")
    |> should.be_true
    agenda_google.endereco(root, "sim:carol", "chave-de-teste-do-cofre")
    |> should.equal(Ok(None))

    // Pasted in private: kept, sealed.
    let message = "aqui: " <> endereco()
    let _ =
      inbox.receive(
        box,
        port.ChannelMessage(
          id: "m-agenda",
          channel: "sim",
          channel_id: "dm-carol",
          user_id: "carol",
          username: "carol",
          content: message,
          is_bot: False,
          reply_to_id: None,
        ),
        1,
      )
    say(router, "dm-carol", message)
    |> string.starts_with("Agenda Google conectada")
    |> should.be_true
    agenda_google.endereco(root, "sim:carol", "chave-de-teste-do-cofre")
    |> should.equal(Ok(Some(endereco())))

    // The model saw none of it; no file holds it in the clear.
    prompt_texts()
    |> list.any(fn(prompt) { string.contains(prompt, segredo) })
    |> should.be_false
    files_containing(root, segredo) |> should.equal([])

    say(router, "dm-carol", "/desconectar agenda")
    |> string.starts_with("Agenda Google desconectada")
    |> should.be_true
    agenda_google.endereco(root, "sim:carol", "chave-de-teste-do-cofre")
    |> should.equal(Ok(None))
    inbox.stop(box)
    session_supervisor.stop(sessions)
  })
}
