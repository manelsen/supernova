//// PRD-W, W-04 (W11): the wizard checks each key with one minimal real
//// call, here against the fake servers. None of these calls generates
//// text: they read a model, a bot or an account, which costs nothing.

import discord_fake
import gemini_fake
import gleam/erlang/process
import gleam/string
import gleeunit/should
import supernova/instalacao/conferencia
import telegram_fake

fn bases_with(gemini: String, other: String, telegram: String) {
  conferencia.Bases(
    gemini: gemini,
    anthropic: other,
    openai: other,
    mistral: other,
    perplexity: other,
    telegram: telegram,
    discord: other,
  )
}

fn gemini_bases() -> conferencia.Bases {
  let base = gemini_fake.start(process.new_subject())
  bases_with(base, "http://127.0.0.1:1", "http://127.0.0.1:1")
}

pub fn a_good_gemini_key_and_model_pass_test() {
  conferencia.modelo(gemini_bases(), "gemini", "chave-boa", "gemini-3.8-flash")
  |> should.equal(Ok(Nil))
}

pub fn a_bad_gemini_key_says_so_test() {
  let assert Error(conferencia.ChaveRecusada(motivo)) =
    conferencia.modelo(
      gemini_bases(),
      "gemini",
      "chave-ruim",
      "gemini-3.8-flash",
    )
  motivo |> string.contains("API key not valid") |> should.be_true
}

pub fn a_model_that_does_not_exist_says_so_test() {
  let assert Error(conferencia.ModeloInexistente(_)) =
    conferencia.modelo(gemini_bases(), "gemini", "chave-boa", "nao-existe")
}

pub fn an_unreachable_provider_is_a_network_error_test() {
  let assert Error(conferencia.SemRede(_)) =
    conferencia.modelo(
      bases_with("http://127.0.0.1:1", "", ""),
      "gemini",
      "chave-boa",
      "gemini-3.8-flash",
    )
}

pub fn openai_style_providers_read_the_model_test() {
  let api = discord_fake.start_api()
  let bases = bases_with("", api.base_url, "")
  discord_fake.script(api, "/v1/models/gpt-5.4", 200, "{\"id\":\"gpt-5.4\"}")
  conferencia.modelo(bases, "openai", "sk-boa", "gpt-5.4")
  |> should.equal(Ok(Nil))
  let req = discord_fake.expect_request(api, "/v1/models/gpt-5.4", 1000)
  req.method |> should.equal("GET")

  discord_fake.script(
    api,
    "/v1/models/gpt-5.4",
    401,
    "{\"error\":{\"message\":\"Incorrect API key provided\"}}",
  )
  let assert Error(conferencia.ChaveRecusada(motivo)) =
    conferencia.modelo(bases, "openai", "sk-ruim", "gpt-5.4")
  motivo |> string.contains("Incorrect API key") |> should.be_true

  discord_fake.script(api, "/v1/models/claude", 404, "{}")
  let assert Error(conferencia.ModeloInexistente(_)) =
    conferencia.modelo(bases, "anthropic", "sk-ant", "claude")

  discord_fake.script(api, "/v1/models/deepseek", 200, "{}")
  conferencia.modelo(bases, "mistral", "m-boa", "deepseek")
  |> should.equal(Ok(Nil))
}

pub fn the_telegram_bot_answers_with_its_name_test() {
  let fake = telegram_fake.start(process.new_subject())
  let bases = bases_with("", "", fake.base_url)
  telegram_fake.queue(
    fake,
    "getMe",
    200,
    "{\"ok\":true,\"result\":{\"id\":1,\"is_bot\":true,\"username\":\"belle_bot\"}}",
  )
  conferencia.telegram(bases, "123:abc")
  |> should.equal(Ok("@belle_bot"))

  telegram_fake.queue(
    fake,
    "getMe",
    401,
    telegram_fake.error_body(401, "Unauthorized"),
  )
  let assert Error(conferencia.ChaveRecusada(motivo)) =
    conferencia.telegram(bases, "123:ruim")
  motivo |> string.contains("Unauthorized") |> should.be_true
}

pub fn the_discord_bot_answers_with_its_name_test() {
  let api = discord_fake.start_api()
  let bases = bases_with("", api.base_url, "")
  discord_fake.script(
    api,
    "/api/v10/users/@me",
    200,
    "{\"id\":\"99\",\"username\":\"belle\",\"bot\":true}",
  )
  conferencia.discord(bases, "tok")
  |> should.equal(Ok("belle"))

  discord_fake.script(
    api,
    "/api/v10/users/@me",
    401,
    "{\"message\":\"401: Unauthorized\",\"code\":0}",
  )
  let assert Error(conferencia.ChaveRecusada(_)) =
    conferencia.discord(bases, "ruim")
}

pub fn the_perplexity_key_is_checked_without_spending_test() {
  // An empty input fails validation after the key is accepted: nothing is
  // embedded, nothing is charged.
  let api = discord_fake.start_api()
  let bases = bases_with("", api.base_url, "")
  discord_fake.script(
    api,
    "/v1/embeddings",
    400,
    "{\"error\":{\"message\":\"input is required\"}}",
  )
  conferencia.perplexity(bases, "pplx-boa") |> should.equal(Ok(Nil))
  let req = discord_fake.expect_request(api, "/v1/embeddings", 1000)
  req.body |> string.contains("\"input\":[]") |> should.be_true

  discord_fake.script(
    api,
    "/v1/embeddings",
    401,
    "{\"error\":{\"message\":\"Invalid API key\"}}",
  )
  let assert Error(conferencia.ChaveRecusada(_)) =
    conferencia.perplexity(bases, "pplx-ruim")
}

pub fn the_gemini_key_alone_is_checked_by_listing_test() {
  conferencia.gemini(gemini_bases(), "chave-boa") |> should.equal(Ok(Nil))
  let assert Error(conferencia.ChaveRecusada(_)) =
    conferencia.gemini(gemini_bases(), "chave-ruim")
}

pub fn the_reasons_are_said_in_portuguese_test() {
  conferencia.motivo(conferencia.ChaveRecusada("API key not valid"))
  |> should.equal("a chave foi recusada (API key not valid)")
  conferencia.motivo(conferencia.ModeloInexistente("gpt-9"))
  |> should.equal("o modelo gpt-9 não existe para esta chave")
  conferencia.motivo(conferencia.SemRede("timeout"))
  |> string.starts_with("não consegui falar com o serviço")
  |> should.be_true
}
