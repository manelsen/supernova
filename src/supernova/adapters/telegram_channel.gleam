//// Telegram runtime: polling worker, update conversion, leaving
//// unauthorized groups, sending and streaming replies.

import gleam/erlang/process
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/adapters/model_picker
import supernova/adapters/start_hooks
import supernova/adapters/telegram
import supernova/adapters/telegram_tool_window as tool_window
import supernova/channel/channel_kit
import supernova/channel/chunking
import supernova/channel/coalescer/pure as coalescer_pure
import supernova/channel/health as channel_health
import supernova/channel/inbound_media
import supernova/channel/port
import supernova/config
import supernova/core/access/actor as access_actor
import supernova/core/audit_log/actor as audit_actor
import supernova/core/audit_log/types as audit_types
import supernova/core/closed_group/types as cg_types
import supernova/infra/safe_io

type TelegramWorker {
  TelegramWorker(done: process.Subject(Nil), ingress_done: process.Subject(Nil))
}

/// Telegram long polls last up to 30 seconds; a minute with no successful poll
/// means the channel is not receiving messages.
const telegram_max_silence_ms = 60_000

pub fn start_telegram_channel(
  telegram_cfg: config.TelegramConfig,
  handler: port.ChannelHandler,
  hooks: start_hooks.StartHooks,
  health: channel_health.ChannelHealth,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(#(port.ChannelAdapter, channel_kit.StreamSendFn), String) {
  case telegram_cfg.token {
    Some(token) -> {
      use poller_config <- result.try(case telegram_cfg.base_url {
        Some(base_url) ->
          telegram.check_base_url(base_url)
          |> result.map(fn(_) {
            telegram.with_base_url(telegram.new_config(token), base_url)
          })
        None -> Ok(telegram.new_config(token))
      })
      let send_fn = telegram_send(poller_config, hooks)
      let stream_send_fn = telegram_stream_send(poller_config, hooks)

      use poller <- result.try(
        telegram.start_poller(poller_config)
        |> result.map_error(fn(_) { "failed to start poller actor" }),
      )

      let max_silence_ms = case hooks.disable_telegram_polling {
        True -> None
        False -> Some(telegram_max_silence_ms)
      }
      channel_health.started(
        health,
        "telegram",
        max_silence_ms,
        channel_health.now_ms(),
      )
      let worker =
        start_telegram_worker(
          poller,
          handler,
          send_fn,
          stream_send_fn,
          hooks,
          poller_config,
          fn(outcome) {
            channel_health.report(
              health,
              "telegram",
              outcome,
              channel_health.now_ms(),
            )
          },
          ambiente:,
        )

      Ok(#(
        port.ChannelAdapter(
          name: "telegram",
          send: send_fn,
          stop_ingress: fn() {
            telegram.request_stop(poller)
            stop_telegram_ingress(worker, poller_config.polling_timeout)
          },
          stop: fn() {
            telegram.request_stop(poller)
            stop_telegram_worker(worker, poller_config.polling_timeout)
            Nil
          },
        ),
        stream_send_fn,
      ))
    }
    None -> Error("enabled but no token configured")
  }
}

/// The menu without a language, and in the languages most likely to hold
/// an old menu.
const menu_languages = [None, Some("pt"), Some("en")]

/// Publish the command menu people see when they tap "Menu": members' commands
/// for every chat, and the admins' longer list in each admin's private chat.
/// Telegram keeps whatever menu was set last, even by another program that
/// used the same token, so Supernova sets its own at every boot. Telegram
/// keeps one menu per scope and language, and a menu for the user's
/// language wins over the one without: the same menu also goes in the
/// languages another program is likely to have used. Failures are logged;
/// the menu is a convenience.
pub fn publish_menu(
  telegram_cfg: config.TelegramConfig,
  member_commands: List(#(String, String)),
  admin_commands: List(#(String, String)),
  admin_user_ids: List(String),
) -> Nil {
  case telegram_cfg.token {
    None -> Nil
    Some(token) -> {
      let api = case telegram_cfg.base_url {
        Some(base_url) ->
          telegram.with_base_url(telegram.new_config(token), base_url)
        None -> telegram.new_config(token)
      }
      let scopes =
        list.append(
          [
            #(telegram.DefaultScope, member_commands),
            #(telegram.AllPrivateChats, member_commands),
            #(telegram.AllGroupChats, member_commands),
          ],
          list.map(admin_user_ids, fn(id) {
            #(telegram.ChatScope(id), admin_commands)
          }),
        )
      list.each(scopes, fn(pair) {
        list.each(menu_languages, fn(language) {
          case telegram.set_my_commands(api, pair.1, pair.0, language) {
            Ok(Nil) -> Nil
            Error(error) ->
              safe_io.println(
                "warn: telegram menu not set: "
                <> telegram.describe_poll_error(error),
              )
          }
        })
      })
    }
  }
}

fn start_telegram_worker(
  poller: telegram.Poller,
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: channel_kit.StreamSendFn,
  hooks: start_hooks.StartHooks,
  telegram_config: telegram.Config,
  report_poll: fn(Result(Nil, String)) -> Nil,
  ambiente ambiente: cg_types.Ambiente,
) -> TelegramWorker {
  let done = process.new_subject()
  let ingress_done = process.new_subject()

  let _ =
    process.spawn_unlinked(fn() {
      case hooks.disable_telegram_polling {
        True -> {
          hooks.telegram_updates
          |> list.each(fn(update) {
            dispatch_telegram_update(
              handler,
              send_fn,
              stream_send_fn,
              update,
              telegram_config,
              hooks.leave_group,
              hooks.leave_retry_ms,
              hooks.leave_recheck_ms,
              hooks.registry_id,
              hooks.turn_hard_timeout_ms,
              hooks.bursts,
              ambiente:,
            )
          })
          process.send(ingress_done, Nil)
        }
        False -> {
          hooks.telegram_updates
          |> list.each(fn(update) {
            dispatch_telegram_update(
              handler,
              send_fn,
              stream_send_fn,
              update,
              telegram_config,
              hooks.leave_group,
              hooks.leave_retry_ms,
              hooks.leave_recheck_ms,
              hooks.registry_id,
              hooks.turn_hard_timeout_ms,
              hooks.bursts,
              ambiente:,
            )
          })

          let _ =
            telegram.start_polling_loop_reporting(
              poller,
              report_poll,
              fn(update) {
                dispatch_telegram_update(
                  handler,
                  send_fn,
                  stream_send_fn,
                  update,
                  telegram_config,
                  hooks.leave_group,
                  hooks.leave_retry_ms,
                  hooks.leave_recheck_ms,
                  hooks.registry_id,
                  hooks.turn_hard_timeout_ms,
                  hooks.bursts,
                  ambiente:,
                )
              },
            )
          process.send(ingress_done, Nil)
          Nil
        }
      }

      process.send(done, Nil)
    })

  TelegramWorker(done: done, ingress_done: ingress_done)
}

/// How long a stop waits for the polling loop. A long poll in flight can take
/// `polling_timeout` seconds; waiting for it would eat the shutdown budget.
/// Nothing is lost by not waiting: what that poll returns is only confirmed
/// to Telegram by a later `getUpdates`, so it comes back after the restart,
/// and the durable inbox answers it once.
pub fn stop_wait_ms(polling_timeout: Int) -> Int {
  int.min({ polling_timeout + 5 } * 1000, 2000)
}

fn stop_telegram_ingress(worker: TelegramWorker, polling_timeout: Int) -> Nil {
  let _ =
    process.receive(worker.ingress_done, within: stop_wait_ms(polling_timeout))
  Nil
}

fn stop_telegram_worker(worker: TelegramWorker, polling_timeout: Int) -> Nil {
  let _ = process.receive(worker.done, within: stop_wait_ms(polling_timeout))
  Nil
}

fn dispatch_telegram_update(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: channel_kit.StreamSendFn,
  update: telegram.Update,
  telegram_config: telegram.Config,
  leave_group: Option(fn(String) -> Bool),
  leave_retry_ms: List(Int),
  leave_recheck_ms: Int,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  bursts: Option(coalescer_pure.Settings),
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case update.my_chat_member {
    Some(member) ->
      maybe_leave_unauthorized_group(
        telegram_config,
        member,
        leave_group,
        leave_retry_ms,
        leave_recheck_ms,
        ambiente:,
      )
    None -> Nil
  }
  case telegram_update_to_inbound(update) {
    Ok(inbound) -> {
      let inbound = with_media(telegram_config, update, inbound, ambiente:)
      // A burst (a long paste the client split in 4096-character parts)
      // becomes one turn (PRD-R).
      channel_kit.dispatch_inbound_bursting(
        bursts,
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        registry_id,
        turn_hard_timeout_ms,
        ambiente:,
      )
    }
    Error(_) -> Nil
  }
}

/// The message's media fetched and tagged; without a data directory (no
/// runtime), the media become notes.
fn with_media(
  config: telegram.Config,
  update: telegram.Update,
  inbound: port.ChannelInbound,
  ambiente ambiente: cg_types.Ambiente,
) -> port.ChannelInbound {
  case update.message, inbound, ambiente.config() {
    Some(telegram.Message(media: [_, ..], ..) as message),
      port.InboundMessage(channel_message),
      Some(cfg)
    ->
      port.InboundMessage(
        port.ChannelMessage(
          ..channel_message,
          content: channel_message.content
            <> open_media(config, cfg.data_dir, message),
        ),
      )
    _, _, _ -> inbound
  }
}

fn maybe_leave_unauthorized_group(
  telegram_config: telegram.Config,
  member: telegram.ChatMemberUpdated,
  leave_group: Option(fn(String) -> Bool),
  leave_retry_ms: List(Int),
  leave_recheck_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let is_group = case member.chat.chat_type {
    telegram.GroupChat | telegram.SupergroupChat -> True
    _ -> False
  }
  let joined = case member.new_status {
    "member" | "administrator" -> True
    _ -> False
  }
  let chat_key = "telegram:" <> member.chat.id
  case is_group && joined {
    True ->
      case ambiente.chat_authorized_result(chat_key) {
        Ok(True) -> Nil
        Ok(False) ->
          leave_confirmed(
            telegram_config,
            member.chat.id,
            chat_key,
            leave_group,
            leave_retry_ms,
            ambiente:,
          )
        Error(_) -> {
          io.println(
            "warn: access lookup failed while checking chat " <> chat_key,
          )
          record_chat_check_failed(chat_key, ambiente:)
          schedule_leave_recheck(
            telegram_config,
            member,
            leave_group,
            leave_retry_ms,
            leave_recheck_ms,
            ambiente:,
          )
        }
      }
    False -> Nil
  }
}

fn leave_confirmed(
  telegram_config: telegram.Config,
  chat_id: String,
  chat_key: String,
  leave_group: Option(fn(String) -> Bool),
  retry_delays: List(Int),
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case leave_group {
    Some(leave) ->
      case leave(chat_id) {
        True -> record_leave_audit(chat_key, ambiente:)
        False ->
          schedule_leave_retry(
            telegram_config,
            chat_id,
            chat_key,
            leave_group,
            retry_delays,
            ambiente:,
          )
      }
    None ->
      case telegram.leave_chat(telegram_config, chat_id) {
        Ok(_) -> record_leave_audit(chat_key, ambiente:)
        Error(_) ->
          schedule_leave_retry(
            telegram_config,
            chat_id,
            chat_key,
            leave_group,
            retry_delays,
            ambiente:,
          )
      }
  }
}

fn schedule_leave_retry(
  telegram_config: telegram.Config,
  chat_id: String,
  chat_key: String,
  leave_group: Option(fn(String) -> Bool),
  retry_delays: List(Int),
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case retry_delays {
    [] -> {
      record_leave_failed(chat_key, ambiente:)
      alert_admins(
        "Não consegui sair do grupo não autorizado " <> chat_key <> ".",
        ambiente:,
      )
      Nil
    }
    [delay, ..rest] -> {
      let _ =
        process.spawn_unlinked(fn() {
          process.sleep(delay)
          // An admin may have authorized the group during the wait.
          case ambiente.chat_authorized_result(chat_key) {
            Ok(True) -> Nil
            Ok(False) ->
              leave_confirmed(
                telegram_config,
                chat_id,
                chat_key,
                leave_group,
                rest,
                ambiente:,
              )
            Error(_) -> {
              record_chat_check_failed(chat_key, ambiente:)
              schedule_leave_retry(
                telegram_config,
                chat_id,
                chat_key,
                leave_group,
                rest,
                ambiente:,
              )
            }
          }
        })
      Nil
    }
  }
}

fn schedule_leave_recheck(
  telegram_config: telegram.Config,
  member: telegram.ChatMemberUpdated,
  leave_group: Option(fn(String) -> Bool),
  retry_delays: List(Int),
  delay_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  process.spawn_unlinked(fn() {
    process.sleep(delay_ms)
    recheck_leave(telegram_config, member, leave_group, retry_delays, ambiente:)
  })
  Nil
}

fn recheck_leave(
  telegram_config: telegram.Config,
  member: telegram.ChatMemberUpdated,
  leave_group: Option(fn(String) -> Bool),
  retry_delays: List(Int),
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let chat_key = "telegram:" <> member.chat.id
  case ambiente.chat_authorized_result(chat_key) {
    Ok(True) -> Nil
    Ok(False) ->
      leave_confirmed(
        telegram_config,
        member.chat.id,
        chat_key,
        leave_group,
        retry_delays,
        ambiente:,
      )
    Error(_) -> {
      io.println(
        "warn: access lookup failed again while checking chat " <> chat_key,
      )
      record_chat_check_failed(chat_key, ambiente:)
    }
  }
}

fn record_leave_failed(
  chat_key: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case ambiente.audit() {
    None -> Nil
    Some(audit) ->
      audit_actor.log_entry(
        audit,
        audit_types.denied_entry(
          ambiente.now(),
          "telegram",
          "leave_failed",
          chat_key,
          "Telegram did not confirm the leave",
        ),
      )
  }
}

fn alert_admins(text: String, ambiente ambiente: cg_types.Ambiente) -> Nil {
  case ambiente.runtime() {
    None -> Nil
    Some(runtime) ->
      case access_actor.try_list_admins(runtime.access) {
        Ok([]) ->
          io.println(
            "warn: alert dropped because no effective admins are configured",
          )
        Ok(admins) ->
          list.each(admins, fn(admin) { runtime.send_alert(admin, text) })
        Error(_) -> {
          io.println("warn: alert dropped because access is unavailable")
          record_alert_dropped("access unavailable", ambiente:)
        }
      }
  }
}

fn record_alert_dropped(
  reason: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case ambiente.audit() {
    None -> Nil
    Some(audit) ->
      audit_actor.log_entry(
        audit,
        audit_types.denied_entry(
          ambiente.now(),
          "system",
          "alert_dropped",
          "admins",
          reason,
        ),
      )
  }
}

fn record_chat_check_failed(
  chat_key: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case ambiente.audit() {
    None -> Nil
    Some(audit) ->
      audit_actor.log_entry(
        audit,
        audit_types.denied_entry(
          ambiente.now(),
          "telegram",
          "chat_check_failed",
          chat_key,
          "access lookup unavailable",
        ),
      )
  }
}

fn record_leave_audit(
  chat_key: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case ambiente.audit() {
    None -> Nil
    Some(audit) ->
      audit_actor.log_entry(
        audit,
        audit_types.denied_entry(
          ambiente.now(),
          "telegram",
          "chat_denied",
          chat_key,
          "left unauthorized group",
        ),
      )
  }
}

fn telegram_update_to_inbound(
  update: telegram.Update,
) -> Result(port.ChannelInbound, port.ChannelError) {
  case update.message {
    Some(message) ->
      case message.from {
        Some(from) ->
          Ok(
            port.inbound_message(port.ChannelMessage(
              id: int.to_string(message.message_id),
              channel: "telegram",
              channel_id: message.chat.id,
              user_id: from.id,
              username: telegram_username(from),
              content: telegram_message_content(message),
              is_bot: from.is_bot,
              reply_to_id: telegram_reply_to_id(message.reply_to_message_id),
            )),
          )
        None -> Error(port.Ignored("telegram message missing sender"))
      }
    None ->
      case update.callback_query {
        Some(callback) ->
          case
            telegram_callback_query_to_inbound(
              callback,
              telegram_callback_query_message_id(callback.message),
            )
          {
            Ok(inbound) -> Ok(inbound)
            Error(error) -> Error(error)
          }
        None -> Error(port.Ignored("unsupported telegram update"))
      }
  }
}

fn telegram_callback_query_to_inbound(
  callback: telegram.CallbackQuery,
  source_message_id: Option(String),
) -> Result(port.ChannelInbound, port.ChannelError) {
  let telegram.CallbackQuery(
    id: callback_id,
    from: user,
    message: message,
    data: data,
    ..,
  ) = callback

  case message, data {
    Some(message), Some(callback_data) -> {
      let #(action_id, values) = telegram_callback_action(callback_data)

      Ok(
        port.inbound_interaction(port.ChannelInteractionMessage(
          channel: "telegram",
          channel_id: message.chat.id,
          user_id: user.id,
          username: telegram_username(user),
          is_bot: user.is_bot,
          event: port.ChannelInteractionEvent(
            id: callback_id,
            action_id: action_id,
            values: values,
            source_message_id: source_message_id,
          ),
        )),
      )
    }
    None, _ -> Error(port.Ignored("telegram callback query missing message"))
    _, None -> Error(port.Ignored("telegram callback query missing data"))
  }
}

fn telegram_callback_query_message_id(
  message: Option(telegram.Message),
) -> Option(String) {
  case message {
    Some(message) -> Some(int.to_string(message.message_id))
    None -> None
  }
}

/// The model list's data is `m:<value>`, short so that long model names
/// still fit in Telegram's 64 bytes. Other lists keep `<action>:<value>`.
fn select_callback_data(action_id: String, value: String) -> String {
  case action_id == model_picker.model_action {
    True -> model_select_short <> value
    False -> action_id <> ":" <> value
  }
}

const model_select_short = "m:"

fn telegram_callback_action(callback_data: String) -> #(String, List(String)) {
  // Buttons sent before the short form still carry the long prefix.
  let long_prefix = model_picker.model_action <> ":"
  case
    string.starts_with(callback_data, model_select_short),
    string.starts_with(callback_data, long_prefix)
  {
    True, _ -> #(model_picker.model_action, [
      string.drop_start(callback_data, string.length(model_select_short)),
    ])
    _, True -> #(model_picker.model_action, [
      string.drop_start(callback_data, string.length(long_prefix)),
    ])
    False, False -> #(callback_data, [])
  }
}

fn telegram_username(user: telegram.User) -> String {
  case user.username {
    Some(username) -> username
    None -> user.first_name
  }
}

fn telegram_message_content(message: telegram.Message) -> String {
  let said = case message.text {
    Some(text) -> text
    None ->
      case message.caption {
        Some(caption) -> caption
        None -> ""
      }
  }
  case said, message.notes {
    _, [] -> said
    "", notes -> string.join(notes, "\n")
    _, notes -> said <> "\n" <> string.join(notes, "\n")
  }
}

/// The media of a message, kept for the reader at the start of the turn
/// (PRD-A, A-11): fetched with `getFile`, checked by their bytes, and
/// tagged in the text. What cannot be opened becomes a note.
pub fn open_media(
  config: telegram.Config,
  data_dir: String,
  message: telegram.Message,
) -> String {
  list.map(message.media, fn(media) {
    "\n" <> open_one(config, data_dir, media, message.forwarded)
  })
  |> string.concat
}

fn open_one(
  config: telegram.Config,
  data_dir: String,
  media: telegram.Media,
  forwarded: Bool,
) -> String {
  let kept = fn(kind, mime, voice_note) {
    use url <- result.try(telegram.file_url(config, media.file_id))
    inbound_media.fetch(
      data_dir,
      url,
      inbound_media.Declared(
        kind: kind,
        mime: option.or(media.mime, mime),
        seconds: media.seconds,
        file_name: media.file_name,
        voice_note: voice_note,
        forwarded: forwarded,
      ),
    )
    |> result.map(fn(kept) { string.drop_start(inbound_media.tag_for(kept), 1) })
  }
  let attempt = case media.kind {
    telegram.Photo -> kept(inbound_media.Image, Some("image/jpeg"), False)
    telegram.StillSticker ->
      kept(inbound_media.Image, Some("image/webp"), False)
    telegram.Voice -> kept(inbound_media.Audio, Some("audio/ogg"), True)
    telegram.AudioFile -> kept(inbound_media.Audio, None, False)
    telegram.VideoFile | telegram.VideoNote | telegram.VideoSticker ->
      kept(inbound_media.Video, None, False)
    telegram.DocumentFile -> kept(inbound_media.Document, None, False)
    telegram.AnimatedSticker -> Error("Lottie")
  }
  case attempt, media.kind {
    Ok(tag), _ -> tag
    Error(_), telegram.AnimatedSticker -> "[uma figurinha animada]"
    Error(reason), kind -> "[" <> unopened(kind) <> ": " <> reason <> "]"
  }
}

fn unopened(kind: telegram.MediaKind) -> String {
  case kind {
    telegram.Photo | telegram.StillSticker ->
      "uma imagem que não consegui abrir"
    telegram.Voice -> "uma mensagem de voz que não consegui ouvir"
    telegram.AudioFile -> "um áudio que não consegui ouvir"
    telegram.DocumentFile -> "um documento que não consegui ler"
    _ -> "um vídeo que não consegui ver"
  }
}

fn telegram_reply_to_id(reply_to_message_id: Option(Int)) -> Option(String) {
  case reply_to_message_id {
    Some(message_id) -> Some(int.to_string(message_id))
    None -> None
  }
}

fn telegram_send(
  telegram_config: telegram.Config,
  hooks: start_hooks.StartHooks,
) -> fn(port.ChannelReply) -> Result(Nil, port.ChannelError) {
  fn(reply: port.ChannelReply) {
    channel_kit.measured_send("telegram", reply, fn() {
      let replies = chunking.split_reply(reply, chunking.telegram_max_length)

      case hooks.outbound_records {
        Some(recorder) ->
          channel_kit.record_reply_for_test(recorder, "telegram", replies)
        None ->
          channel_kit.send_chunked_replies(replies, send_telegram_part(
            telegram_config,
            _,
          ))
      }
    })
  }
}

fn telegram_stream_send(
  telegram_config: telegram.Config,
  hooks: start_hooks.StartHooks,
) -> channel_kit.StreamSendFn {
  fn(
    base_reply: port.ChannelReply,
    events: process.Subject(port.ChannelStreamEvent),
  ) {
    let keepalive_ms =
      channel_kit.normalize_typing_keepalive_ms(hooks.typing_keepalive_ms)
    channel_kit.measured_send("telegram", base_reply, fn() {
      case hooks.outbound_records {
        Some(recorder) ->
          channel_kit.record_stream_for_test(
            recorder,
            "telegram",
            base_reply,
            events,
            keepalive_ms,
            hooks.stream_timeout_ms,
          )
        None ->
          stream_telegram_reply(
            telegram_config,
            base_reply,
            events,
            keepalive_ms,
          )
      }
    })
  }
}

fn telegram_trigger_typing(
  telegram_config: telegram.Config,
  reply: port.ChannelReply,
) -> Result(Nil, port.ChannelError) {
  case
    telegram.send_chat_action(
      telegram_config,
      reply.channel_id,
      telegram.TypingAction,
    )
  {
    Ok(_) -> Ok(Nil)
    Error(error) -> Error(map_telegram_send_error(error))
  }
}

fn telegram_send_message(
  telegram_config: telegram.Config,
  reply: port.ChannelReply,
) -> Result(telegram.SentMessage, port.ChannelError) {
  case telegram_send_options(reply) {
    Error(error) -> Error(error)
    Ok(send_options) -> {
      let typing_result = case reply.typing {
        True -> telegram_trigger_typing(telegram_config, reply)
        False -> Ok(Nil)
      }

      case typing_result {
        Error(error) -> Error(error)
        Ok(_) ->
          case parse_optional_telegram_message_id(reply.edit_message_id) {
            Error(error) -> Error(error)
            Ok(edit_message_id) ->
              case
                telegram.send_or_edit_message(
                  telegram_config,
                  reply.channel_id,
                  reply.content,
                  edit_message_id,
                  send_options,
                )
              {
                Ok(message) -> Ok(message)
                Error(error) -> Error(map_telegram_send_error(error))
              }
          }
      }
    }
  }
}

fn send_telegram_part(
  config: telegram.Config,
  part: port.ChannelReply,
) -> Result(Nil, port.ChannelError) {
  telegram_send_message(config, part) |> result.replace(Nil)
}

fn telegram_send_options(
  reply: port.ChannelReply,
) -> Result(telegram.SendMessageOptions, port.ChannelError) {
  let options = telegram.new_send_options()

  let options = case reply.interactive {
    Some(interactive) ->
      telegram.with_reply_markup(options, telegram_reply_markup(interactive))
    None -> options
  }

  let options_result = case reply.reply_to_id {
    Some(reply_to_id) ->
      case int.parse(reply_to_id) {
        Ok(message_id) -> Ok(telegram.with_reply_to(options, message_id))
        Error(_) ->
          Error(port.SendFailed("invalid telegram reply_to_id: " <> reply_to_id))
      }
    None -> Ok(options)
  }

  case options_result, reply.thread_id {
    Ok(current_options), Some(thread_id) ->
      case int.parse(thread_id) {
        Ok(message_thread_id) ->
          Ok(telegram.with_message_thread_id(current_options, message_thread_id))
        Error(_) ->
          Error(port.SendFailed("invalid telegram thread_id: " <> thread_id))
      }
    Ok(current_options), None -> Ok(current_options)
    Error(error), _ -> Error(error)
  }
}

fn stream_telegram_reply(
  telegram_config: telegram.Config,
  base_reply: port.ChannelReply,
  events: process.Subject(port.ChannelStreamEvent),
  keepalive_ms: Int,
) -> Result(Nil, port.ChannelError) {
  let placeholder =
    port.ChannelReply(..base_reply, content: "Thinking...", typing: True)

  use placeholder_message <- result.try(telegram_send_message(
    telegram_config,
    placeholder,
  ))

  consume_telegram_stream_events(
    telegram_config,
    base_reply,
    events,
    StreamMessage(placeholder_message.message_id, #("", None), None),
    channel_kit.stream_timeout_ms,
    keepalive_ms,
  )
}

/// What the person sees of a streamed message: its text and its buttons.
type Rendered =
  #(String, Option(port.ChannelInteractiveReply))

type StreamMessage {
  StreamMessage(
    message_id: Int,
    last: Rendered,
    window: Option(tool_window.Window),
  )
}

fn rendered(reply: port.ChannelReply) -> Rendered {
  #(reply.content, reply.interactive)
}

fn consume_telegram_stream_events(
  telegram_config: telegram.Config,
  base_reply: port.ChannelReply,
  events: process.Subject(port.ChannelStreamEvent),
  state: StreamMessage,
  remaining_ms: Int,
  keepalive_ms: Int,
) -> Result(Nil, port.ChannelError) {
  let wait_ms = channel_kit.stream_wait_ms(remaining_ms, keepalive_ms)
  let next = fn(state) {
    consume_telegram_stream_events(
      telegram_config,
      base_reply,
      events,
      state,
      remaining_ms,
      keepalive_ms,
    )
  }

  case process.receive(events, within: wait_ms), state.window {
    Ok(port.StreamToolRound(calls)), window -> {
      let window =
        option.unwrap(window, tool_window.new()) |> tool_window.add_round(calls)
      next(update_tool_window(telegram_config, base_reply, state, window))
    }
    Ok(port.StreamUpdate(_)), Some(_) -> next(state)
    Ok(port.StreamUpdate(reply)), None ->
      case
        rendered(reply) != state.last
        && channel_kit.stream_update_fits("telegram", reply.content)
      {
        True -> {
          let next_reply =
            port.ChannelReply(
              ..reply,
              edit_message_id: Some(int.to_string(state.message_id)),
            )
          use _ <- result.try(
            case send_telegram_part(telegram_config, next_reply) {
              Error(error) ->
                case channel_kit.is_message_not_modified(error) {
                  True -> Ok(Nil)
                  False -> Error(error)
                }
              Ok(_) -> Ok(Nil)
            },
          )
          next(StreamMessage(..state, last: rendered(reply)))
        }
        False -> next(state)
      }
    Ok(port.StreamComplete(reply)), Some(_) ->
      port.ChannelReply(..reply, edit_message_id: None)
      |> chunking.split_reply(chunking.telegram_max_length)
      |> channel_kit.send_chunked_replies(send_telegram_part(telegram_config, _))
    Ok(port.StreamComplete(reply)), None ->
      case rendered(reply) == state.last {
        True -> Ok(Nil)
        False ->
          channel_kit.finish_stream_in_parts(
            reply,
            int.to_string(state.message_id),
            chunking.telegram_max_length,
            send_telegram_part(telegram_config, _),
          )
      }
    Ok(port.StreamFailure(error)), _ -> Error(error)
    Error(_), window ->
      case remaining_ms <= wait_ms {
        True -> {
          let edit_message_id = case window {
            Some(_) -> None
            None -> Some(int.to_string(state.message_id))
          }
          let timeout_reply =
            port.ChannelReply(
              ..base_reply,
              content: "Streaming timed out",
              edit_message_id: edit_message_id,
              typing: False,
            )
          let _ = telegram_send_message(telegram_config, timeout_reply)
          Error(port.SendFailed("stream timed out"))
        }
        False -> {
          use _ <- result.try(telegram_trigger_typing(
            telegram_config,
            base_reply,
          ))
          consume_telegram_stream_events(
            telegram_config,
            base_reply,
            events,
            state,
            remaining_ms - wait_ms,
            keepalive_ms,
          )
        }
      }
  }
}

fn update_tool_window(
  config: telegram.Config,
  reply: port.ChannelReply,
  state: StreamMessage,
  window: tool_window.Window,
) -> StreamMessage {
  let state = StreamMessage(..state, window: Some(window))
  let text = tool_window.render(window)
  case text == state.last.0 {
    True -> state
    False -> {
      let sent = {
        use options <- result.try(telegram_send_options(reply))
        let options =
          options
          |> telegram.with_parse_mode(telegram.ParseModeHTML)
          |> telegram.with_disable_notification(True)
        let shorter = tool_window.render_shorter(window)
        let retry = case shorter == state.last.0 {
          True -> None
          False -> Some(shorter)
        }
        deliver_tool_window(
          config,
          reply.channel_id,
          options,
          Some(state.message_id),
          text,
          retry,
        )
      }
      case sent {
        Ok(#(id, text)) ->
          StreamMessage(..state, message_id: id, last: #(text, None))
        Error(_) -> state
      }
    }
  }
}

fn deliver_tool_window(
  config: telegram.Config,
  chat_id: String,
  options: telegram.SendMessageOptions,
  message_id: Option(Int),
  text: String,
  shorter: Option(String),
) -> Result(#(Int, String), port.ChannelError) {
  let sent =
    telegram.send_or_edit_status(config, chat_id, text, message_id, options)
  case sent {
    Ok(message) -> Ok(#(message.message_id, text))
    Error(error) -> {
      let channel_error = map_telegram_send_error(error)
      case
        message_id,
        channel_kit.is_message_not_modified(channel_error),
        window_too_long(error),
        shorter
      {
        Some(id), True, _, _ -> Ok(#(id, text))
        _, _, True, Some(shorter) ->
          deliver_tool_window(
            config,
            chat_id,
            options,
            message_id,
            shorter,
            None,
          )
        Some(_), _, False, _ ->
          case refused(error) {
            True ->
              deliver_tool_window(config, chat_id, options, None, text, shorter)
            False -> Error(channel_error)
          }
        _, _, _, _ -> Error(channel_error)
      }
    }
  }
}

/// Telegram answered and refused the edit. A timeout or a network error may
/// have reached it, and a new window would then be a copy of the edited one
/// (the same rule as `telegram.retry_as_plain`).
fn refused(error: telegram.TelegramError) -> Bool {
  case error {
    telegram.ApiError(..) -> True
    _ -> False
  }
}

fn window_too_long(error: telegram.TelegramError) -> Bool {
  case error {
    telegram.MessageTooLongError -> True
    telegram.ApiError(400, description) -> {
      let description = string.lowercase(description)
      string.contains(description, "too long")
      || string.contains(description, "message_too_long")
    }
    _ -> False
  }
}

/// Telegram refuses the whole message when a button's `callback_data` is
/// longer than this many bytes.
const max_callback_data_bytes = 64

fn telegram_reply_markup(
  interactive: port.ChannelInteractiveReply,
) -> telegram.ReplyMarkup {
  interactive.blocks
  |> list.fold([], fn(rows, block) {
    case block {
      port.InteractionText(_) -> rows
      port.InteractionButtons(buttons) -> [
        list.map(buttons, telegram_button),
        ..rows
      ]
      // One option per row: model names are long, and side by side they
      // get cut.
      port.InteractionSelect(action_id, _, options) ->
        list.fold(options, rows, fn(rows, option) {
          [
            [
              telegram.inline_keyboard_button(
                port.select_option_label(option),
                select_callback_data(
                  action_id,
                  port.select_option_value(option),
                ),
              ),
            ],
            ..rows
          ]
        })
    }
  })
  |> list.reverse
  |> list.map(fn(row) { list.filter(row, fits_callback_data) })
  |> list.filter(fn(row) { row != [] })
  |> telegram.inline_keyboard
}

/// A button whose data does not fit is left out, so the rest of the message
/// still reaches the person.
fn fits_callback_data(button: telegram.InlineKeyboardButton) -> Bool {
  let size = string.byte_size(button.callback_data)
  case size <= max_callback_data_bytes {
    True -> True
    False -> {
      io.println(
        "warn: telegram button left out, callback_data has "
        <> int.to_string(size)
        <> " bytes (limit 64): "
        <> button.text,
      )
      False
    }
  }
}

fn telegram_button(
  button: port.ChannelButton,
) -> telegram.InlineKeyboardButton {
  telegram.inline_keyboard_button(
    port.button_label(button),
    port.button_action_id(button),
  )
}

fn parse_optional_telegram_message_id(
  message_id: Option(String),
) -> Result(Option(Int), port.ChannelError) {
  case message_id {
    None -> Ok(None)
    Some(value) ->
      case int.parse(value) {
        Ok(parsed) -> Ok(Some(parsed))
        Error(_) ->
          Error(port.SendFailed("invalid telegram edit_message_id: " <> value))
      }
  }
}

fn map_telegram_send_error(error: telegram.TelegramError) -> port.ChannelError {
  case error {
    telegram.RateLimitError(retry_after) ->
      port.RateLimited(retry_after_seconds: retry_after)
    telegram.InvalidTokenError -> port.NotConnected
    _ -> port.SendFailed(telegram_error_to_string(error))
  }
}

fn telegram_error_to_string(error: telegram.TelegramError) -> String {
  case error {
    telegram.HttpError(message) -> message
    telegram.JsonDecodeError(message) -> message
    telegram.ApiError(code, description) ->
      "api error " <> int.to_string(code) <> ": " <> description
    telegram.RateLimitError(retry_after) ->
      "rate limited for " <> int.to_string(retry_after) <> " seconds"
    telegram.InvalidTokenError -> "invalid token"
    telegram.NetworkError(message) -> message
    telegram.TimeoutError -> "timeout"
    telegram.MessageTooLongError -> "message too long"
    telegram.InvalidParseModeError -> "invalid parse mode"
  }
}

/// Delete a message in a chat (PRD-K, K-08).
pub fn delete_message(
  telegram_cfg: config.TelegramConfig,
  chat_id: String,
  message_id: String,
) -> Result(Nil, String) {
  case telegram_cfg.token {
    None -> Error("telegram is not configured")
    Some(token) -> {
      let api = case telegram_cfg.base_url {
        Some(base_url) ->
          telegram.with_base_url(telegram.new_config(token), base_url)
        None -> telegram.new_config(token)
      }
      telegram.delete_message(api, chat_id, message_id)
      |> result.map_error(fn(e) { string.inspect(e) })
    }
  }
}
