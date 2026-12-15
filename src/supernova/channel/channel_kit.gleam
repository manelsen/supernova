//// Plumbing shared by the channel runtimes: start hooks, turn dispatch and
//// generic streaming. Nothing here knows a specific channel.

import exception
import gleam/erlang/process
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/channel/catalog
import supernova/channel/chat_lanes
import supernova/channel/chunking
import supernova/channel/coalescer
import supernova/channel/coalescer/pure as coalescer_pure
import supernova/channel/inbox
import supernova/channel/media_reading
import supernova/channel/port
import supernova/channel/turn_latency
import supernova/channel/voice
import supernova/core/agent_identity
import supernova/core/closed_group/types as cg_types
import supernova/core/preferences
import supernova/infra/safe_io
import supernova/metrics/record

/// Optional hooks for deterministic bootstrap tests.
/// Where the Discord channel connects (PRD-D). Tests never reach Discord:
/// they turn the gateway off or point it at a local fake.
pub type DiscordGatewayHook {
  DiscordGatewayLive
  DiscordGatewayOff
  DiscordGatewayAt(gateway_url: String, api_url: String)
}

/// The two recorded lists carry each channel's own event type, which this
/// module does not know: the channel names it (`adapters/start_hooks`).
pub type StartHooks(discord_event, telegram_update) {
  StartHooks(
    discord_events: List(discord_event),
    discord_gateway: DiscordGatewayHook,
    telegram_updates: List(telegram_update),
    slack_inbound_events: List(port.ChannelInbound),
    matrix_inbound_events: List(port.ChannelInbound),
    disable_telegram_polling: Bool,
    typing_keepalive_ms: Int,
    /// Timeout of recorded (test) streams. Live streams always wait
    /// `stream_timeout_ms` (60 s).
    stream_timeout_ms: Int,
    turn_hard_timeout_ms: Int,
    registry_id: String,
    outbound_records: Option(process.Subject(OutboundRecord)),
    leave_group: Option(fn(String) -> Bool),
    leave_retry_ms: List(Int),
    /// Wait before checking a group again when access was unavailable.
    leave_recheck_ms: Int,
    /// Waits of a burst of messages from a person, joined into one turn
    /// (PRD-R). `None` runs one turn per message, as tests that wait for
    /// each turn expect.
    bursts: Option(coalescer_pure.Settings),
  )
}

/// Test-only outbound observation record for channel runtime sends/edits.
pub type OutboundRecord {
  OutboundRecord(
    channel: String,
    action: String,
    content: String,
    message_id: Option(String),
  )
}

pub type StreamSendFn =
  fn(port.ChannelReply, process.Subject(port.ChannelStreamEvent)) ->
    Result(Nil, port.ChannelError)

const default_typing_keepalive_ms = 4000

pub const stream_timeout_ms = 60_000

pub const turn_hard_timeout_ms = 300_000

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
pub fn current_timestamp() -> Int

// ============================================================================
// Public API
// ============================================================================

/// Build empty bootstrap hooks for production startup.
pub fn no_start_hooks() -> StartHooks(discord_event, telegram_update) {
  StartHooks(
    discord_events: [],
    discord_gateway: DiscordGatewayLive,
    telegram_updates: [],
    slack_inbound_events: [],
    matrix_inbound_events: [],
    disable_telegram_polling: False,
    typing_keepalive_ms: default_typing_keepalive_ms,
    stream_timeout_ms: 60_000,
    turn_hard_timeout_ms: turn_hard_timeout_ms,
    registry_id: "",
    outbound_records: None,
    leave_group: None,
    leave_retry_ms: [5000, 30_000, 120_000],
    leave_recheck_ms: 30_000,
    bursts: Some(coalescer_pure.default_settings()),
  )
}

/// Hand the inbound turn to the lane of its chat and return immediately.
///
/// The polling loop must never wait for a turn: a slow LLM or tool call
/// would hold every other chat of the channel. Turns of the same chat stay
/// ordered inside their lane.
///
/// A message goes through the durable inbox first (when one is running): it
/// is written to disk before entering the lane and marked done when its turn
/// ends, and a message the channel delivers twice is answered once.
pub fn dispatch_inbound(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let _ =
    dispatch_inbound_outcome(
      handler,
      send_fn,
      stream_send_fn,
      inbound,
      registry_id,
      turn_hard_timeout_ms,
      ambiente:,
    )
  Nil
}

/// What became of a message handed to `dispatch_inbound_outcome`.
pub type Dispatched {
  /// In the chat's lane: the turn runs, and its replies go through the
  /// send functions.
  Queued
  /// The channel delivered it before: nothing runs.
  Duplicate
  /// The chat's lane is full, or there are too many lanes: nothing runs.
  Refused
  /// Supernova is stopping: it stays in the inbox and runs after restart.
  Stopping
}

/// Like `dispatch_inbound`, telling what became of the message. A caller
/// that waits for the turn (the sim channel) needs to know when there is
/// no turn to wait for.
pub fn dispatch_inbound_outcome(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Dispatched {
  case admit(inbound) {
    False -> Duplicate
    True ->
      dispatch_admitted(
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        registry_id,
        turn_hard_timeout_ms,
        ambiente:,
      )
  }
}

/// Answer a message the inbox kept from before a restart. It is already on
/// disk, so it skips the duplicate check that would otherwise drop it.
pub fn dispatch_recovered(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  message: port.ChannelMessage,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let _ =
    dispatch_admitted(
      handler,
      send_fn,
      stream_send_fn,
      port.InboundMessage(message),
      registry_id,
      turn_hard_timeout_ms,
      ambiente:,
    )
  Nil
}

/// Record a message in the inbox; False when the channel delivered it again.
/// An inbox that does not answer (a stuck disk) must not take the channel
/// down with it: the message goes on, unrecorded, and the log says so.
fn admit(inbound: port.ChannelInbound) -> Bool {
  case inbound, inbox.global() {
    port.InboundMessage(message), Some(box) ->
      case
        exception.rescue(fn() {
          inbox.receive(box, message, current_timestamp())
        })
      {
        Ok(True) -> True
        Ok(False) -> {
          record.count("inbox_duplicates_total", [
            #("channel", message.channel),
          ])
          False
        }
        Error(_) -> {
          safe_io.println(
            "warn: inbox did not answer; message not kept channel="
            <> message.channel,
          )
          True
        }
      }
    _, _ -> True
  }
}

/// Like `dispatch_inbound`, for a message a person sent through a channel:
/// text sent in a burst (a long paste the client split, or several quick
/// messages) becomes one turn (PRD-R). Each part enters the inbox when it
/// arrives; the turn runs once no new part came for a short wait, and its
/// end clears every part. A message that does not join (a command, media,
/// an interaction) releases the waiting burst first and then goes as usual.
/// What the core produces itself (the agenda, a recovered message) keeps
/// `dispatch_inbound`: it is not a person typing. Without `bursts` (the
/// start hooks of a test), it is `dispatch_inbound`.
pub fn dispatch_inbound_bursting(
  bursts: Option(coalescer_pure.Settings),
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case bursts {
    Some(settings) ->
      dispatch_inbound_coalesced_with(
        settings,
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        registry_id,
        turn_hard_timeout_ms,
        ambiente:,
      )
    None ->
      dispatch_inbound(
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        registry_id,
        turn_hard_timeout_ms,
        ambiente:,
      )
  }
}

/// `dispatch_inbound_bursting` with the waits of a burst.
pub fn dispatch_inbound_coalesced_with(
  settings: coalescer_pure.Settings,
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let key = chat_lanes.key_for_registry(registry_id, inbound)
  case inbound {
    port.InboundMessage(message) ->
      case coalescer_pure.joins(message) {
        True ->
          case admit(inbound) {
            // The channel delivered this part before: it is already in
            // the burst, or was answered.
            False -> Nil
            True ->
              coalescer.add(key, message, settings, fn(merged, parts) {
                release_burst(
                  handler,
                  send_fn,
                  stream_send_fn,
                  merged,
                  parts,
                  registry_id,
                  turn_hard_timeout_ms,
                  ambiente:,
                )
              })
          }
        False -> {
          coalescer.flush_now(key)
          dispatch_inbound(
            handler,
            send_fn,
            stream_send_fn,
            inbound,
            registry_id,
            turn_hard_timeout_ms,
            ambiente:,
          )
        }
      }
    port.InboundInteraction(_) -> {
      coalescer.flush_now(key)
      dispatch_inbound(
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        registry_id,
        turn_hard_timeout_ms,
        ambiente:,
      )
    }
  }
}

/// A burst whose wait ended goes to its lane as one message; its parts are
/// already in the inbox.
fn release_burst(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  merged: port.ChannelMessage,
  parts: List(port.ChannelMessage),
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case parts {
    [_, _, ..] ->
      record.count("channel_bursts_joined_total", [
        #("channel", merged.channel),
      ])
    _ -> Nil
  }
  let _ =
    dispatch_admitted_finishing(
      handler,
      send_fn,
      stream_send_fn,
      port.InboundMessage(merged),
      registry_id,
      turn_hard_timeout_ms,
      fn() { list.each(parts, fn(part) { finish(port.InboundMessage(part)) }) },
      ambiente:,
    )
  Nil
}

/// The turn of a message ended, answered or not: it leaves the inbox.
fn finish(inbound: port.ChannelInbound) -> Nil {
  case inbound, inbox.global() {
    port.InboundMessage(message), Some(box) ->
      inbox.done(box, inbox.key(message), current_timestamp())
    _, _ -> Nil
  }
}

fn dispatch_admitted(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Dispatched {
  dispatch_admitted_finishing(
    handler,
    send_fn,
    stream_send_fn,
    inbound,
    registry_id,
    turn_hard_timeout_ms,
    fn() { finish(inbound) },
    ambiente:,
  )
}

/// Like `dispatch_admitted`, with what to clear from the inbox when the
/// turn ends: a burst clears every part, not only the message of the turn.
fn dispatch_admitted_finishing(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  registry_id: String,
  turn_hard_timeout_ms: Int,
  on_finish: fn() -> Nil,
  ambiente ambiente: cg_types.Ambiente,
) -> Dispatched {
  let key = chat_lanes.key_for_registry(registry_id, inbound)
  let #(channel, kind) = case inbound {
    port.InboundMessage(message) -> #(message.channel, "message")
    port.InboundInteraction(interaction) -> #(
      interaction.channel,
      "interaction",
    )
  }
  record.count("channel_messages_total", [
    #("channel", channel),
    #("kind", kind),
  ])
  let submit = fn() {
    chat_lanes.submit_outcome(key, fn() {
      run_inbound_turn(
        handler,
        send_fn,
        stream_send_fn,
        inbound,
        key,
        turn_hard_timeout_ms,
        ambiente:,
      )
      on_finish()
    })
  }
  case submit() {
    chat_lanes.Accepted -> Queued
    // Supernova is stopping: the message stays pending in the inbox and is
    // answered after the restart.
    chat_lanes.Draining -> Stopping
    // Too many pending turns in this chat, or too many chats at once. The
    // message is not marked done: it is submitted again in the background,
    // and stays pending in the inbox until a lane takes it (PRD-E, E-01).
    chat_lanes.Rejected -> {
      record.count("chat_lane_rejected_total", [#("channel", channel)])
      let _ =
        process.spawn_unlinked(fn() {
          retry_rejected(submit, process.sleep, fn() {
            notify_busy(send_fn, inbound)
          })
        })
      Refused
    }
  }
}

/// How a refused turn ended.
pub type RetryEnd {
  /// A later try was taken (`Accepted`) or Supernova began stopping
  /// (`Draining`).
  Retried(chat_lanes.Outcome)
  /// No lane took it in time; the message stays pending in the inbox and
  /// is answered after the next start.
  GaveUp
}

/// Waits before each new try: about two minutes, growing.
const growing_waits = [1000, 2000, 4000, 8000, 16_000, 32_000, 64_000]

/// After the notice: one try every two minutes, ten times.
const later_wait = 120_000

const later_tries = 10

/// Submit a refused turn again. `wait` sleeps (injected for tests);
/// `notify` tells the person, once, when the growing waits are over.
pub fn retry_rejected(
  submit: fn() -> chat_lanes.Outcome,
  wait: fn(Int) -> Nil,
  notify: fn() -> Nil,
) -> RetryEnd {
  case try_after(submit, wait, growing_waits) {
    Ok(outcome) -> Retried(outcome)
    Error(Nil) -> {
      notify()
      case try_after(submit, wait, list.repeat(later_wait, later_tries)) {
        Ok(outcome) -> Retried(outcome)
        Error(Nil) -> GaveUp
      }
    }
  }
}

fn try_after(
  submit: fn() -> chat_lanes.Outcome,
  wait: fn(Int) -> Nil,
  waits: List(Int),
) -> Result(chat_lanes.Outcome, Nil) {
  case waits {
    [] -> Error(Nil)
    [ms, ..rest] -> {
      wait(ms)
      case submit() {
        chat_lanes.Rejected -> try_after(submit, wait, rest)
        other -> Ok(other)
      }
    }
  }
}

/// One short notice to the person whose message is waiting for a lane.
fn notify_busy(
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  inbound: port.ChannelInbound,
) -> Nil {
  case busy_notice(inbound) {
    Some(reply) -> {
      let _ = send_fn(reply)
      Nil
    }
    None -> Nil
  }
}

/// The notice for a message still waiting for a lane; an interaction (a
/// button press) gets none.
pub fn busy_notice(inbound: port.ChannelInbound) -> Option(port.ChannelReply) {
  case inbound {
    port.InboundMessage(message) ->
      Some(port.reply(
        to: message,
        content: "Estou com muitas mensagens agora; já te respondo.",
      ))
    port.InboundInteraction(_) -> None
  }
}

fn run_inbound_turn(
  handler: port.ChannelHandler,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  stream_send_fn: StreamSendFn,
  inbound: port.ChannelInbound,
  chat_key: String,
  turn_hard_timeout_ms: Int,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  let started = current_timestamp()
  let channel = case inbound {
    port.InboundMessage(message) -> message.channel
    port.InboundInteraction(interaction) -> interaction.channel
  }
  let stream_events = process.new_subject()
  // Audio, video and documents become text before the turn (PRD-A, A-04).
  let inbound = media_reading.prepare_turn(inbound, send_fn, ambiente:)

  let voice_for = wants_voice(inbound)

  let #(handled, shell) =
    call_in_shell(handler, inbound, stream_events, turn_hard_timeout_ms)
  let #(outcome, gave_up) = case handled, voice_for {
    // The person asked for voice (PRD-A, A-06): the answer, whole, goes
    // as a voice note; text if speaking fails.
    Ok(port.ImmediateReply(reply)), Some(#(settings, principal)) ->
      case voice_or_text(settings, principal, reply, send_fn) {
        Ok(_) -> #("replied", False)
        Error(error) -> #(send_failed(channel, error), False)
      }
    Ok(port.StreamReply(base_reply)), Some(#(settings, principal)) ->
      case await_whole(stream_events, base_reply, stream_timeout_ms) {
        Ok(reply) ->
          case voice_or_text(settings, principal, reply, send_fn) {
            Ok(_) -> #("replied", False)
            Error(error) -> #(send_failed(channel, error), False)
          }
        Error(error) -> #(send_failed(channel, error), False)
      }
    Ok(port.ImmediateReply(reply)), None ->
      case send_fn(reply) {
        Ok(_) -> #("replied", False)
        Error(error) -> #(send_failed(channel, error), False)
      }
    Ok(port.StreamReply(base_reply)), None -> {
      case stream_send_fn(base_reply, stream_events) {
        Ok(_) -> #("streamed", False)
        Error(port.SendFailed("stream timed out")) -> {
          let gave_up =
            await_late_terminal(
              stream_events,
              send_fn,
              base_reply,
              chat_key,
              current_timestamp() + turn_hard_timeout_ms,
            )
          #("stream_timeout", gave_up)
        }
        Error(error) -> #(send_failed(channel, error), False)
      }
    }
    Error(port.Ignored(_)), _ -> #("ignored", False)
    Error(_), _ -> #("handler_error", False)
  }
  // A turn the lane gives up on is stopped, and its tool calls with it.
  end_shell(shell, gave_up)
  record.duration_ms("turn_duration_seconds", current_timestamp() - started, [
    #("channel", channel),
    #("outcome", outcome),
  ])
}

const turn_outcomes = [
  "replied", "streamed", "stream_timeout", "send_error", "ignored",
  "handler_error",
]

const send_error_kinds = [
  "send_failed",
  "rate_limited",
  "not_connected",
  "other",
]

/// Publish a channel's series at zero, so the first event after a restart is
/// counted too (see `record.declare`). Called at boot for every channel.
pub fn declare_metrics(channel: String) -> Nil {
  list.each(["message", "interaction"], fn(kind) {
    record.declare("channel_messages_total", [
      #("channel", channel),
      #("kind", kind),
    ])
  })
  record.declare("chat_lane_rejected_total", [#("channel", channel)])
  record.declare("inbox_duplicates_total", [#("channel", channel)])
  record.declare("channel_poll_errors_total", [#("channel", channel)])
  list.each(send_error_kinds, fn(kind) {
    record.declare("channel_send_errors_total", [
      #("channel", channel),
      #("error", kind),
    ])
  })
  list.each(turn_outcomes, fn(outcome) {
    record.declare_duration("turn_duration_seconds", [
      #("channel", channel),
      #("outcome", outcome),
    ])
  })
}

/// A reply that did not reach the person: counted and logged, never silent.
fn send_failed(channel: String, error: port.ChannelError) -> String {
  let kind = case error {
    port.RateLimited(_) -> "rate_limited"
    port.NotConnected -> "not_connected"
    port.SendFailed(_) -> "send_failed"
    _ -> "other"
  }
  record.count("channel_send_errors_total", [
    #("channel", channel),
    #("error", kind),
  ])
  safe_io.println(
    "warn: reply not delivered channel=" <> channel <> " error=" <> kind,
  )
  "send_error"
}

/// Waits for the end of a turn whose stream timed out, until `deadline`.
/// True when the lane gives up on it (PRD-F, F-04).
fn await_late_terminal(
  events: process.Subject(port.ChannelStreamEvent),
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  base_reply: port.ChannelReply,
  chat_key: String,
  deadline: Int,
) -> Bool {
  let remaining = deadline - current_timestamp()
  let give_up = fn() {
    io.println("error: chat lane turn hard timeout key=" <> chat_key)
    True
  }
  case remaining <= 0 {
    True -> give_up()
    False ->
      case process.receive(events, within: remaining) {
        Ok(port.StreamComplete(reply)) -> {
          case string.trim(reply.content) {
            "" -> Nil
            _ -> {
              let _ =
                send_fn(
                  port.ChannelReply(
                    ..base_reply,
                    content: reply.content,
                    edit_message_id: None,
                    typing: False,
                  ),
                )
              Nil
            }
          }
          False
        }
        Ok(port.StreamFailure(_)) -> False
        Ok(port.StreamUpdate(_)) | Ok(port.StreamToolRound(_)) ->
          await_late_terminal(events, send_fn, base_reply, chat_key, deadline)
        Error(_) -> give_up()
      }
  }
}

/// The handler of one turn runs in a shell process (PRD-F, F-04). The turn
/// the handler starts is linked to it, so the lane can stop the turn, and
/// through the guards its tool calls, by stopping the shell when it gives
/// up. On a turn that ends, the shell is released and exits normally,
/// which leaves the turn to finish its own work (history, journal).
type Shell {
  Shell(pid: process.Pid, release: process.Subject(Nil))
}

type ShellReply {
  ShellReply(
    result: Result(port.ChannelHandlerResult, port.ChannelError),
    release: process.Subject(Nil),
  )
}

fn call_in_shell(
  handler: port.ChannelHandler,
  inbound: port.ChannelInbound,
  stream_events: process.Subject(port.ChannelStreamEvent),
  limit_ms: Int,
) -> #(Result(port.ChannelHandlerResult, port.ChannelError), Option(Shell)) {
  let lane = process.self()
  let reply = process.new_subject()
  let pid =
    process.spawn_unlinked(fn() {
      let release = process.new_subject()
      let lane_down = process.monitor(lane)
      process.send(reply, ShellReply(handler(inbound, stream_events), release))
      let ended =
        process.new_selector()
        |> process.select_map(release, fn(_) { True })
        |> process.select_specific_monitor(lane_down, fn(_) { False })
        |> process.selector_receive_forever
      case ended {
        // The lane finished the turn: leave it to end on its own.
        True -> Nil
        // The lane is gone: nobody will deliver this turn.
        False -> process.kill(process.self())
      }
    })
  let shell_down = process.monitor(pid)
  let answer =
    process.new_selector()
    |> process.select_map(reply, Ok)
    |> process.select_specific_monitor(shell_down, fn(down) { Error(down) })
    |> process.selector_receive(limit_ms)
  process.demonitor_process(shell_down)
  case answer {
    Ok(Ok(ShellReply(result, release))) -> #(
      result,
      Some(Shell(pid: pid, release: release)),
    )
    Ok(Error(down)) -> #(
      Error(port.SendFailed("handler crashed: " <> string.inspect(down.reason))),
      None,
    )
    Error(Nil) -> {
      process.kill(pid)
      #(Error(port.SendFailed("handler timed out")), None)
    }
  }
}

fn end_shell(shell: Option(Shell), gave_up: Bool) -> Nil {
  case shell, gave_up {
    Some(shell), True -> process.kill(shell.pid)
    Some(shell), False -> process.send(shell.release, Nil)
    None, _ -> Nil
  }
}

pub fn noop_handler() -> port.ChannelHandler {
  fn(_, _) { Error(port.Ignored("no inbound handler configured")) }
}

// ============================================================================
// Outbound Senders
// ============================================================================

/// Deliver the final stream content within the channel's length limit: the
/// first part edits the placeholder, the remaining parts go out as new
/// messages. Editing a message past the limit is rejected by the channel.
pub fn finish_stream_in_parts(
  reply: port.ChannelReply,
  placeholder_id: String,
  max_length: Int,
  deliver: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  case chunking.split_reply(reply, max_length) {
    [] -> Ok(Nil)
    [first, ..rest] -> {
      let first_result =
        deliver(
          port.ChannelReply(..first, edit_message_id: Some(placeholder_id)),
        )
      case first_result {
        Ok(_) -> send_remaining_parts(rest, deliver, reply)
        Error(error) ->
          case is_message_not_modified(error) {
            True -> send_remaining_parts(rest, deliver, reply)
            False -> Error(error)
          }
      }
    }
  }
}

fn send_remaining_parts(
  parts: List(port.ChannelReply),
  deliver: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  base_reply: port.ChannelReply,
) -> Result(Nil, port.ChannelError) {
  case parts {
    [] -> Ok(Nil)
    [part, ..rest] ->
      case deliver(part) {
        Ok(_) -> send_remaining_parts(rest, deliver, base_reply)
        Error(port.RateLimited(retry_after_seconds)) ->
          deliver_rate_limited_part(
            part,
            rest,
            deliver,
            base_reply,
            retry_after_seconds,
            1,
            0,
          )
        Error(error) -> Error(error)
      }
  }
}

fn deliver_rate_limited_part(
  part: port.ChannelReply,
  rest: List(port.ChannelReply),
  deliver: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  base_reply: port.ChannelReply,
  retry_after_seconds: Int,
  attempts: Int,
  waited_ms: Int,
) -> Result(Nil, port.ChannelError) {
  let wait_ms =
    int.min(int.min(retry_after_seconds * 1000, 10_000 - waited_ms), 10_000)
  case wait_ms > 0 {
    True -> process.sleep(wait_ms)
    False -> Nil
  }
  let waited_ms = waited_ms + int.max(wait_ms, 0)
  case deliver(part) {
    Ok(_) -> send_remaining_parts(rest, deliver, base_reply)
    Error(port.RateLimited(next_retry)) ->
      case attempts < 3 {
        True ->
          deliver_rate_limited_part(
            part,
            rest,
            deliver,
            base_reply,
            next_retry,
            attempts + 1,
            waited_ms,
          )
        False -> send_stream_fallback(base_reply, deliver)
      }
    Error(error) -> Error(error)
  }
}

fn send_stream_fallback(
  base_reply: port.ChannelReply,
  deliver: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  deliver(
    port.ChannelReply(
      ..base_reply,
      content: "(Não consegui enviar o restante da resposta.)",
      edit_message_id: None,
      typing: False,
    ),
  )
}

pub fn is_message_not_modified(error: port.ChannelError) -> Bool {
  case error {
    port.SendFailed(reason) ->
      string.contains(string.lowercase(reason), "message is not modified")
    _ -> False
  }
}

pub fn stream_update_fits(channel: String, content: String) -> Bool {
  string.length(content) <= stream_max_length(channel)
}

/// Test seam for split-delivery edge cases.
pub fn finish_stream_in_parts_for_test(
  reply: port.ChannelReply,
  placeholder_id: String,
  max_length: Int,
  deliver: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  finish_stream_in_parts(reply, placeholder_id, max_length, deliver)
}

fn stream_max_length(channel: String) -> Int {
  catalog.get(channel).edit_max_length
}

pub fn record_stream_for_test(
  recorder: process.Subject(OutboundRecord),
  channel: String,
  base_reply: port.ChannelReply,
  events: process.Subject(port.ChannelStreamEvent),
  keepalive_ms: Int,
  timeout_ms: Int,
) -> Result(Nil, port.ChannelError) {
  let message_id = channel <> "-stream-1"

  case channel_supports_typing(channel) && base_reply.typing {
    True ->
      process.send(
        recorder,
        OutboundRecord(
          channel: channel,
          action: "typing",
          content: "",
          message_id: None,
        ),
      )
    False -> Nil
  }

  process.send(
    recorder,
    OutboundRecord(
      channel: channel,
      action: "send",
      content: "Thinking...",
      message_id: Some(message_id),
    ),
  )

  consume_recorded_stream_events(
    recorder,
    channel,
    events,
    message_id,
    "",
    base_reply.typing,
    timeout_ms,
    keepalive_ms,
  )
}

/// The voice settings and the person, when this message's answer should
/// be a voice note: the person asked `/voz`, the channel sends voice, and a
/// speaker is configured.
fn wants_voice(
  inbound: port.ChannelInbound,
) -> Option(#(voice.Settings, String)) {
  case inbound, voice.current() {
    port.InboundMessage(message), Some(settings) ->
      case catalog.get(message.channel).sends_voice {
        False -> None
        True -> {
          let principal =
            agent_identity.principal_id(message.channel, message.user_id)
          case preferences.load(settings.data_dir, principal).voice {
            True -> Some(#(settings, principal))
            False -> None
          }
        }
      }
    _, _ -> None
  }
}

/// A transcription given back stays text: reading it aloud helps nobody.
fn voice_or_text(
  settings: voice.Settings,
  principal: String,
  reply: port.ChannelReply,
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  case string.starts_with(reply.content, "Transcrição do áudio") {
    True -> send_fn(reply)
    False -> voice.deliver(settings, principal, reply, send_fn)
  }
}

/// The whole answer of a stream, for a voice note.
fn await_whole(
  events: process.Subject(port.ChannelStreamEvent),
  base_reply: port.ChannelReply,
  wait_ms: Int,
) -> Result(port.ChannelReply, port.ChannelError) {
  case process.receive(events, within: wait_ms) {
    Ok(port.StreamUpdate(_)) | Ok(port.StreamToolRound(_)) ->
      await_whole(events, base_reply, wait_ms)
    Ok(port.StreamComplete(reply)) ->
      Ok(
        port.ChannelReply(
          ..base_reply,
          content: reply.content,
          media: reply.media,
          edit_message_id: None,
          typing: False,
        ),
      )
    Ok(port.StreamFailure(error)) -> Error(error)
    Error(Nil) -> Error(port.SendFailed("stream timed out"))
  }
}

/// The stream sender of a channel that cannot edit a message (PRD-C, C-04):
/// it waits for the final reply and sends it once, in parts no longer than
/// `max_length`. Each wait is at most `wait_ms`; a stream that goes quiet
/// longer reports "stream timed out", and the kit then waits for the late
/// final reply.
pub fn final_only_stream_send(
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  max_length: Int,
  wait_ms: Int,
) -> StreamSendFn {
  fn(base_reply: port.ChannelReply, events) {
    await_final(base_reply, events, send_fn, max_length, wait_ms)
  }
}

fn await_final(
  base_reply: port.ChannelReply,
  events: process.Subject(port.ChannelStreamEvent),
  send_fn: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
  max_length: Int,
  wait_ms: Int,
) -> Result(Nil, port.ChannelError) {
  case process.receive(events, within: wait_ms) {
    Ok(port.StreamUpdate(_)) | Ok(port.StreamToolRound(_)) ->
      await_final(base_reply, events, send_fn, max_length, wait_ms)
    Ok(port.StreamComplete(reply)) ->
      case string.trim(reply.content) {
        "" -> Ok(Nil)
        _ ->
          port.ChannelReply(
            ..base_reply,
            content: reply.content,
            media: reply.media,
            edit_message_id: None,
            typing: False,
          )
          |> chunking.split_reply(max_length)
          |> send_chunked_replies(send_fn)
      }
    Ok(port.StreamFailure(error)) -> Error(error)
    Error(Nil) -> Error(port.SendFailed("stream timed out"))
  }
}

/// Deliver a reply and, if it belongs to a turn of a person, measure it
/// (PRD-best-of-3, D11).
///
/// The three instants come from two sides: the arrival from the router, which
/// stamps it on the reply, and the indicator and the delivery from here, the
/// only place that talks to the channel. A reply without a stamp is not a turn
/// — an approval request or an agenda notice — and reports nothing, because
/// reporting zero would make the p95 of the people who did wait look better
/// than it is. A delivery that failed reports nothing either: the content
/// never arrived, so there is no answer to time.
pub fn measured_send(
  channel: String,
  reply: port.ChannelReply,
  deliver: fn() -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  let typing = case channel_supports_typing(channel) && reply.typing {
    True -> Some(current_timestamp())
    False -> None
  }
  let result = deliver()
  case result {
    Ok(_) ->
      turn_latency.record_delivery(
        inbound_at: reply.inbound_at,
        typing: typing,
        answer: current_timestamp(),
      )
    Error(_) -> Nil
  }
  result
}

pub fn send_chunked_replies(
  replies: List(port.ChannelReply),
  send_one: fn(port.ChannelReply) -> Result(Nil, port.ChannelError),
) -> Result(Nil, port.ChannelError) {
  case replies {
    [] -> Ok(Nil)
    [reply, ..rest] -> {
      use _ <- result.try(send_one(reply))
      send_chunked_replies(rest, send_one)
    }
  }
}

pub fn record_reply_for_test(
  recorder: process.Subject(OutboundRecord),
  channel: String,
  replies: List(port.ChannelReply),
) -> Result(Nil, port.ChannelError) {
  record_reply_for_test_loop(recorder, channel, replies, 1)
}

fn record_reply_for_test_loop(
  recorder: process.Subject(OutboundRecord),
  channel: String,
  replies: List(port.ChannelReply),
  index: Int,
) -> Result(Nil, port.ChannelError) {
  case replies {
    [] -> Ok(Nil)
    [reply, ..rest] -> {
      let #(action, message_id) = case reply.edit_message_id {
        Some(existing_id) -> #("edit", Some(existing_id))
        None -> #("send", Some(channel <> "-send-" <> int.to_string(index)))
      }

      process.send(
        recorder,
        OutboundRecord(
          channel: channel,
          action: action,
          content: reply.content,
          message_id: message_id,
        ),
      )
      record_reply_for_test_loop(recorder, channel, rest, index + 1)
    }
  }
}

fn consume_recorded_stream_events(
  recorder: process.Subject(OutboundRecord),
  channel: String,
  events: process.Subject(port.ChannelStreamEvent),
  message_id: String,
  last_content: String,
  typing: Bool,
  remaining_ms: Int,
  keepalive_ms: Int,
) -> Result(Nil, port.ChannelError) {
  let wait_ms = stream_wait_ms(remaining_ms, keepalive_ms)

  case process.receive(events, within: wait_ms) {
    Ok(port.StreamToolRound(_)) ->
      consume_recorded_stream_events(
        recorder,
        channel,
        events,
        message_id,
        last_content,
        typing,
        remaining_ms,
        keepalive_ms,
      )
    Ok(port.StreamUpdate(reply)) ->
      case stream_update_fits(channel, reply.content) {
        True -> {
          process.send(
            recorder,
            OutboundRecord(
              channel: channel,
              action: "edit",
              content: reply.content,
              message_id: Some(message_id),
            ),
          )
          consume_recorded_stream_events(
            recorder,
            channel,
            events,
            message_id,
            reply.content,
            typing,
            remaining_ms,
            keepalive_ms,
          )
        }
        False ->
          consume_recorded_stream_events(
            recorder,
            channel,
            events,
            message_id,
            last_content,
            typing,
            remaining_ms,
            keepalive_ms,
          )
      }
    Ok(port.StreamComplete(reply)) -> {
      case reply.content == last_content {
        True -> Ok(Nil)
        False ->
          finish_stream_in_parts(
            reply,
            message_id,
            stream_max_length(channel),
            fn(part) {
              let #(action, id) = case part.edit_message_id {
                Some(id) -> #("edit", Some(id))
                None -> #("send", None)
              }
              process.send(
                recorder,
                OutboundRecord(
                  channel: channel,
                  action: action,
                  content: part.content,
                  message_id: id,
                ),
              )
              Ok(Nil)
            },
          )
      }
    }
    Ok(port.StreamFailure(error)) -> Error(error)
    Error(_) ->
      case remaining_ms <= wait_ms {
        True -> {
          process.send(
            recorder,
            OutboundRecord(
              channel: channel,
              action: "edit",
              content: "Streaming timed out",
              message_id: Some(message_id),
            ),
          )
          Error(port.SendFailed("stream timed out"))
        }
        False -> {
          case channel_supports_typing(channel) && typing {
            True ->
              process.send(
                recorder,
                OutboundRecord(
                  channel: channel,
                  action: "typing",
                  content: "",
                  message_id: None,
                ),
              )
            False -> Nil
          }

          consume_recorded_stream_events(
            recorder,
            channel,
            events,
            message_id,
            last_content,
            typing,
            remaining_ms - wait_ms,
            keepalive_ms,
          )
        }
      }
  }
}

pub fn normalize_typing_keepalive_ms(interval_ms: Int) -> Int {
  case interval_ms < 1 {
    True -> default_typing_keepalive_ms
    False -> interval_ms
  }
}

pub fn stream_wait_ms(remaining_ms: Int, keepalive_ms: Int) -> Int {
  case remaining_ms < keepalive_ms {
    True -> remaining_ms
    False -> keepalive_ms
  }
}

fn channel_supports_typing(channel: String) -> Bool {
  catalog.get(channel).supports_typing
}
