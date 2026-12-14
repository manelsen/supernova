import gleeunit/should
import supernova/channel/capabilities
import supernova/channel/traits.{Experimental, Supported}

fn facts(
  name name: String,
  support support: traits.ChannelSupport,
  in_catalogue in_catalogue: Bool,
  enabled enabled: Bool,
  missing missing: List(String),
) -> capabilities.ChannelFacts {
  capabilities.ChannelFacts(
    name: name,
    support: support,
    in_catalogue: in_catalogue,
    enabled: enabled,
    missing_credentials: missing,
  )
}

// A channel the configuration knows and the catalogue does not: no adapter
// serves it, and that is worse than being switched off.
pub fn a_channel_without_an_adapter_is_not_in_code_test() {
  facts(
    name: "chat_novo",
    support: Supported,
    in_catalogue: False,
    enabled: True,
    missing: [],
  )
  |> capabilities.availability()
  |> should.equal(capabilities.NotInCode)

  // The same missing adapter, switched off: still not in code.
  facts(
    name: "chat_novo",
    support: Supported,
    in_catalogue: False,
    enabled: False,
    missing: ["token"],
  )
  |> capabilities.availability()
  |> should.equal(capabilities.NotInCode)
}

// An enabled channel without its token names what is missing; the reason says
// which field, never its value.
pub fn a_channel_without_its_credential_says_which_field_test() {
  facts(
    name: "whatsapp",
    support: Supported,
    in_catalogue: True,
    enabled: True,
    missing: ["bridge_url", "SUPERNOVA_WHATSAPP_WEBHOOK_SECRET"],
  )
  |> capabilities.availability()
  |> should.equal(
    capabilities.MissingCredentials([
      "bridge_url", "SUPERNOVA_WHATSAPP_WEBHOOK_SECRET",
    ]),
  )
}

pub fn a_configured_channel_reports_whether_it_is_homologated_test() {
  facts(
    name: "telegram",
    support: Supported,
    in_catalogue: True,
    enabled: True,
    missing: [],
  )
  |> capabilities.availability()
  |> should.equal(capabilities.Operational)

  // In code and configured, but the channel never declared itself covered end
  // to end.
  facts(
    name: "slack",
    support: Experimental,
    in_catalogue: True,
    enabled: True,
    missing: [],
  )
  |> capabilities.availability()
  |> should.equal(capabilities.Experimental)

  facts(
    name: "matrix",
    support: Supported,
    in_catalogue: True,
    enabled: False,
    missing: [],
  )
  |> capabilities.availability()
  |> should.equal(capabilities.Disabled)
}

// One line per channel, in the order given, each with its reason.
pub fn the_matrix_reads_as_one_line_per_channel_test() {
  let matrix =
    capabilities.Matrix(
      channels: [
        capabilities.ChannelEntry("telegram", capabilities.Operational),
        capabilities.ChannelEntry("matrix", capabilities.Disabled),
        capabilities.ChannelEntry(
          "whatsapp",
          capabilities.MissingCredentials(["bridge_url"]),
        ),
        capabilities.ChannelEntry("chat_novo", capabilities.NotInCode),
      ],
      tools: [],
    )
  capabilities.render(matrix, "membro")
  |> should.equal(
    "Canais\n"
    <> "- telegram: operacional\n"
    <> "- matrix: desligado\n"
    <> "- whatsapp: falta bridge_url\n"
    <> "- chat_novo: sem adaptador\n",
  )
}

// A tool denied to the role is denied, not absent; one outside the list is
// outside the list. The two are different answers to "why can't I use it".
pub fn a_denied_tool_and_an_absent_tool_are_different_answers_test() {
  let role =
    capabilities.RoleFacts(allowed: ["web_fetch", "file_system"], denied: [
      "safe_shell",
    ])

  capabilities.tool_access(role, "safe_shell")
  |> should.equal(capabilities.Denied)
  capabilities.tool_access(role, "github")
  |> should.equal(capabilities.NotListed)
  capabilities.tool_access(role, "file_system")
  |> should.equal(capabilities.Allowed)

  // `*` is everything the registry has, and an explicit denial still wins.
  let admin = capabilities.RoleFacts(allowed: ["*"], denied: ["computador"])
  capabilities.tool_access(admin, "github")
  |> should.equal(capabilities.Allowed)
  capabilities.tool_access(admin, "computador")
  |> should.equal(capabilities.Denied)
}

pub fn the_tools_block_lists_each_tool_with_its_answer_test() {
  let matrix =
    capabilities.Matrix(channels: [], tools: [
      capabilities.ToolEntry("file_system", capabilities.Allowed),
      capabilities.ToolEntry("safe_shell", capabilities.Denied),
      capabilities.ToolEntry("github", capabilities.NotListed),
    ])
  capabilities.render(matrix, "membro")
  |> should.equal(
    "Ferramentas (membro)\n"
    <> "- file_system: liberada\n"
    <> "- safe_shell: negada\n"
    <> "- github: fora da lista\n",
  )
}
