//// PRD-W, W-05: what the answers become. supernova.yaml is read back by
//// the same parser the instance uses; the keys go to .env, never to the
//// YAML.

import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/config
import supernova/instalacao/arquivos
import supernova/instalacao/perguntas

fn respostas() -> perguntas.Respostas {
  perguntas.Respostas(
    provedor: "gemini",
    modelo: "gemini-3.8-flash",
    chave: "AIza-chave-do-modelo",
    telegram: Some(#("123:tok-tg", "@belle_bot")),
    discord: None,
    whatsapp: False,
    gemini: Some("AIza-chave-do-modelo"),
    memoria: perguntas.SemMemoria,
    tela: perguntas.TelaTemporaria,
  )
}

fn on() -> perguntas.Maquina {
  perguntas.Maquina(computador: True, vagas: 3, motivo: "")
}

fn segredos() -> arquivos.Segredos {
  arquivos.Segredos(
    computador: "s-computador",
    computador_interno: "s-interno",
    saida: "s-saida",
    saida_credencial: "s-credencial",
    cofre: "s-cofre",
    searxng: "s-searxng",
    whatsapp_senha: "s-whatsapp",
    whatsapp_webhook: "s-webhook",
  )
}

fn env_lines(r, maquina) -> List(String) {
  let assert Ok(env) = arquivos.env(r, maquina, segredos())
  string.split(env, "\n")
}

pub fn the_yaml_is_read_by_the_instance_test() {
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(respostas()))
  let assert Ok(provider) = dict.get(cfg.providers, "gemini")
  provider.model |> should.equal(Some("gemini-3.8-flash"))
  cfg.telegram.enabled |> should.be_true
  cfg.discord.enabled |> should.be_false
  cfg.whatsapp.enabled |> should.be_false
  cfg.conversation.recall.enabled |> should.be_false
}

pub fn the_instance_is_born_closed_test() {
  // W9: closed group; W10: no admin until the pairing code is used.
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(respostas()))
  cfg.access.mode |> should.equal(config.Allowlist)
  cfg.access.admins |> should.equal([])
  cfg.access.members |> should.equal([])
}

pub fn no_key_is_written_in_the_yaml_test() {
  let yaml = arquivos.yaml(respostas())
  yaml |> string.contains("AIza-chave-do-modelo") |> should.be_false
  yaml |> string.contains("tok-tg") |> should.be_false
}

pub fn the_keys_go_to_env_test() {
  let lines = env_lines(respostas(), on())
  lines
  |> list.contains("SUPERNOVA_PROVIDER_GEMINI_API_KEY='AIza-chave-do-modelo'")
  |> should.be_true
  lines
  |> list.contains("SUPERNOVA_GEMINI_API_KEY='AIza-chave-do-modelo'")
  |> should.be_true
  lines
  |> list.contains("SUPERNOVA_TELEGRAM_TOKEN='123:tok-tg'")
  |> should.be_true
}

pub fn the_computer_with_its_places_and_secrets_test() {
  let lines = env_lines(respostas(), on())
  lines
  |> list.contains("COMPOSE_PROFILES='computador,tela-temporaria'")
  |> should.be_true
  lines |> list.contains("SUPERNOVA_COMPUTADOR_VAGAS='3'") |> should.be_true
  lines
  |> list.contains("SUPERNOVA_COMPUTER_URL='http://despachante:7071'")
  |> should.be_true
  lines
  |> list.contains("SUPERNOVA_COMPUTER_TOKEN='s-computador'")
  |> should.be_true
  lines
  |> list.contains("SUPERNOVA_COMPUTADOR_TOKEN_INTERNO='s-interno'")
  |> should.be_true
  lines |> list.contains("SUPERNOVA_SAIDA_TOKEN='s-saida'") |> should.be_true
  lines
  |> list.contains("SUPERNOVA_SAIDA_CREDENCIAL='s-credencial'")
  |> should.be_true
  lines |> list.contains("SUPERNOVA_COFRE_KEY='s-cofre'") |> should.be_true
  lines
  |> list.contains("SUPERNOVA_SEARXNG_SECRET='s-searxng'")
  |> should.be_true
  lines
  |> list.contains(
    "SUPERNOVA_TELA_TEMPORARIA='http://cloudflared-temporario:2000/quicktunnel'",
  )
  |> should.be_true
}

pub fn a_fixed_tunnel_test() {
  let r =
    perguntas.Respostas(
      ..respostas(),
      tela: perguntas.TelaFixa("tok-tunel", "https://tela.exemplo.org"),
    )
  let lines = env_lines(r, on())
  lines
  |> list.contains("COMPOSE_PROFILES='computador,tela-fixa'")
  |> should.be_true
  lines |> list.contains("SUPERNOVA_TELA_TOKEN='tok-tunel'") |> should.be_true
  lines
  |> list.contains("SUPERNOVA_TELA_URL='https://tela.exemplo.org'")
  |> should.be_true
}

pub fn without_the_computer_nothing_of_it_test() {
  let off = perguntas.Maquina(computador: False, vagas: 0, motivo: "x")
  let r = perguntas.Respostas(..respostas(), tela: perguntas.SemTela)
  let env = string.join(env_lines(r, off), "\n")
  env |> string.contains("COMPOSE_PROFILES=''") |> should.be_true
  env |> string.contains("SUPERNOVA_COMPUTER_URL") |> should.be_false
  env |> string.contains("TELA") |> should.be_false
}

pub fn whatsapp_turns_on_its_bridge_test() {
  let r = perguntas.Respostas(..respostas(), whatsapp: True)
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
  cfg.whatsapp.enabled |> should.be_true
  let lines = env_lines(r, on())
  lines
  |> list.contains("COMPOSE_PROFILES='computador,tela-temporaria,whatsapp'")
  |> should.be_true
  lines |> list.contains("SUPERNOVA_WHATSAPP_ENABLED='true'") |> should.be_true
  lines
  |> list.contains("SUPERNOVA_WHATSAPP_BASIC_AUTH='supernova:s-whatsapp'")
  |> should.be_true
  lines
  |> list.contains("SUPERNOVA_WHATSAPP_WEBHOOK_SECRET='s-webhook'")
  |> should.be_true
}

pub fn discord_test() {
  let r =
    perguntas.Respostas(
      ..respostas(),
      telegram: None,
      discord: Some(#("tok-dc", "belle")),
    )
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
  cfg.discord.enabled |> should.be_true
  cfg.telegram.enabled |> should.be_false
  env_lines(r, on())
  |> list.contains("SUPERNOVA_DISCORD_TOKEN='tok-dc'")
  |> should.be_true
}

pub fn memory_test() {
  let r =
    perguntas.Respostas(
      ..respostas(),
      memoria: perguntas.MemoriaPerplexity("pplx-chave"),
    )
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
  cfg.conversation.recall.enabled |> should.be_true
  cfg.conversation.recall.provider |> should.equal("perplexity")
  env_lines(r, on())
  |> list.contains("SUPERNOVA_PERPLEXITY_API_KEY='pplx-chave'")
  |> should.be_true

  let r = perguntas.Respostas(..respostas(), memoria: perguntas.MemoriaGemini)
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
  cfg.conversation.recall.provider |> should.equal("gemini")
}

pub fn another_provider_test() {
  let r =
    perguntas.Respostas(
      ..respostas(),
      provedor: "openai",
      modelo: "gpt-5.4",
      chave: "sk-x",
      gemini: None,
    )
  let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
  dict.keys(cfg.providers) |> should.equal(["openai"])
  let lines = env_lines(r, on())
  lines
  |> list.contains("SUPERNOVA_PROVIDER_OPENAI_API_KEY='sk-x'")
  |> should.be_true
  lines
  |> list.any(string.starts_with(_, "SUPERNOVA_GEMINI_API_KEY"))
  |> should.be_false
}

pub fn a_value_that_would_break_the_env_file_is_refused_test() {
  let r = perguntas.Respostas(..respostas(), chave: "abc'def")
  arquivos.env(r, on(), segredos()) |> should.be_error
  let r = perguntas.Respostas(..respostas(), chave: "abc\ndef")
  arquivos.env(r, on(), segredos()) |> should.be_error
}

pub fn fresh_secrets_are_long_and_different_test() {
  let a = arquivos.segredos_novos()
  let b = arquivos.segredos_novos()
  string.length(a.cofre) |> should.equal(64)
  string.length(a.computador) |> should.equal(48)
  { a.cofre != b.cofre } |> should.be_true
  { a.computador != a.computador_interno } |> should.be_true
}

pub fn the_yaml_passes_the_instances_validation_test() {
  [
    respostas(),
    perguntas.Respostas(
      ..respostas(),
      whatsapp: True,
      discord: Some(#("d", "b")),
    ),
    perguntas.Respostas(..respostas(), memoria: perguntas.MemoriaGemini),
  ]
  |> list.each(fn(r) {
    let assert Ok(cfg) = config.parse_yaml(arquivos.yaml(r))
    config.validate(cfg) |> should.equal(Ok(Nil))
  })
}
