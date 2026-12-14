//// What a channel and a role can actually do, and why not when they cannot.
////
//// Pure: the caller brings the facts — the catalogue, the configuration, the
//// registry — and gets back the same list the router works from. The core
//// never learns a channel name; nothing here opens a socket, a file or a
//// clock, so the matrix is testable as data.

import gleam/list
import gleam/string
import supernova/channel/traits

/// Why a channel is, or is not, usable. Read from the gravest to the
/// lightest: a reader wants the first impediment, not every one.
pub type Availability {
  /// In code, homologated end to end and configured.
  Operational
  /// In code and configured, but the channel never declared itself covered
  /// end to end (`traits.ChannelSupport`).
  Experimental
  /// In code and switched off in the configuration.
  Disabled
  /// Switched on, but missing the fields it needs. The fields are named;
  /// their values never are.
  MissingCredentials(fields: List(String))
  /// Named by the caller and unknown to the catalogue: no adapter serves it.
  NotInCode
}

/// What the boot knows about one channel, as data.
pub type ChannelFacts {
  ChannelFacts(
    name: String,
    support: traits.ChannelSupport,
    /// The catalogue knows this name: an adapter declares it.
    in_catalogue: Bool,
    /// Switched on in the configuration.
    enabled: Bool,
    /// Fields the configuration left empty.
    missing_credentials: List(String),
  )
}

pub type ChannelEntry {
  ChannelEntry(name: String, availability: Availability)
}

/// The tools of one role, as `supernova.yaml` declares them.
pub type RoleFacts {
  RoleFacts(allowed: List(String), denied: List(String))
}

pub type ToolAccess {
  Allowed
  /// Named in `denied`: the role may not use it, whatever the list says.
  Denied
  /// Not in `allowed`, and `allowed` is not `*`.
  NotListed
}

pub type ToolEntry {
  ToolEntry(name: String, access: ToolAccess)
}

pub type Matrix {
  Matrix(channels: List(ChannelEntry), tools: List(ToolEntry))
}

/// The first impediment of one channel, from the gravest to the lightest.
pub fn availability(facts: ChannelFacts) -> Availability {
  case facts.in_catalogue, facts.missing_credentials, facts.enabled {
    False, _, _ -> NotInCode
    True, [_, ..], _ -> MissingCredentials(facts.missing_credentials)
    True, [], False -> Disabled
    True, [], True ->
      case facts.support {
        traits.Supported -> Operational
        traits.Experimental -> Experimental
      }
  }
}

pub fn channel_matrix(facts: List(ChannelFacts)) -> List(ChannelEntry) {
  list.map(facts, fn(facts) {
    ChannelEntry(name: facts.name, availability: availability(facts))
  })
}

/// Whether this role may use one tool. `*` in `allowed` means the whole
/// registry, and an explicit denial still wins.
pub fn tool_access(role: RoleFacts, name: String) -> ToolAccess {
  case list.contains(role.denied, name) {
    True -> Denied
    False ->
      case
        list.contains(role.allowed, "*") || list.contains(role.allowed, name)
      {
        True -> Allowed
        False -> NotListed
      }
  }
}

pub fn tool_matrix(names: List(String), role: RoleFacts) -> List(ToolEntry) {
  list.map(names, fn(name) {
    ToolEntry(name: name, access: tool_access(role, name))
  })
}

/// The whole thing as the person reads it: one line per channel, one line per
/// tool, each with its reason.
pub fn render(matrix: Matrix, role_label: String) -> String {
  channels_block(matrix.channels) <> tools_block(matrix.tools, role_label)
}

// An empty section is not printed at all: a heading with nothing under it
// reads like a failure.
fn channels_block(channels: List(ChannelEntry)) -> String {
  case channels {
    [] -> ""
    _ -> "Canais\n" <> string.concat(list.map(channels, channel_line))
  }
}

fn tools_block(tools: List(ToolEntry), role_label: String) -> String {
  case tools {
    [] -> ""
    _ ->
      "Ferramentas ("
      <> role_label
      <> ")\n"
      <> string.concat(list.map(tools, tool_line))
  }
}

fn channel_line(entry: ChannelEntry) -> String {
  "- " <> entry.name <> ": " <> channel_reason(entry.availability) <> "\n"
}

fn channel_reason(availability: Availability) -> String {
  case availability {
    Operational -> "operacional"
    Experimental -> "experimental"
    Disabled -> "desligado"
    MissingCredentials(fields) -> "falta " <> string.join(fields, ", ")
    NotInCode -> "sem adaptador"
  }
}

fn tool_line(entry: ToolEntry) -> String {
  "- " <> entry.name <> ": " <> tool_reason(entry.access) <> "\n"
}

fn tool_reason(access: ToolAccess) -> String {
  case access {
    Allowed -> "liberada"
    Denied -> "negada"
    NotListed -> "fora da lista"
  }
}
