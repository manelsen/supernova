import e2e/e2e_support as support
import exception
import gleam/erlang/process
import gleam/option.{None}
import gleam/string
import gleeunit/should
import supernova/adapters/sim_router
import supernova/agenda/runtime
import supernova/casca/closed_group_global
import supernova/channel/port
import supernova/config
import supernova/self/tasks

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

pub fn private_kanban_survives_restart_and_forgets_all_cards_test() {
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
  clear_prompts()
  let ask = fn(id, command) {
    send(router, "alice", "dm-alice", id, "/kanban " <> command)
  }
  ask("a", "criar Escrever testes") |> string.contains("#1") |> should.be_true()
  ask("b", "criar Revisar código") |> string.contains("#2") |> should.be_true()
  ask("c", "depender 2 1") |> string.contains("bloqueada") |> should.be_true()
  ask("d", "iniciar 2") |> string.contains("Aguarda #1") |> should.be_true()
  ask("e", "concluir 1") |> string.contains("concluída") |> should.be_true()
  ask("f", "iniciar 2") |> string.contains("em andamento") |> should.be_true()
  send(router, "bob", "dm-bob", "g", "/kanban")
  |> string.contains("vazio")
  |> should.be_true()
  send(router, "alice", "group-1", "h", "/kanban criar privado")
  |> string.contains("no privado")
  |> should.be_true()
  let assert Ok(fresh) =
    sim_router.start(
      support.mock_config(),
      ambiente: closed_group_global.ambiente(),
    )
  let board = send(fresh, "alice", "dm-alice", "i", "/kanban")
  board |> string.contains("Revisar código") |> should.be_true()
  board |> string.contains("privado") |> should.be_false()
  prompts() |> should.equal([])
  runtime.configure(runtime.Context(root, 0, fn() { 1_795_273_200_000 }))
  use <- exception.defer(runtime.clear)
  let deliveries = process.new_subject()
  let assert Ok(registry) =
    tasks.start(
      tasks.Context(
        root,
        0,
        fn() { 1_795_273_200_000 },
        5000,
        fn(msg) {
          process.send(deliveries, msg)
          Ok(Nil)
        },
        fn(_) { True },
      ),
    )
  use <- exception.defer(fn() { tasks.stop(registry) })
  ask("d1", "criar Escrever um haicai")
  |> string.contains("#3")
  |> should.be_true()
  ask("d2", "executar 3")
  |> string.contains("Lote iniciado")
  |> should.be_true()
  let assert Ok(delivery) = process.receive(deliveries, 5000)
  delivery.channel_id |> should.equal("dm-alice")
  prompts() |> should.not_equal([])
  let _ = send(fresh, "alice", "dm-alice", "j", "/esquecer")
  send(fresh, "alice", "dm-alice", "k", "/esquecer confirmo")
  |> should.equal("Esqueci.")
  ask("l", "listar") |> string.contains("vazio") |> should.be_true()
}

@external(erlang, "supernova_mock_ffi", "clear_prompts")
fn clear_prompts() -> Nil

@external(erlang, "supernova_mock_ffi", "prompts")
fn prompts() -> List(String)
