//// Config Check — pure validation of closed-group configuration.
////
//// Runs at boot: errors prevent startup, warnings are logged and startup
//// continues. `bin/supernova check-config` uses the same rules.

import envoy
import gleam/int
import gleam/list
import gleam/string
import supernova/channel/catalog
import supernova/channel/traits
import supernova/config
import supernova/core/principal

/// Severity of a configuration issue.
pub type IssueLevel {
  Error
  Warning
}

/// One configuration problem.
pub type ConfigIssue {
  ConfigIssue(level: IssueLevel, message: String)
}

/// Tools known to the built-in registry. Keep in sync with tool_dispatch.
pub fn known_tool_names() -> List(String) {
  [
    "safe_shell",
    "canvas",
    // Retired (gateway: PRD-E, E-05; browser: Qwen 4, A1, the person's
    // computer browses instead; process: Qwen 4, B4, it could kill any
    // process of Supernova's container); still accepted so older capability
    // lists that deny them stay valid.
    "gateway",
    "browser",
    "process",
    "github",
    "web",
    "web_fetch",
    "web_search",
    "git_inspect",
    "file_system",
    "agenda",
    "agenda_google",
    "buscar_conversa",
    "lembrar",
    "habilidade",
    "kanban",
    "permissoes",
    "computador",
    "proativa",
    "tarefa",
    "sonda",
  ]
}

/// Validate access, budget, capability and instance configuration.
pub fn check(config: config.Config) -> List(ConfigIssue) {
  list.flatten([
    check_principals("access.admins", config.access.admins),
    check_principals("access.members", checked_members(config)),
    check_chats(config.access.allowed_chats),
    check_capabilities(config.capabilities),
    check_non_negative(
      config.role_budgets.member.tokens_per_hour,
      "budget.member.tokens_per_hour",
    ),
    check_non_negative(
      config.role_budgets.member.tool_calls_per_hour,
      "budget.member.tool_calls_per_hour",
    ),
    check_non_negative(
      config.role_budgets.admin.tokens_per_hour,
      "budget.admin.tokens_per_hour",
    ),
    check_non_negative(
      config.role_budgets.admin.tool_calls_per_hour,
      "budget.admin.tool_calls_per_hour",
    ),
    check_non_negative(
      config.rate_limit.member.messages_per_minute,
      "rate_limit.member.messages_per_minute",
    ),
    check_non_negative(
      config.rate_limit.admin.messages_per_minute,
      "rate_limit.admin.messages_per_minute",
    ),
    check_non_negative_float(
      config.instance_budget.daily_usd,
      "instance_budget.daily_usd",
    ),
    warnings(config),
  ])
}

fn expected_forms(prefixes: List(String), suffix: String) -> String {
  case list.reverse(list.map(prefixes, fn(prefix) { prefix <> suffix })) {
    [] -> ""
    [only] -> only
    [last, second] -> second <> " or " <> last
    [last, ..rest] -> string.join(list.reverse(rest), ", ") <> ", or " <> last
  }
}

// Only the authenticated loopback console may use a sim member.
// Admin identities always go through the public channel catalog.
fn checked_members(cfg: config.Config) -> List(String) {
  case config.is_sim_enabled(cfg) && cfg.sim.bind == "127.0.0.1" {
    False -> cfg.access.members
    True ->
      list.filter(cfg.access.members, fn(id) {
        case id {
          "sim:" <> user ->
            user == ""
            || string.length(user) > 64
            || !list.all(string.to_graphemes(user), fn(c) {
              string.contains(
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-",
                c,
              )
            })
          _ -> True
        }
      })
  }
}

fn check_principals(field: String, ids: List(String)) -> List(ConfigIssue) {
  ids
  |> list.filter(fn(id) { !principal.is_valid_id(id) })
  |> list.map(fn(id) {
    ConfigIssue(
      level: Error,
      message: field
        <> ": invalid principal id '"
        <> id
        <> "' (expected "
        <> expected_forms(catalog.principal_channels(), ":<id>")
        <> ")",
    )
  })
}

fn check_chats(chats: List(String)) -> List(ConfigIssue) {
  chats
  |> list.filter(fn(chat) { !catalog.is_group_key(chat) })
  |> list.map(fn(chat) {
    ConfigIssue(
      level: Error,
      message: "access.allowed_chats: invalid chat id '"
        <> chat
        <> "' (expected "
        <> expected_forms(catalog.group_key_prefixes(), "<id>")
        <> ")",
    )
  })
}

fn check_capabilities(
  capabilities: config.CapabilitiesConfig,
) -> List(ConfigIssue) {
  let known = known_tool_names()
  [capabilities.member, capabilities.admin]
  |> list.flat_map(fn(role) {
    list.append(role.allowed, role.denied)
    |> list.filter(fn(name) { name != "*" && !list.contains(known, name) })
    |> list.unique
    |> list.map(fn(name) {
      ConfigIssue(
        level: Error,
        message: "capabilities: unknown tool '" <> name <> "'",
      )
    })
  })
}

fn check_non_negative(value: Int, field: String) -> List(ConfigIssue) {
  case value < 0 && value != -1 {
    True -> [
      ConfigIssue(
        level: Error,
        message: field
          <> ": negative value "
          <> int.to_string(value)
          <> " (use -1 for unlimited)",
      ),
    ]
    False -> []
  }
}

fn check_non_negative_float(value: Float, field: String) -> List(ConfigIssue) {
  case value <. 0.0 && value != -1.0 {
    True -> [
      ConfigIssue(
        level: Error,
        message: field <> ": negative value (use -1 for no cap)",
      ),
    ]
    False -> []
  }
}

fn warnings(config: config.Config) -> List(ConfigIssue) {
  let access_warning = case config.access.mode {
    config.Allowlist ->
      case config.access.admins, config.access.members {
        [], [] -> [
          ConfigIssue(
            level: Warning,
            message: "access: allowlist is empty, nobody can use this instance",
          ),
        ]
        [], _ -> [
          ConfigIssue(
            level: Warning,
            message: "access: allowlist has no admins, nobody can administer this instance",
          ),
        ]
        _, _ -> []
      }
    config.Open -> []
  }

  let channel_warnings =
    config.channel_names()
    |> list.filter(fn(channel) {
      config.channel_support(channel) == traits.Experimental
      && config.is_channel_enabled(config, channel)
    })
    |> list.map(fn(channel) {
      ConfigIssue(
        level: Warning,
        message: "channel " <> channel <> " is experimental",
      )
    })

  let cap_warning = case config.instance_budget.daily_usd == -1.0 {
    True -> [
      ConfigIssue(
        level: Warning,
        message: "instance_budget.daily_usd = -1: the instance has no daily spend cap",
      ),
    ]
    False -> []
  }

  let workspace_root_warning = case config.access.mode {
    config.Allowlist ->
      case envoy.get("SUPERNOVA_WORKSPACE_ROOT") {
        Ok(root) ->
          case string.trim(root) {
            "" -> []
            _ -> [
              ConfigIssue(
                level: Warning,
                message: "SUPERNOVA_WORKSPACE_ROOT is ignored in closed-group mode",
              ),
            ]
          }
        _ -> []
      }
    config.Open -> []
  }

  let legacy_agents_warning = case config.access.mode {
    config.Allowlist ->
      case list_dir(config.data_dir <> "/agents") {
        Ok(entries) ->
          case
            list.filter(entries, fn(entry) {
              string.starts_with(entry, "agent:")
            })
          {
            [] -> []
            legacy -> [
              ConfigIssue(
                level: Warning,
                message: "legacy agent directories ignored: "
                  <> string.join(legacy, ", "),
              ),
            ]
          }
        _ -> []
      }
    config.Open -> []
  }

  list.flatten([
    access_warning,
    channel_warnings,
    cap_warning,
    workspace_root_warning,
    legacy_agents_warning,
  ])
}

@external(erlang, "supernova_file_system_ffi", "list_dir")
fn list_dir(path: String) -> Result(List(String), String)

/// True when no issue has Error level.
pub fn is_bootable(issues: List(ConfigIssue)) -> Bool {
  !list.any(issues, fn(issue) { issue.level == Error })
}

/// Process exit code for a configuration report.
pub fn exit_code(issues: List(ConfigIssue)) -> Int {
  case is_bootable(issues) {
    True -> 0
    False -> 1
  }
}

/// Human-readable rendering, one issue per line.
pub fn format_issues(issues: List(ConfigIssue)) -> String {
  issues
  |> list.map(fn(issue) {
    let level = case issue.level {
      Error -> "ERROR"
      Warning -> "WARN"
    }
    level <> ": " <> issue.message
  })
  |> string.join("\n")
}
