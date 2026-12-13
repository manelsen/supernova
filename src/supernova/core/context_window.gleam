//// A bounded view of a conversation for one provider call. The original
//// messages remain in the session and checkpoint. No generated summaries,
//// tool invocations or storage belong on this path.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import supernova/llm/provider.{type ChatMessage, type ToolDefinition}

pub const default_limit = 32_000

pub type View {
  View(messages: List(ChatMessage), prompt_tokens: Int, saved_tokens: Int)
}

/// The limit includes the tool definitions. It is soft when even the
/// instructions, current request and call metadata exceed it. The ledger
/// always sees the full remaining estimate, including any such excess.
pub fn fit(
  messages: List(ChatMessage),
  tools: List(ToolDefinition),
  limit: Int,
  image_caption: String,
) -> View {
  let total = prompt_token_estimate(messages, tools)
  case limit <= 0 || total <= limit {
    True -> View(messages, total, 0)
    False -> {
      let #(prefix, rest) =
        list.split_while(messages, fn(m) { m.role != "user" })
      let turns = group_turns(rest, image_caption)
      let #(left, kept) = drop_old(turns, total - limit, [])
      let #(left, kept) = list.map_fold(kept, left, shorten_tool)
      let saved = total - limit - left
      View(list.append(prefix, kept), total - saved, saved)
    }
  }
}

/// One human request, all assistant calls, their results and screenshots
/// form one indivisible turn. A screenshot is sent as a user message.
fn group_turns(
  messages: List(ChatMessage),
  caption: String,
) -> List(List(ChatMessage)) {
  let reversed =
    list.fold(messages, [], fn(turns: List(List(ChatMessage)), m) {
      case turns {
        [] -> [[m]]
        [turn, ..others] -> {
          let screenshot = case turn {
            [last, ..] ->
              last.role == "tool" && string.starts_with(m.content, caption)
            _ -> False
          }
          case m.role == "user" && !screenshot {
            True -> [[m], ..turns]
            False -> [[m, ..turn], ..others]
          }
        }
      }
    })
  list.reverse(reversed) |> list.map(list.reverse)
}

fn drop_old(
  turns: List(List(ChatMessage)),
  excess: Int,
  systems: List(ChatMessage),
) -> #(Int, List(ChatMessage)) {
  case turns {
    [old, _, ..] if excess > 0 -> {
      let #(protected, removed) =
        list.partition(old, fn(m) { m.role == "system" })
      let saved = messages_cost(removed)
      drop_old(
        list.drop(turns, 1),
        excess - saved,
        list.append(systems, protected),
      )
    }
    _ -> #(excess, list.append(systems, list.flatten(turns)))
  }
}

/// Only after dropping old turns, shorten large tool bodies, oldest first.
/// Keep the arguments, ids, reasoning, and both ends of diagnostics.
fn shorten_tool(excess: Int, m: ChatMessage) -> #(Int, ChatMessage) {
  case excess > 0 && m.role == "tool" && string.length(m.content) > 512 {
    False -> #(excess, m)
    True -> {
      let content =
        string.slice(m.content, 0, 224)
        <> "\n[… saída da ferramenta reduzida …]\n"
        <> string.slice(m.content, -224, 224)
      #(
        excess - estimate_tokens(m.content) + estimate_tokens(content),
        provider.ChatMessage(..m, content: content),
      )
    }
  }
}

fn messages_cost(messages: List(ChatMessage)) -> Int {
  list.fold(messages, 0, fn(acc, msg) { acc + message_token_estimate(msg) })
}

/// Estimate tokens when a provider does not expose usage.
fn estimate_tokens(text: String) -> Int {
  int.max(1, string.length(text) / 4)
}

pub fn prompt_token_estimate(
  messages: List(provider.ChatMessage),
  tools: List(provider.ToolDefinition),
) -> Int {
  let message_tokens = messages_cost(messages)

  let tool_tokens =
    tools
    |> list.map(tool_definition_tokens)
    |> list.fold(0, fn(acc, value) { acc + value })

  message_tokens + tool_tokens
}

fn message_token_estimate(message: provider.ChatMessage) -> Int {
  let content = estimate_tokens(message.content)
  let tool_calls = case message.tool_calls {
    None -> 0
    Some(calls) ->
      calls
      |> list.map(fn(call) {
        estimate_tokens(call.name) + estimate_tokens(call.arguments)
      })
      |> list.fold(0, fn(acc, value) { acc + value })
  }
  let reasoning = case message.reasoning_content {
    None -> 0
    Some(text) -> estimate_tokens(text)
  }
  content
  + reasoning
  + tool_calls
  + list.length(message.images)
  * image_token_estimate
}

/// Rough prompt cost of one attached image. A 1280x800 screenshot measured
/// about 570 tokens on the pilot's provider; this rounds up for the budget.
const image_token_estimate = 1000

fn tool_definition_tokens(tool: provider.ToolDefinition) -> Int {
  let parameters =
    tool.parameters
    |> list.map(fn(parameter) {
      estimate_tokens(parameter.param_type)
      + estimate_tokens(parameter.name)
      + estimate_tokens(parameter.description)
    })
    |> list.fold(0, fn(acc, value) { acc + value })
  let schema = case tool.schema {
    Some(text) -> estimate_tokens(text)
    None -> 0
  }
  estimate_tokens(tool.name)
  + estimate_tokens(tool.description)
  + parameters
  + schema
}

pub fn response_token_estimate(response: provider.ChatResponse) -> Int {
  let tool_calls = case response.tool_calls {
    None -> 0
    Some(calls) ->
      calls
      |> list.map(fn(call) {
        estimate_tokens(call.name) + estimate_tokens(call.arguments)
      })
      |> list.fold(0, fn(acc, value) { acc + value })
  }
  estimate_tokens(response.content) + tool_calls
}
