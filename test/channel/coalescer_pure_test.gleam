//// PRD-R, R-01: quais mensagens juntam numa rajada, quanto esperar depois
//// de cada parte e como as partes viram a mensagem do turno.

import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/channel/coalescer/pure
import supernova/channel/inbound_media
import supernova/channel/port

fn message(id: String, content: String) -> port.ChannelMessage {
  port.ChannelMessage(
    id: id,
    channel: "telegram",
    channel_id: "99",
    user_id: "42",
    username: "pessoa",
    content: content,
    is_bot: False,
    reply_to_id: None,
  )
}

pub fn plain_text_joins_test() {
  pure.joins(message("1", "oi, tudo bem?")) |> should.be_true
}

pub fn command_does_not_join_test() {
  pure.joins(message("1", "/ajuda")) |> should.be_false
  pure.joins(message("1", "  /esquecer")) |> should.be_false
}

pub fn media_does_not_join_test() {
  pure.joins(message(
    "1",
    "olha isto " <> inbound_media.tag(string.repeat("ab", 16)),
  ))
  |> should.be_false
}

pub fn empty_does_not_join_test() {
  pure.joins(message("1", "   ")) |> should.be_false
}

pub fn bot_does_not_join_test() {
  pure.joins(port.ChannelMessage(..message("1", "oi"), is_bot: True))
  |> should.be_false
}

pub fn short_part_waits_idle_test() {
  let settings = pure.default_settings()
  pure.wait_ms(settings, message("1", "oi"))
  |> should.equal(settings.idle_ms)
}

pub fn telegram_split_part_waits_longer_test() {
  let settings = pure.default_settings()
  let part = message("1", string.repeat("á", 3500))
  pure.wait_ms(settings, part) |> should.equal(settings.split_ms)
  { settings.split_ms > settings.idle_ms } |> should.be_true
}

pub fn discord_split_threshold_is_lower_test() {
  let settings = pure.default_settings()
  let part =
    port.ChannelMessage(
      ..message("1", string.repeat("a", 1800)),
      channel: "discord",
    )
  pure.wait_ms(settings, part) |> should.equal(settings.split_ms)
}

pub fn unknown_channel_never_splits_test() {
  let settings = pure.default_settings()
  let part =
    port.ChannelMessage(
      ..message("1", string.repeat("a", 10_000)),
      channel: "whatsapp",
    )
  pure.wait_ms(settings, part) |> should.equal(settings.idle_ms)
}

pub fn merge_keeps_order_and_last_id_test() {
  let first =
    port.ChannelMessage(..message("1", "parte um"), reply_to_id: Some("0"))
  let merged =
    pure.merge(first, [message("2", "parte dois"), message("3", "parte três")])
  merged.content |> should.equal("parte um\nparte dois\nparte três")
  merged.id |> should.equal("3")
  merged.reply_to_id |> should.equal(Some("0"))
}

pub fn merge_of_one_is_itself_test() {
  let only = message("1", "sozinha")
  pure.merge(only, []) |> should.equal(only)
}
