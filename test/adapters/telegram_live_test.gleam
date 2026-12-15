//// The live Telegram client against a local stand-in for the Bot API: the
//// path the pilot runs, which the recorder-based tests never reach.

import aprovacao_amostra
import gleam/dynamic
import gleam/erlang/atom
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/adapters/telegram
import supernova/casca/registry
import supernova/channel/channel_kit
import supernova/channel/port
import supernova/config
import telegram_fake

fn client(fake: telegram_fake.Fake) -> telegram.Config {
  telegram.new_config("123:abc")
  |> telegram.with_base_url(fake.base_url)
  |> telegram.with_polling_timeout(0)
}

/// Run the polling loop in its own process, reporting to the test.
fn poll(
  fake: telegram_fake.Fake,
) -> #(
  telegram.Poller,
  process.Subject(Result(Nil, String)),
  process.Subject(Int),
) {
  let reports = process.new_subject()
  let updates = process.new_subject()
  let assert Ok(poller) = telegram.start_poller(client(fake))
  process.spawn_unlinked(fn() {
    telegram.start_polling_loop_reporting(
      poller,
      fn(outcome) { process.send(reports, outcome) },
      fn(update) { process.send(updates, update.update_id) },
    )
  })
  #(poller, reports, updates)
}

fn next_request(
  requests: process.Subject(telegram_fake.Recorded),
  method: String,
) -> telegram_fake.Recorded {
  let assert Ok(recorded) = process.receive(requests, within: 5000)
  case recorded.method == method {
    True -> recorded
    False -> next_request(requests, method)
  }
}

pub fn polling_delivers_updates_and_advances_the_offset_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "getUpdates",
    200,
    telegram_fake.updates_body([#(10, "oi"), #(11, "tudo bem?")]),
  )
  let #(poller, reports, updates) = poll(fake)

  process.receive(updates, within: 5000) |> should.equal(Ok(10))
  process.receive(updates, within: 5000) |> should.equal(Ok(11))
  process.receive(reports, within: 5000) |> should.equal(Ok(Ok(Nil)))

  // The first poll starts at offset 0; the next confirms what was fetched.
  let first = next_request(requests, "getUpdates")
  string.contains(first.query, "offset=0") |> should.be_true()
  let second = next_request(requests, "getUpdates")
  string.contains(second.query, "offset=12") |> should.be_true()
  telegram.request_stop(poller)
}

pub fn rejected_token_is_reported_and_backed_off_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "getUpdates",
    401,
    telegram_fake.error_body(401, "Unauthorized"),
  )
  let #(poller, reports, _) = poll(fake)

  let _ = next_request(requests, "getUpdates")
  process.receive(reports, within: 5000)
  |> should.equal(Ok(Error("telegram rejected the bot token")))

  // The retry waits about a second instead of hammering the API.
  process.receive(requests, within: 700) |> should.equal(Error(Nil))
  let _ = next_request(requests, "getUpdates")
  telegram.request_stop(poller)
}

pub fn rate_limit_uses_the_retry_after_telegram_sends_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "getUpdates",
    429,
    "{\"ok\":false,\"error_code\":429,\"description\":\"Too Many Requests: retry after 1\",\"parameters\":{\"retry_after\":1}}",
  )
  let #(poller, reports, _) = poll(fake)

  process.receive(reports, within: 5000)
  |> should.equal(Ok(Error("telegram rate limit, retry after 1s")))
  telegram.request_stop(poller)
}

pub fn api_error_keeps_telegram_description_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "getUpdates",
    409,
    telegram_fake.error_body(
      409,
      "Conflict: terminated by other getUpdates request",
    ),
  )
  let #(poller, reports, _) = poll(fake)

  process.receive(reports, within: 5000)
  |> should.equal(
    Ok(Error(
      "telegram api error 409: Conflict: terminated by other getUpdates request",
    )),
  )
  telegram.request_stop(poller)
}

fn live_registry(fake: telegram_fake.Fake) -> registry.ChannelRegistry {
  live_registry_with_keepalive(fake, 4000)
}

fn live_registry_with_keepalive(
  fake: telegram_fake.Fake,
  keepalive_ms: Int,
) -> registry.ChannelRegistry {
  let base = config.default_config()
  let cfg =
    config.Config(
      ..base,
      telegram: config.TelegramConfig(
        token: Some("123:abc"),
        enabled: True,
        base_url: Some(fake.base_url),
      ),
    )
  let assert Ok(channels) =
    registry.start_channels_with_handler_and_hooks(
      cfg,
      fn(_, _) { Error(port.Ignored("test")) },
      channel_kit.StartHooks(
        ..channel_kit.no_start_hooks(),
        bursts: None,
        disable_telegram_polling: True,
        typing_keepalive_ms: keepalive_ms,
      ),
    )
  channels
}

fn reply(content: String) -> port.ChannelReply {
  port.ChannelReply(
    channel_id: "42",
    content: content,
    reply_to_id: None,
    thread_id: None,
    typing: False,
    edit_message_id: None,
    interactive: None,
    inbound_at: None,
    media: [],
  )
}

fn texts(
  requests: process.Subject(telegram_fake.Recorded),
  acc: List(#(String, String)),
) -> List(#(String, String)) {
  case process.receive(requests, within: 300) {
    Ok(recorded) ->
      case recorded.method {
        "sendMessage" | "sendRichMessage" | "editMessageText" ->
          texts(requests, [#(recorded.method, recorded.body), ..acc])
        _ -> texts(requests, acc)
      }
    Error(_) -> list.reverse(acc)
  }
}

/// Stream from a process that owns its events subject, as the router does.
fn stream(
  channels: registry.ChannelRegistry,
  base_reply: port.ChannelReply,
) -> #(
  process.Subject(port.ChannelStreamEvent),
  process.Subject(Result(Nil, port.ChannelError)),
) {
  let handoff = process.new_subject()
  let done = process.new_subject()
  process.spawn_unlinked(fn() {
    let events = process.new_subject()
    process.send(handoff, events)
    process.send(
      done,
      registry.send_stream(channels, "telegram", base_reply, events),
    )
  })
  let assert Ok(events) = process.receive(handoff, within: 1000)
  #(events, done)
}

pub fn streamed_reply_edits_the_placeholder_into_the_answer_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  let #(events, done) =
    stream(channels, port.ChannelReply(..reply(""), typing: True))

  process.send(events, port.StreamUpdate(reply("Olá")))
  process.send(events, port.StreamUpdate(reply("Olá, tudo")))
  process.send(events, port.StreamComplete(reply("Olá, tudo bem?")))

  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  let sent = texts(requests, [])
  let assert [#("sendRichMessage", placeholder), ..edits] = sent
  string.contains(placeholder, "Thinking...") |> should.be_true()
  let assert Ok(#("editMessageText", last)) = list.last(edits)
  string.contains(last, "Olá, tudo bem?") |> should.be_true()
  registry.stop_channels(channels)
}

pub fn repeated_update_does_not_abort_the_stream_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))

  // Telegram answers 400 "message is not modified" to an edit that changes
  // nothing; the answer must still arrive.
  process.send(events, port.StreamUpdate(reply("Pensando")))
  process.send(events, port.StreamUpdate(reply("Pensando")))
  process.send(events, port.StreamComplete(reply("Resposta final")))

  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  let assert Ok(#(_, last)) = list.last(texts(requests, []))
  string.contains(last, "Resposta final") |> should.be_true()
  registry.stop_channels(channels)
}

pub fn new_buttons_with_the_same_text_still_reach_telegram_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  let buttons =
    port.ChannelInteractiveReply(blocks: [
      port.InteractionButtons(buttons: [
        port.ChannelButton("Sim", "confirm:sim", port.ButtonPrimary),
      ]),
    ])

  process.send(events, port.StreamUpdate(reply("Escolha")))
  process.send(
    events,
    port.StreamUpdate(
      port.ChannelReply(..reply("Escolha"), interactive: Some(buttons)),
    ),
  )
  process.send(
    events,
    port.StreamComplete(
      port.ChannelReply(..reply("Escolha"), interactive: Some(buttons)),
    ),
  )

  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  let edits =
    texts(requests, [])
    |> list.filter(fn(sent) { sent.0 == "editMessageText" })
  list.any(edits, fn(sent) { string.contains(sent.1, "confirm:sim") })
  |> should.be_true()
  registry.stop_channels(channels)
}

/// PRD-K, K-02: a request for approval reaches Telegram with its three
/// buttons, each within Telegram's 64-byte callback limit.
pub fn approval_buttons_reach_telegram_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  let assert Ok(Nil) =
    registry.send(channels, "telegram", aprovacao_amostra.reply("42", 123_456))
  let sent = texts(requests, [])
  let assert [#("sendRichMessage", body)] = sent
  string.contains(body, "aprovacao:123456:sim") |> should.be_true
  string.contains(body, "aprovacao:123456:nao") |> should.be_true
  string.contains(body, "aprovacao:123456:sempre") |> should.be_true
  string.contains(body, "Usar o site consultas.saude.gov.br") |> should.be_true
  registry.stop_channels(channels)
}

pub fn base_url_must_not_send_the_token_in_cleartext_test() {
  telegram.check_base_url("https://bots.example.org") |> should.equal(Ok(Nil))
  telegram.check_base_url("http://localhost:8081") |> should.equal(Ok(Nil))
  telegram.check_base_url("http://127.0.0.1:8081") |> should.equal(Ok(Nil))
  let assert Error(_) = telegram.check_base_url("http://10.0.0.5:8081")
  let assert Error(_) =
    telegram.check_base_url("http://localhost:8081@remote.example")
  let assert Error(_) = telegram.check_base_url("ftp://localhost")
  let assert Error(_) = telegram.check_base_url("not a url")
  // IPv6 literals lose their brackets on the way to the HTTP client.
  let assert Error(_) = telegram.check_base_url("http://[::1]:8081")
  let assert Error(_) = telegram.check_base_url("https://[2001:db8::1]")
}

pub fn cleartext_base_url_keeps_telegram_from_starting_test() {
  let base = config.default_config()
  let cfg =
    config.Config(
      ..base,
      telegram: config.TelegramConfig(
        token: Some("123:abc"),
        enabled: True,
        base_url: Some("http://10.0.0.5:8081"),
      ),
    )
  let assert Ok(channels) =
    registry.start_channels_with_handler_and_hooks(
      cfg,
      fn(_, _) { Error(port.Ignored("test")) },
      channel_kit.StartHooks(
        ..channel_kit.no_start_hooks(),
        bursts: None,
        disable_telegram_polling: True,
      ),
    )
  registry.is_channel_available(channels, "telegram") |> should.be_false()
  registry.stop_channels(channels)
}

pub fn typing_is_renewed_while_the_model_thinks_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry_with_keepalive(fake, 100)
  let #(events, done) =
    stream(channels, port.ChannelReply(..reply(""), typing: True))

  // No event while the model thinks: the typing indicator is sent with the
  // placeholder and then renewed every keepalive.
  let _ = next_request(requests, "sendChatAction")
  let _ = next_request(requests, "sendChatAction")
  let _ = next_request(requests, "sendChatAction")
  process.send(events, port.StreamComplete(reply("Pronto")))
  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  registry.stop_channels(channels)
}

pub fn typing_is_renewed_while_the_tool_window_is_open_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry_with_keepalive(fake, 100)
  let #(events, done) =
    stream(channels, port.ChannelReply(..reply(""), typing: True))

  // A turn with tools can run for a minute between rounds: "typing…" must
  // keep showing under the window, as it does under "Thinking...".
  process.send(events, port.StreamToolRound([#("tool", "tool: ls")]))
  let _ = next_request(requests, "editMessageText")
  let _ = next_request(requests, "sendChatAction")
  let _ = next_request(requests, "sendChatAction")
  process.send(events, port.StreamComplete(reply("Pronto")))
  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  registry.stop_channels(channels)
}

pub fn stream_failure_is_returned_to_the_caller_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))

  process.send(events, port.StreamUpdate(reply("Começo")))
  process.send(events, port.StreamFailure(port.SendFailed("model failed")))
  process.receive(done, within: 5000)
  |> should.equal(Ok(Error(port.SendFailed("model failed"))))
  registry.stop_channels(channels)
}

// R1 (PRD-R): a slow getUpdates is an error the loop backs off from, never a
// panic that leaves the bot deaf.

pub fn slow_get_updates_times_out_and_the_loop_goes_on_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.hang(fake, "getUpdates")
  telegram_fake.queue(
    fake,
    "getUpdates",
    200,
    telegram_fake.updates_body([#(7, "oi")]),
  )
  let reports = process.new_subject()
  let updates = process.new_subject()
  let assert Ok(poller) =
    telegram.start_poller(client(fake) |> telegram.with_poll_grace_ms(300))
  process.spawn_unlinked(fn() {
    telegram.start_polling_loop_reporting(
      poller,
      fn(outcome) { process.send(reports, outcome) },
      fn(update) { process.send(updates, update.update_id) },
    )
  })

  process.receive(reports, within: 5000)
  |> should.equal(Ok(Error("telegram poll timed out")))
  process.receive(updates, within: 5000) |> should.equal(Ok(7))
  telegram.request_stop(poller)
}

pub fn get_updates_within_returns_timeout_when_the_poller_is_silent_test() {
  let silent = process.new_subject()
  telegram.get_updates_within(silent, 50)
  |> should.equal(Error(telegram.TimeoutError))
}

pub fn recv_timeout_covers_the_long_poll_test() {
  let config = telegram.new_config("t")
  telegram.recv_timeout_ms(config) |> should.equal(40_000)
  // Four connect-bounded stages (load regulation, pool checkout, dial, TLS)
  // of 10 s each, the 40 s request, and the grace.
  telegram.call_timeout_ms(config) |> should.equal(90_000)
}

@external(erlang, "supernova_telegram_ffi", "request_options")
fn request_options(
  recv_timeout_ms: Int,
  connect_timeout_ms: Int,
) -> List(#(atom.Atom, dynamic.Dynamic))

/// The long poll runs on its own pool, with every timeout explicit: the
/// per-request recv timeout sticks to a pooled connection, and must not
/// reach sendMessage and the other calls on the shared default pool.
pub fn get_updates_has_its_own_pool_and_explicit_timeouts_test() {
  let options = request_options(40_000, 10_000)
  let get = fn(key) { list.key_find(options, atom.create(key)) |> should.be_ok }
  get("pool")
  |> should.equal(atom.to_dynamic(atom.create("supernova_telegram_poll")))
  get("recv_timeout") |> should.equal(dynamic.int(40_000))
  get("connect_timeout") |> should.equal(dynamic.int(10_000))
  get("checkout_timeout") |> should.equal(dynamic.int(10_000))
}

pub fn silent_poller_does_not_crash_the_loop_test() {
  let silent = process.new_subject()
  telegram.start_polling_loop_reporting(silent, fn(_) { Nil }, fn(_) { Nil })
  |> should.equal(Error(telegram.TimeoutError))
}

// ----------------------------------------------------------------------------
// Rich messages: the agent's Markdown reaches Telegram formatted
// ----------------------------------------------------------------------------

const markdown_reply =
  "Uma *ideia* e uma tabela:\n\n| a | b |\n|---|---|\n| 1 | 2 |"

pub fn a_reply_goes_as_a_rich_message_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)

  registry.send(channels, "telegram", reply(markdown_reply))
  |> should.equal(Ok(Nil))

  let assert [#("sendRichMessage", body)] = texts(requests, [])
  telegram_fake.message_text(body) |> should.equal(markdown_reply)
  string.contains(body, "\"text\"") |> should.be_false()
  registry.stop_channels(channels)
}

pub fn a_refused_rich_message_goes_as_plain_text_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  telegram_fake.queue(
    fake,
    "sendRichMessage",
    400,
    telegram_fake.error_body(400, "Bad Request: can't parse rich message"),
  )

  registry.send(channels, "telegram", reply(markdown_reply))
  |> should.equal(Ok(Nil))

  let assert [#("sendRichMessage", _), #("sendMessage", plain)] =
    texts(requests, [])
  telegram_fake.message_text(plain) |> should.equal(markdown_reply)
  registry.stop_channels(channels)
}

pub fn a_blocked_bot_is_not_retried_as_plain_text_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  telegram_fake.queue(
    fake,
    "sendRichMessage",
    403,
    telegram_fake.error_body(403, "Forbidden: bot was blocked by the user"),
  )

  let assert Error(_) = registry.send(channels, "telegram", reply("oi"))
  let assert [#("sendRichMessage", _)] = texts(requests, [])
  registry.stop_channels(channels)
}

pub fn a_refused_rich_edit_falls_back_to_a_plain_edit_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let channels = live_registry(fake)
  telegram_fake.queue(
    fake,
    "editMessageText",
    400,
    telegram_fake.error_body(400, "Bad Request: can't parse rich message"),
  )
  let #(events, done) = stream(channels, reply(""))

  process.send(events, port.StreamComplete(reply(markdown_reply)))

  process.receive(done, within: 5000) |> should.equal(Ok(Ok(Nil)))
  let edits =
    texts(requests, [])
    |> list.filter(fn(sent) { sent.0 == "editMessageText" })
  let assert [rich, plain] = edits
  string.contains(rich.1, "rich_message") |> should.be_true()
  string.contains(plain.1, "rich_message") |> should.be_false()
  telegram_fake.message_text(plain.1) |> should.equal(markdown_reply)
  registry.stop_channels(channels)
}

pub fn only_a_refusal_of_the_format_falls_back_to_plain_text_test() {
  telegram.retry_as_plain(telegram.ApiError(
    400,
    "Bad Request: can't parse rich message",
  ))
  |> should.be_true()
  // An older Bot API server that does not know sendRichMessage.
  telegram.retry_as_plain(telegram.ApiError(404, "Not Found"))
  |> should.be_true()
  telegram.retry_as_plain(telegram.ApiError(
    400,
    "Bad Request: message is not modified: specified new message content",
  ))
  |> should.be_false()
  telegram.retry_as_plain(telegram.ApiError(403, "Forbidden: bot was blocked"))
  |> should.be_false()
  telegram.retry_as_plain(telegram.RateLimitError(3)) |> should.be_false()
  telegram.retry_as_plain(telegram.InvalidTokenError) |> should.be_false()
  // The request may have reached Telegram: resending would duplicate it.
  telegram.retry_as_plain(telegram.TimeoutError) |> should.be_false()
  telegram.retry_as_plain(telegram.NetworkError("closed")) |> should.be_false()
  telegram.retry_as_plain(telegram.HttpError("closed")) |> should.be_false()
  telegram.retry_as_plain(telegram.JsonDecodeError("x")) |> should.be_false()
}

fn tool_round(text: String) -> port.ChannelStreamEvent {
  port.StreamToolRound([#("tool", "tool: " <> text)])
}

pub fn failed_tool_window_edit_creates_a_new_target_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "editMessageText",
    400,
    telegram_fake.error_body(400, "Bad Request: message to edit not found"),
  )
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  process.send(events, tool_round("first"))
  process.send(events, tool_round("second"))
  process.send(events, port.StreamComplete(reply("Resposta final")))

  assert process.receive(done, within: 5000) == Ok(Ok(Nil))
  let assert [
    #("sendRichMessage", _),
    #("editMessageText", failed),
    #("sendMessage", replacement),
    #("editMessageText", next),
    #("sendRichMessage", final),
  ] = texts(requests, [])
  assert string.contains(failed, "\"message_id\":100")
  assert string.contains(replacement, "\"disable_notification\":true")
  assert telegram_fake.message_text(replacement)
    == "Aguarde…\n<blockquote>⚙️ tool: first</blockquote>"
  assert string.contains(next, "\"message_id\":101")
  assert telegram_fake.message_text(next)
    == "Aguarde…\n<blockquote>⚙️ tool: first\n→ tool: second</blockquote>"
  assert telegram_fake.message_text(final) == "Resposta final"
  registry.stop_channels(channels)
}

pub fn an_unchanged_window_is_not_edited_again_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.queue(
    fake,
    "editMessageText",
    400,
    telegram_fake.error_body(400, "Bad Request: message is not modified"),
  )
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  let same_round = port.StreamToolRound(list.repeat(#("tool", "tool"), 8))
  process.send(events, same_round)
  process.send(events, same_round)
  process.send(events, port.StreamComplete(reply("Pronto")))

  assert process.receive(done, within: 5000) == Ok(Ok(Nil))
  let assert [
    #("sendRichMessage", _),
    #("editMessageText", window),
    #("sendRichMessage", final),
  ] = texts(requests, [])
  assert string.contains(telegram_fake.message_text(window), "⚙️ tool ×8")
  assert telegram_fake.message_text(final) == "Pronto"
  registry.stop_channels(channels)
}

pub fn a_window_rejected_for_length_is_shortened_once_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let too_long =
    telegram_fake.error_body(400, "Bad Request: message is too long")
  telegram_fake.queue(fake, "editMessageText", 400, too_long)
  telegram_fake.queue(
    fake,
    "editMessageText",
    400,
    telegram_fake.error_body(400, "Bad Request: message is not modified"),
  )
  telegram_fake.queue(fake, "editMessageText", 400, too_long)
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  let line = #("tool", "tool: " <> string.repeat("<", 60))
  let same_round = port.StreamToolRound(list.repeat(line, 8))
  process.send(events, same_round)
  process.send(events, same_round)
  process.send(events, port.StreamComplete(reply("Pronto")))

  assert process.receive(done, within: 5000) == Ok(Ok(Nil))
  let assert [
    #("sendRichMessage", _),
    #("editMessageText", long),
    #("editMessageText", short),
    #("editMessageText", repeated),
    #("sendRichMessage", _),
  ] = texts(requests, [])
  assert repeated == long
  assert string.length(telegram_fake.message_text(short))
    < string.length(telegram_fake.message_text(long))
  assert string.ends_with(telegram_fake.message_text(short), "…</blockquote>")
  registry.stop_channels(channels)
}

pub fn failure_to_edit_or_send_the_window_does_not_drop_the_reply_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  let rejected = telegram_fake.error_body(400, "Bad Request: window rejected")
  telegram_fake.queue(fake, "editMessageText", 400, rejected)
  telegram_fake.queue(fake, "sendMessage", 400, rejected)
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  process.send(events, tool_round("first"))
  process.send(events, port.StreamComplete(reply("Pronto")))

  assert process.receive(done, within: 5000) == Ok(Ok(Nil))
  let assert [
    #("sendRichMessage", _),
    #("editMessageText", _),
    #("sendMessage", _),
    #("sendRichMessage", final),
  ] = texts(requests, [])
  assert telegram_fake.message_text(final) == "Pronto"
  registry.stop_channels(channels)
}

pub fn an_unresponsive_tool_window_does_not_hold_the_final_reply_test() {
  let requests = process.new_subject()
  let fake = telegram_fake.start(requests)
  telegram_fake.hang(fake, "editMessageText")
  let channels = live_registry(fake)
  let #(events, done) = stream(channels, reply(""))
  process.send(events, tool_round("first"))
  process.send(events, port.StreamComplete(reply("Pronto")))

  // A timed-out edit may already have been applied: no second window is
  // sent, or a slow Telegram leaves a copy of the window per round.
  assert process.receive(done, within: 7000) == Ok(Ok(Nil))
  let assert [
    #("sendRichMessage", _),
    #("editMessageText", _),
    #("sendRichMessage", final),
  ] = texts(requests, [])
  assert telegram_fake.message_text(final) == "Pronto"
  registry.stop_channels(channels)
}
