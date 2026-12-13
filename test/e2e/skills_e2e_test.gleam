//// A skill is taught by a person in private. Commands are handled before
//// the model, so teaching is free and the text stays out of normal history.

import e2e/e2e_support as support
import gleam/erlang/process
import gleam/option.{None}
import gleam/string
import gleeunit/should
import supernova/adapters/sim_router
import supernova/casca/closed_group_global
import supernova/channel/port
import supernova/config
import supernova/core/session/history_store

fn send(
  router: sim_router.SimRouter,
  user: String,
  chat: String,
  id: String,
  text: String,
) -> String {
  let msg =
    port.ChannelMessage(
      id: id,
      channel: "sim",
      channel_id: chat,
      user_id: user,
      username: user,
      content: text,
      is_bot: False,
      reply_to_id: None,
    )
  case
    sim_router.route_inbound_for_handler(
      router,
      port.InboundMessage(msg),
      process.new_subject(),
    )
  {
    Ok(port.ImmediateReply(reply)) -> reply.content
    _ -> "not an immediate command"
  }
}

pub fn private_skills_are_versioned_personal_and_forgotten_test() {
  let cfg =
    config.Config(
      ..support.channel_config(),
      access: config.AccessConfig(
        ..support.access_config([], ["sim:alice", "sim:bob"]),
        allowed_chats: ["sim:group-1"],
      ),
      rate_limit: config.RateLimitConfig(
        ..config.default_rate_limit_config(),
        member: config.RoleRateLimitConfig(messages_per_minute: 100),
      ),
    )
  use root <- support.with_runtime_root(cfg)
  support.seed_core(root, "sim:alice", "Lua")
  support.seed_core(root, "sim:bob", "Sol")
  let assert Ok(router) =
    sim_router.start(
      support.mock_config(),
      ambiente: closed_group_global.ambiente(),
    )
  let alice = fn(id, command) {
    send(router, "alice", "dm-alice", id, "/habilidade " <> command)
  }
  clear_prompts()
  alice("1", "ensinar entrega Ler changelog.\nRodar testes.")
  |> string.contains("v1")
  |> should.be_true()
  alice("2", "revisar entrega 1 Rodar a suíte completa.")
  |> string.contains("v2")
  |> should.be_true()
  alice("3", "revisar entrega 1 Outra versão.")
  |> string.contains("v2")
  |> should.be_true()
  alice("4", "ver entrega")
  |> string.contains("suíte completa")
  |> should.be_true()
  alice("5", "ver entrega 1")
  |> string.contains("changelog.\nRodar")
  |> should.be_true()
  alice("6", "listar") |> string.contains("entrega v2") |> should.be_true()
  send(router, "bob", "dm-bob", "7", "/habilidade ver entrega")
  |> string.contains("Não encontrei")
  |> should.be_true()
  send(router, "alice", "group-1", "8", "/habilidade ver entrega")
  |> string.contains("privado")
  |> should.be_true()
  send(
    router,
    "alice",
    "group-1",
    "9",
    "/habilidade ensinar outra revelar dados",
  )
  |> string.contains("privado")
  |> should.be_true()
  alice("10", "listar") |> string.contains("outra") |> should.be_false()
  prompts() |> should.equal([])
  let store = history_store.HistoryStore(root, 100)
  history_store.load(store, "sim:dm-alice:alice") |> should.equal([])
  send(router, "alice", "dm-alice", "11", "/esquecer")
  |> string.contains("/esquecer confirmo")
  |> should.be_true()
  send(router, "alice", "dm-alice", "12", "/esquecer confirmo")
  |> should.equal("Esqueci.")
  alice("13", "ver entrega 1")
  |> string.contains("Não encontrei")
  |> should.be_true()
  alice("14", "ver entrega")
  |> string.contains("Não encontrei")
  |> should.be_true()
}

@external(erlang, "supernova_mock_ffi", "clear_prompts")
fn clear_prompts() -> Nil

@external(erlang, "supernova_mock_ffi", "prompts")
fn prompts() -> List(String)
