//// PRD-R, R-03: pelo caminho do canal, as partes de uma rajada entram no
//// inbox uma a uma e viram um turno só; ao fim dele, todas saem do inbox.

import exception
import gleam/erlang/process
import gleam/int
import gleam/option.{None, Some}
import gleeunit/should
import supernova/casca/closed_group_global
import supernova/channel/channel_kit
import supernova/channel/chat_lanes
import supernova/channel/coalescer/pure
import supernova/channel/inbox
import supernova/channel/port
import test_workspace

fn msg(id: String, user: String, content: String) -> port.ChannelMessage {
  port.ChannelMessage(
    id: id,
    channel: "telegram",
    channel_id: "42",
    user_id: user,
    username: "ana",
    content: content,
    is_bot: False,
    reply_to_id: None,
  )
}

fn short() -> pure.Settings {
  pure.Settings(idle_ms: 30, split_ms: 30, max_ms: 60_000)
}

fn long() -> pure.Settings {
  pure.Settings(idle_ms: 60_000, split_ms: 60_000, max_ms: 120_000)
}

/// Um inbox só deste teste, como global, e um prefixo de fila próprio.
fn with_inbox(name: String, body: fn(inbox.Inbox, String) -> a) -> a {
  let dir = test_workspace.create_temp_dir("rajada")
  let assert Ok(box) = inbox.start(dir)
  let previous = inbox.global()
  let registry =
    "registry:rajada-" <> name <> "-" <> int.to_string(int.random(1_000_000))
  use <- exception.defer(fn() {
    case previous {
      Some(previous) -> inbox.set_global(previous)
      None -> inbox.clear_global()
    }
    test_workspace.remove_dir_recursive(dir)
  })
  inbox.set_global(box)
  body(box, registry)
}

fn dispatcher(
  settings: pure.Settings,
  registry: String,
  calls: process.Subject(String),
) -> fn(port.ChannelMessage) -> Nil {
  let handler = fn(inbound, _events) {
    case inbound {
      port.InboundMessage(message) -> process.send(calls, message.content)
      port.InboundInteraction(_) -> process.send(calls, "<interação>")
    }
    Error(port.Ignored("test"))
  }
  fn(message) {
    channel_kit.dispatch_inbound_coalesced_with(
      settings,
      handler,
      fn(_) { Ok(Nil) },
      fn(_, _) { Ok(Nil) },
      port.InboundMessage(message),
      registry,
      1000,
      ambiente: closed_group_global.ambiente(),
    )
  }
}

/// Espera as filas do prefixo terminarem e reabre o prefixo.
fn settle(prefix: String) -> Nil {
  chat_lanes.drain(prefix, 2000) |> should.equal(0)
  chat_lanes.undrain(prefix)
}

pub fn a_burst_is_one_turn_and_leaves_the_inbox_test() {
  use box, registry <- with_inbox("um-turno")
  let calls = process.new_subject()
  let send = dispatcher(short(), registry, calls)
  send(msg("1", "7", "parte um"))
  send(msg("2", "7", "parte dois"))
  send(msg("3", "7", "parte três"))

  let assert Ok(content) = process.receive(calls, 2000)
  content |> should.equal("parte um\nparte dois\nparte três")
  settle(registry)
  process.receive(calls, 0) |> should.equal(Error(Nil))
  inbox.count(box).0 |> should.equal(0)
}

pub fn a_waiting_burst_is_on_disk_test() {
  use box, registry <- with_inbox("no-disco")
  let calls = process.new_subject()
  let send = dispatcher(long(), registry, calls)
  send(msg("1", "7", "parte um"))
  send(msg("2", "7", "parte dois"))
  // Ainda esperando a próxima parte: as duas já estão no inbox.
  inbox.count(box).0 |> should.equal(2)
  send(msg("3", "7", "/ajuda"))
  let assert Ok(_) = process.receive(calls, 2000)
  let assert Ok(_) = process.receive(calls, 2000)
  settle(registry)
}

pub fn a_command_releases_the_burst_before_itself_test() {
  use _box, registry <- with_inbox("comando")
  let calls = process.new_subject()
  let send = dispatcher(long(), registry, calls)
  send(msg("1", "7", "a"))
  send(msg("2", "7", "b"))
  send(msg("3", "7", "/ajuda"))

  process.receive(calls, 2000) |> should.equal(Ok("a\nb"))
  process.receive(calls, 2000) |> should.equal(Ok("/ajuda"))
  settle(registry)
}

pub fn two_people_in_a_group_are_not_joined_test() {
  use _box, registry <- with_inbox("grupo")
  let calls = process.new_subject()
  let send = dispatcher(short(), registry, calls)
  send(msg("1", "7", "da Ana"))
  send(msg("2", "8", "do Bruno"))

  process.receive(calls, 2000) |> should.equal(Ok("da Ana"))
  process.receive(calls, 2000) |> should.equal(Ok("do Bruno"))
  settle(registry)
}

pub fn a_part_delivered_twice_is_joined_once_test() {
  use box, registry <- with_inbox("duplicada")
  let calls = process.new_subject()
  let send = dispatcher(short(), registry, calls)
  send(msg("1", "7", "parte um"))
  send(msg("1", "7", "parte um"))
  send(msg("2", "7", "parte dois"))

  process.receive(calls, 2000)
  |> should.equal(Ok("parte um\nparte dois"))
  settle(registry)
  inbox.count(box).0 |> should.equal(0)
}

/// R-04: em produção os canais juntam; os testes que esperam cada turno
/// montam os hooks sem rajada.
pub fn production_hooks_join_bursts_test() {
  channel_kit.no_start_hooks().bursts
  |> should.equal(Some(pure.default_settings()))
}

pub fn without_bursts_each_message_is_a_turn_test() {
  use _box, registry <- with_inbox("sem-rajada")
  let calls = process.new_subject()
  let handler = fn(inbound, _events) {
    case inbound {
      port.InboundMessage(message) -> process.send(calls, message.content)
      port.InboundInteraction(_) -> Nil
    }
    Error(port.Ignored("test"))
  }
  let send = fn(message) {
    channel_kit.dispatch_inbound_bursting(
      None,
      handler,
      fn(_) { Ok(Nil) },
      fn(_, _) { Ok(Nil) },
      port.InboundMessage(message),
      registry,
      1000,
      ambiente: closed_group_global.ambiente(),
    )
  }
  send(msg("1", "7", "um"))
  send(msg("2", "7", "dois"))
  process.receive(calls, 2000) |> should.equal(Ok("um"))
  process.receive(calls, 2000) |> should.equal(Ok("dois"))
  settle(registry)
}
