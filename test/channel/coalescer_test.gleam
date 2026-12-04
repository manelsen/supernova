//// PRD-R, R-02: o processo que segura a rajada de cada chat e a solta como
//// um turno só. As esperas são de milissegundos e o resultado chega num
//// `Subject` do teste: nada de `process.sleep` para montar estado.

import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None}
import gleeunit/should
import supernova/channel/coalescer
import supernova/channel/coalescer/pure
import supernova/channel/port

fn message(id: String, user: String, content: String) -> port.ChannelMessage {
  port.ChannelMessage(
    id: id,
    channel: "telegram",
    channel_id: "99",
    user_id: user,
    username: "pessoa",
    content: content,
    is_bot: False,
    reply_to_id: None,
  )
}

/// Uma chave por teste: o processo é global e os testes rodam juntos.
fn unique_key(name: String) -> String {
  "teste-rajada:" <> name <> ":" <> int.to_string(int.random(1_000_000_000))
}

type Flushed {
  Flushed(merged: port.ChannelMessage, parts: List(String))
}

fn collector(subject: process.Subject(Flushed)) {
  fn(merged: port.ChannelMessage, parts: List(port.ChannelMessage)) {
    process.send(
      subject,
      Flushed(merged, list.map(parts, fn(part) { part.id })),
    )
  }
}

fn short() -> pure.Settings {
  pure.Settings(idle_ms: 30, split_ms: 30, max_ms: 60_000)
}

fn long() -> pure.Settings {
  pure.Settings(idle_ms: 60_000, split_ms: 60_000, max_ms: 120_000)
}

pub fn burst_becomes_one_flush_test() {
  let key = unique_key("burst")
  let flushed = process.new_subject()
  let flush = collector(flushed)
  coalescer.add(key, message("1", "a", "parte um"), short(), flush)
  coalescer.add(key, message("2", "a", "parte dois"), short(), flush)
  coalescer.add(key, message("3", "a", "parte três"), short(), flush)

  let assert Ok(Flushed(merged, parts)) = process.receive(flushed, 2000)
  merged.content |> should.equal("parte um\nparte dois\nparte três")
  parts |> should.equal(["1", "2", "3"])
  // Uma rajada, um turno: nada mais sai.
  process.receive(flushed, 100) |> should.equal(Error(Nil))
}

pub fn flush_now_delivers_before_returning_test() {
  let key = unique_key("now")
  let flushed = process.new_subject()
  coalescer.add(key, message("1", "a", "oi"), long(), collector(flushed))
  coalescer.flush_now(key)
  let assert Ok(Flushed(_, parts)) = process.receive(flushed, 0)
  parts |> should.equal(["1"])
}

pub fn flush_now_without_burst_is_noop_test() {
  coalescer.flush_now(unique_key("vazia"))
}

pub fn another_person_releases_the_burst_test() {
  let key = unique_key("grupo")
  let flushed = process.new_subject()
  let flush = collector(flushed)
  coalescer.add(key, message("1", "a", "da pessoa A"), long(), flush)
  coalescer.add(key, message("2", "b", "da pessoa B"), long(), flush)
  // A rajada de A sai assim que B escreve; a de B continua esperando.
  let assert Ok(Flushed(_, parts)) = process.receive(flushed, 0)
  parts |> should.equal(["1"])
  coalescer.flush_now(key)
  let assert Ok(Flushed(_, parts)) = process.receive(flushed, 0)
  parts |> should.equal(["2"])
}

pub fn max_wait_caps_the_burst_test() {
  let key = unique_key("teto")
  let flushed = process.new_subject()
  let settings = pure.Settings(idle_ms: 60_000, split_ms: 60_000, max_ms: 30)
  coalescer.add(key, message("1", "a", "oi"), settings, collector(flushed))
  let assert Ok(Flushed(_, parts)) = process.receive(flushed, 2000)
  parts |> should.equal(["1"])
}

pub fn failing_flush_does_not_stop_the_coalescer_test() {
  let key = unique_key("falha")
  coalescer.add(key, message("1", "a", "oi"), long(), fn(_, _) {
    panic as "flush falhou"
  })
  coalescer.flush_now(key)

  let flushed = process.new_subject()
  coalescer.add(key, message("2", "a", "de novo"), long(), collector(flushed))
  coalescer.flush_now(key)
  let assert Ok(Flushed(_, parts)) = process.receive(flushed, 0)
  parts |> should.equal(["2"])
}
