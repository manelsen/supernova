//// HTTP-driven sim channel used by end-to-end tests and autonomous personas.

import gleam/bit_array
import gleam/bytes_tree
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/string
import gleam/uri
import mist.{type Connection, type ResponseData}
import supernova/channel/channel_kit
import supernova/channel/chunking
import supernova/channel/port
import supernova/channel/session
import supernova/config
import supernova/core/closed_group/pure as closed_group_pure
import supernova/core/closed_group/types as cg_types

@external(erlang, "supernova_syscall_ffi", "unique_id")
fn unique_id() -> Int

pub type SimEvent {
  SimEvent(
    seq: Int,
    chat_id: String,
    kind: String,
    content: String,
    message_id: Option(String),
  )
}

pub type StoreMessage {
  Append(reply: port.ChannelReply)
  TurnEnd(chat_id: String, session: String, outcome: String)
  Get(reply_to: Subject(List(SimEvent)), chat_id: String, after: Int)
  All(reply_to: Subject(List(SimEvent)))
  Stop
}

/// Events by chat, newest first, at most `max_events_per_chat` each.
/// Appending used to copy the whole list (quadratic under load), and every
/// read scanned every chat's events.
type StoreState {
  StoreState(events: Dict(String, List(SimEvent)), next_seq: Int)
}

/// Older events of a chat are dropped past this; a reader polls well before.
const max_events_per_chat = 10_000

pub type SimChannel {
  SimChannel(store: Subject(StoreMessage), port: Int)
}

/// `registry_id` names the lanes of this channel, so the registry drains
/// them when it stops, as it does every real channel's.
pub fn start(
  cfg: config.SimConfig,
  handler: port.ChannelHandler,
  registry_id: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Result(#(port.ChannelAdapter, SimChannel), String) {
  case cfg.enabled {
    False -> Error("sim channel is disabled")
    True ->
      case cfg.token {
        None -> Error("Sim is enabled but no token is configured")
        Some(token) -> {
          let assert Ok(store) =
            actor.new(StoreState(events: dict.new(), next_seq: 1))
            |> actor.on_message(handle_store)
            |> actor.start
          let store = store.data

          let serve = fn(req: request.Request(Connection)) {
            handle_http(req, token, store, handler, registry_id, ambiente:)
          }
          case
            serve
            |> mist.new
            |> mist.bind(cfg.bind)
            |> mist.port(cfg.port)
            |> mist.start
          {
            Ok(_) -> {
              let sim = SimChannel(store: store, port: cfg.port)
              let adapter =
                port.ChannelAdapter(
                  name: "sim",
                  send: fn(reply) {
                    append(store, reply)
                    Ok(Nil)
                  },
                  stop_ingress: fn() { Nil },
                  stop: fn() { stop(sim) },
                )
              Ok(#(adapter, sim))
            }
            Error(_) -> Error("failed to start sim HTTP server")
          }
        }
      }
  }
}

pub fn stop(sim: SimChannel) -> Nil {
  actor.send(sim.store, Stop)
  Nil
}

fn handle_store(
  state: StoreState,
  message: StoreMessage,
) -> actor.Next(StoreState, StoreMessage) {
  case message {
    Append(reply) -> {
      let kind = case reply.edit_message_id {
        Some(_) -> "edit"
        None ->
          case reply.typing {
            True -> "typing"
            False -> "send"
          }
      }
      let event =
        SimEvent(
          seq: state.next_seq,
          chat_id: reply.channel_id,
          kind: kind,
          content: reply.content,
          message_id: reply.edit_message_id,
        )
      actor.continue(StoreState(
        events: push(state.events, event),
        next_seq: state.next_seq + 1,
      ))
    }
    TurnEnd(chat_id, turn_session, outcome) -> {
      let event =
        SimEvent(
          seq: state.next_seq,
          chat_id: chat_id,
          kind: "turn_end",
          content: json.to_string(
            json.object([
              #("session", json.string(turn_session)),
              #("outcome", json.string(outcome)),
            ]),
          ),
          message_id: None,
        )
      actor.continue(StoreState(
        events: push(state.events, event),
        next_seq: state.next_seq + 1,
      ))
    }
    Get(reply_to, chat_id, after) -> {
      let events =
        case dict.get(state.events, chat_id) {
          Ok(newest_first) -> newest_first
          Error(Nil) -> []
        }
        |> list.take_while(fn(event) { event.seq > after })
        |> list.reverse
      actor.send(reply_to, events)
      actor.continue(state)
    }
    All(reply_to) -> {
      let events =
        dict.values(state.events)
        |> list.flatten
        |> list.sort(fn(a, b) { int.compare(a.seq, b.seq) })
      actor.send(reply_to, events)
      actor.continue(state)
    }
    Stop -> actor.stop()
  }
}

fn push(
  events: Dict(String, List(SimEvent)),
  event: SimEvent,
) -> Dict(String, List(SimEvent)) {
  let chat = case dict.get(events, event.chat_id) {
    Ok(newest_first) -> newest_first
    Error(Nil) -> []
  }
  dict.insert(
    events,
    event.chat_id,
    list.take([event, ..chat], max_events_per_chat),
  )
}

pub fn all_events(sim: SimChannel) -> List(SimEvent) {
  actor.call(sim.store, waiting: 1000, sending: All)
}

pub fn events(sim: SimChannel, chat_id: String) -> List(SimEvent) {
  actor.call(sim.store, waiting: 1000, sending: Get(_, chat_id, 0))
}

fn append(store: Subject(StoreMessage), reply: port.ChannelReply) -> Nil {
  actor.send(store, Append(reply))
  Nil
}

fn append_turn_end(
  store: Subject(StoreMessage),
  chat_id: String,
  turn_session: String,
  outcome: String,
) -> Nil {
  actor.send(store, TurnEnd(chat_id, turn_session, outcome))
  Nil
}

fn handle_http(
  req: request.Request(Connection),
  token: String,
  store: Subject(StoreMessage),
  handler: port.ChannelHandler,
  registry_id: String,
  ambiente ambiente: cg_types.Ambiente,
) -> response.Response(ResponseData) {
  case authorized(req, token) {
    False ->
      json_response(401, json.object([#("error", json.string("unauthorized"))]))
    True ->
      case mist.read_body(req, 1_000_000) {
        Error(_) ->
          json_response(400, json.object([#("error", json.string("body"))]))
        Ok(req_with_body) -> {
          let path = request_path(req)
          case req.method, path {
            _, ["sim", "messages"] ->
              case bit_array.to_string(req_with_body.body) {
                Ok(raw) ->
                  handle_post(req, raw, store, handler, registry_id, ambiente:)
                Error(_) ->
                  json_response(
                    400,
                    json.object([#("error", json.string("body"))]),
                  )
              }
            _, ["sim", "chats", chat_id, "events"] -> {
              let after = query_after(req)
              let events =
                actor.call(store, waiting: 1000, sending: Get(_, chat_id, after))
              json_response(200, events_json(events))
            }
            _, _ ->
              json_response(
                404,
                json.object([#("error", json.string("not found"))]),
              )
          }
        }
      }
  }
}

fn handle_post(
  _req: request.Request(Connection),
  raw: String,
  store: Subject(StoreMessage),
  handler: port.ChannelHandler,
  registry_id: String,
  ambiente ambiente: cg_types.Ambiente,
) -> response.Response(ResponseData) {
  case decode_message(raw) {
    Error(_) ->
      json_response(
        400,
        json.object([#("error", json.string("invalid message"))]),
      )
    Ok(input) -> {
      let message =
        port.ChannelMessage(
          id: "sim-" <> int.to_string(unique_id()),
          channel: "sim",
          channel_id: input.chat_id,
          user_id: input.user_id,
          username: input.username,
          content: input.content,
          is_bot: False,
          reply_to_id: None,
        )
      let outcome = run_turn(store, handler, registry_id, message, ambiente:)
      // The turn is over when the reply is sent: the outcome rides along, so
      // a caller does not have to poll the events to know it.
      json_response(
        200,
        json.object([
          #("message_id", json.string(message.id)),
          #("outcome", json.string(outcome)),
        ]),
      )
    }
  }
}

/// Run one message through the durable inbox and the chat's lane, wait for
/// its turn to end and mark the end in the chat's events. The HTTP path and
/// the injected messages (tasks, probes, agenda) take it alike, so a reader
/// waits for either the same way.
fn run_turn(
  store: Subject(StoreMessage),
  handler: port.ChannelHandler,
  registry_id: String,
  message: port.ChannelMessage,
  ambiente ambiente: cg_types.Ambiente,
) -> String {
  let turn_session = session.sim_session_id(message.channel_id, message.user_id)
  // The path of every real channel: the durable inbox and the chat's lane,
  // one turn per chat at a time.
  let waiter = process.new_subject()
  let watched = fn(inbound, events) {
    let result = handler(inbound, events)
    case result {
      Ok(_) -> Nil
      Error(port.Ignored(_)) -> process.send(waiter, "denied")
      Error(_) -> process.send(waiter, "error")
    }
    result
  }
  let send_fn = fn(reply: port.ChannelReply) {
    append_parts(store, reply)
    process.send(waiter, reply_outcome(reply.content, ambiente:))
    Ok(Nil)
  }
  let stream_send_fn = fn(base: port.ChannelReply, events) {
    let outcome = collect_stream(events, store, base, ambiente:)
    process.send(waiter, outcome)
    case outcome {
      "error" -> Error(port.SendFailed("sim stream failed"))
      _ -> Ok(Nil)
    }
  }
  let outcome = case
    channel_kit.dispatch_inbound_outcome(
      watched,
      send_fn,
      stream_send_fn,
      port.InboundMessage(message),
      registry_id,
      channel_kit.turn_hard_timeout_ms,
      ambiente:,
    )
  {
    channel_kit.Queued ->
      case
        process.receive(
          waiter,
          within: channel_kit.turn_hard_timeout_ms + 10_000,
        )
      {
        Ok(outcome) -> outcome
        Error(Nil) -> "timeout"
      }
    channel_kit.Duplicate -> "duplicate"
    channel_kit.Refused -> "refused"
    channel_kit.Stopping -> "stopping"
  }
  append_turn_end(store, message.channel_id, turn_session, outcome)
  outcome
}

/// The injector the channel registry uses for this channel: the turn runs
/// in its own process (the caller does not wait), and its end is marked as
/// for a message that came over HTTP. Interactions keep the lane's path.
pub fn injector(
  sim: SimChannel,
  handler: port.ChannelHandler,
  registry_id: String,
  ambiente ambiente: cg_types.Ambiente,
) -> fn(port.ChannelInbound) -> Nil {
  fn(inbound) {
    case inbound {
      port.InboundMessage(message) -> {
        process.spawn_unlinked(fn() {
          run_turn(sim.store, handler, registry_id, message, ambiente:)
        })
        Nil
      }
      port.InboundInteraction(_) ->
        channel_kit.dispatch_inbound(
          handler,
          fn(reply) {
            append_parts(sim.store, reply)
            Ok(Nil)
          },
          fn(base, events) {
            case collect_stream(events, sim.store, base, ambiente:) {
              "error" -> Error(port.SendFailed("sim stream failed"))
              _ -> Ok(Nil)
            }
          },
          inbound,
          registry_id,
          channel_kit.turn_hard_timeout_ms,
          ambiente:,
        )
    }
  }
}

const stream_idle_timeout_ms = 60_000

/// A kernel refusal delivered as a normal reply is still a denied turn.
fn reply_outcome(
  content: String,
  ambiente ambiente: cg_types.Ambiente,
) -> String {
  let denied_reply = case ambiente.config() {
    Some(cfg) -> cfg.access.denied_reply
    None -> ""
  }
  case closed_group_pure.is_kernel_refusal(content, denied_reply) {
    True -> "denied"
    False -> "ok"
  }
}

fn collect_stream(
  events: Subject(port.ChannelStreamEvent),
  store: Subject(StoreMessage),
  base: port.ChannelReply,
  ambiente ambiente: cg_types.Ambiente,
) -> String {
  case process.receive(events, within: stream_idle_timeout_ms) {
    Ok(port.StreamToolRound(_)) ->
      collect_stream(events, store, base, ambiente:)
    Ok(port.StreamUpdate(reply)) -> {
      append(store, reply)
      collect_stream(events, store, base, ambiente:)
    }
    Ok(port.StreamComplete(reply)) -> {
      append_parts(store, reply)
      reply_outcome(reply.content, ambiente:)
    }
    Ok(port.StreamFailure(_reason)) -> {
      append(store, port.ChannelReply(..base, content: "stream failed"))
      "error"
    }
    Error(_) -> {
      append(store, port.ChannelReply(..base, content: "stream timed out"))
      "error"
    }
  }
}

fn append_parts(store: Subject(StoreMessage), reply: port.ChannelReply) -> Nil {
  reply
  |> chunking.split_reply(4096)
  |> list.each(fn(part) { append(store, part) })
  Nil
}

fn authorized(req: request.Request(Connection), token: String) -> Bool {
  case list.key_find(req.headers, "authorization") {
    Ok(value) -> value == "Bearer " <> token
    Error(_) -> False
  }
}

fn request_path(req: request.Request(Connection)) -> List(String) {
  uri.path_segments(req.path)
}

fn query_after(req: request.Request(Connection)) -> Int {
  let params = case request.get_query(req) {
    Ok(params) -> params
    Error(_) -> []
  }
  case list.key_find(params, "after") {
    Ok(value) ->
      case int.parse(value) {
        Ok(n) -> n
        Error(_) -> 0
      }
    Error(_) -> 0
  }
}

type SimInput {
  SimInput(
    chat_id: String,
    user_id: String,
    username: String,
    content: String,
    is_group: Bool,
  )
}

fn decode_message(raw: String) -> Result(SimInput, Nil) {
  let decoder = {
    use chat_id <- decode.field("chat_id", decode.string)
    use user_id <- decode.field("user_id", decode.string)
    use username <- decode.optional_field("username", "", decode.string)
    use content <- decode.field("content", decode.string)
    use is_group <- decode.optional_field("is_group", False, decode.bool)
    decode.success(SimInput(chat_id, user_id, username, content, is_group))
  }
  case json.parse(from: raw, using: decoder) {
    Ok(value) ->
      case
        string.contains(value.chat_id, ":")
        || string.contains(value.user_id, ":")
      {
        True -> Error(Nil)
        False -> Ok(value)
      }
    Error(_) -> Error(Nil)
  }
}

fn events_json(events: List(SimEvent)) -> json.Json {
  json.object([
    #(
      "events",
      json.array(events, fn(event) {
        json.object([
          #("seq", json.int(event.seq)),
          #("type", json.string(event.kind)),
          #("content", json.string(event.content)),
          #("message_id", case event.message_id {
            Some(id) -> json.string(id)
            None -> json.null()
          }),
        ])
      }),
    ),
  ])
}

fn json_response(
  status: Int,
  body: json.Json,
) -> response.Response(ResponseData) {
  response.new(status)
  |> response.set_body(mist.Bytes(bytes_tree.from_string(json.to_string(body))))
  |> response.set_header("content-type", "application/json")
}
