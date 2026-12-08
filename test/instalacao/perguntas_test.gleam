//// PRD-W, W-04: the wizard's questions, answered from a script. Keys are
//// checked by fake functions here; conferencia_test checks the real calls
//// against fake servers.

import gleam/bit_array
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import instalar_sandbox
import supernova/instalacao/conferencia
import supernova/instalacao/perguntas

type Run {
  Run(
    result: Result(perguntas.Respostas, perguntas.Erro),
    out: List(String),
    prompts: List(String),
  )
}

/// Keys that start with "ruim" are refused; the model "nao-existe" does not
/// exist; bots are named after their token.
fn fake_checks() -> perguntas.Conferir {
  let chave = fn(chave) {
    case string.starts_with(chave, "ruim") {
      True -> Error(conferencia.ChaveRecusada("API key not valid"))
      False -> Ok(Nil)
    }
  }
  perguntas.Conferir(
    modelo: fn(_, chave_, modelo) {
      case modelo {
        "nao-existe" -> Error(conferencia.ModeloInexistente(modelo))
        _ -> chave(chave_)
      }
    },
    gemini: chave,
    perplexity: chave,
    telegram: fn(token) {
      case chave(token) {
        Ok(_) -> Ok("@bot_" <> token)
        Error(e) -> Error(e)
      }
    },
    discord: fn(token) {
      case chave(token) {
        Ok(_) -> Ok("disc_" <> token)
        Error(e) -> Error(e)
      }
    },
  )
}

fn on() -> perguntas.Maquina {
  perguntas.Maquina(computador: True, vagas: 4, motivo: "")
}

fn run(answers: List(String), maquina: perguntas.Maquina) -> Run {
  let inbox = process.new_subject()
  let outbox = process.new_subject()
  let prompts = process.new_subject()
  list.each(answers, process.send(inbox, _))
  let io =
    perguntas.Io(
      diga: fn(line) { process.send(outbox, line) },
      pergunte: fn(prompt) {
        process.send(outbox, prompt)
        process.send(prompts, prompt)
        process.receive(inbox, 0)
      },
    )
  let result = perguntas.perguntar(io, fake_checks(), maquina)
  Run(result, drain(outbox, []), drain(prompts, []))
}

fn drain(subject, acc) {
  case process.receive(subject, 0) {
    Ok(line) -> drain(subject, [line, ..acc])
    Error(_) -> list.reverse(acc)
  }
}

fn text(run: Run) -> String {
  string.join(run.out, "\n")
}

/// Gemini, its default model, a key, Telegram only, no memory, the
/// temporary tunnel.
const simplest = ["", "", "chave-boa", "", "tg", "n", "n", ""]

pub fn the_simplest_answers_test() {
  let run = run(list.append(simplest, [""]), on())
  let assert Ok(r) = run.result
  r.provedor |> should.equal("gemini")
  r.modelo |> should.equal("gemini-3.8-flash")
  r.chave |> should.equal("chave-boa")
  r.telegram |> should.equal(Some(#("tg", "@bot_tg")))
  r.discord |> should.equal(None)
  r.whatsapp |> should.be_false
  r.memoria |> should.equal(perguntas.SemMemoria)
  // The agents' Gemini key also reads media: no question about it.
  r.gemini |> should.equal(Some("chave-boa"))
  r.tela |> should.equal(perguntas.TelaTemporaria)
}

pub fn a_refused_key_shows_why_and_asks_again_test() {
  let run =
    run(["", "", "ruim-1", "chave-boa", "", "tg", "n", "n", "", ""], on())
  let assert Ok(r) = run.result
  r.chave |> should.equal("chave-boa")
  text(run)
  |> string.contains(
    "Esta chave não funcionou: a chave foi recusada (API key not valid).",
  )
  |> should.be_true
  run.out
  |> list.filter(string.starts_with(_, "Cole a chave da API do Gemini"))
  |> list.length
  |> should.equal(2)
}

pub fn a_model_that_does_not_exist_asks_for_the_model_again_test() {
  let run =
    run(
      [
        "",
        "nao-existe",
        "chave-boa",
        "gemini-3.8-pro",
        "",
        "tg",
        "n",
        "n",
        "",
        "",
      ],
      on(),
    )
  let assert Ok(r) = run.result
  r.modelo |> should.equal("gemini-3.8-pro")
  text(run)
  |> string.contains("o modelo nao-existe não existe para esta chave")
  |> should.be_true
}

pub fn another_provider_asks_for_media_separately_test() {
  // OpenAI, its model, a key; Telegram; no memory; a Gemini key for media.
  let run =
    run(["3", "", "sk-boa", "", "tg", "n", "n", "", "gem-boa", ""], on())
  let assert Ok(r) = run.result
  r.provedor |> should.equal("openai")
  r.modelo |> should.equal("gpt-5.4-2026-03-05")
  r.gemini |> should.equal(Some("gem-boa"))
}

pub fn media_can_stay_off_test() {
  let run = run(["3", "", "sk-boa", "", "tg", "n", "n", "", "", ""], on())
  let assert Ok(r) = run.result
  r.gemini |> should.equal(None)
}

pub fn a_bad_telegram_token_asks_again_test() {
  let run =
    run(["", "", "chave-boa", "", "ruim-tg", "tg", "n", "n", "", ""], on())
  let assert Ok(r) = run.result
  r.telegram |> should.equal(Some(#("tg", "@bot_tg")))
  text(run) |> string.contains("Este token não funcionou") |> should.be_true
}

pub fn discord_and_whatsapp_test() {
  let run = run(["", "", "chave-boa", "n", "s", "dc", "s", "", ""], on())
  let assert Ok(r) = run.result
  r.telegram |> should.equal(None)
  r.discord |> should.equal(Some(#("dc", "disc_dc")))
  r.whatsapp |> should.be_true
}

pub fn at_least_one_channel_test() {
  let run =
    run(["", "", "chave-boa", "n", "n", "n", "", "tg", "n", "n", "", ""], on())
  let assert Ok(r) = run.result
  r.telegram |> should.equal(Some(#("tg", "@bot_tg")))
  text(run)
  |> string.contains("Escolha pelo menos um canal")
  |> should.be_true
}

pub fn memory_with_perplexity_test() {
  let run =
    run(["", "", "chave-boa", "", "tg", "n", "n", "2", "pplx", ""], on())
  let assert Ok(r) = run.result
  r.memoria |> should.equal(perguntas.MemoriaPerplexity("pplx"))
}

pub fn memory_with_the_same_gemini_key_test() {
  let run = run(["", "", "chave-boa", "", "tg", "n", "n", "3", "", ""], on())
  let assert Ok(r) = run.result
  r.memoria |> should.equal(perguntas.MemoriaGemini)
  r.gemini |> should.equal(Some("chave-boa"))
}

pub fn a_fixed_tunnel_needs_its_address_test() {
  let token =
    bit_array.base64_encode(
      <<"{\"a\":\"conta\",\"t\":\"tunel\",\"s\":\"segredo\"}":utf8>>,
      True,
    )
  let run =
    run(
      list.append(simplest, [
        token,
        "tela.exemplo.org",
        "https://tela.exemplo.org",
      ]),
      on(),
    )
  let assert Ok(r) = run.result
  r.tela
  |> should.equal(perguntas.TelaFixa(token, "https://tela.exemplo.org"))
  text(run) |> string.contains("https://") |> should.be_true
}

pub fn something_that_is_not_a_tunnel_token_asks_again_test() {
  let run = run(list.append(simplest, ["abc", ""]), on())
  let assert Ok(r) = run.result
  r.tela |> should.equal(perguntas.TelaTemporaria)
  text(run)
  |> string.contains("não parece um token de túnel do Cloudflare")
  |> should.be_true
}

pub fn without_the_computer_there_is_no_tunnel_question_test() {
  let maquina =
    perguntas.Maquina(computador: False, vagas: 0, motivo: "pouca memória")
  let run = run(simplest, maquina)
  let assert Ok(r) = run.result
  r.tela |> should.equal(perguntas.SemTela)
  text(run) |> string.contains("túnel") |> should.be_false
}

pub fn the_end_of_the_input_cancels_test() {
  run(["", ""], on()).result |> should.equal(Error(perguntas.Cancelado))
}

pub fn the_summary_says_what_turns_on_test() {
  let assert Ok(r) = run(list.append(simplest, [""]), on()).result
  let resumo = string.join(perguntas.resumo(r, on()), "\n")
  resumo |> string.contains("Gemini, modelo gemini-3.8-flash") |> should.be_true
  resumo |> string.contains("Telegram (@bot_tg)") |> should.be_true
  resumo |> string.contains("ligado, com 4 vagas") |> should.be_true
  resumo |> string.contains("Sondas") |> should.be_true
  resumo
  |> string.contains(
    "A busca na web das sondas fica desligada até configurar SUPERNOVA_TAVILY_API_KEY no .env.",
  )
  |> should.be_true
  resumo |> string.contains("túnel temporário") |> should.be_true
  resumo
  |> string.contains("Memória de conversas antigas: desligada")
  |> should.be_true
  resumo |> string.contains("grupo fechado") |> should.be_true
}

pub fn the_summary_says_why_there_are_fewer_places_test() {
  let assert Ok(r) = run(list.append(simplest, [""]), on()).result
  let maquina = perguntas.Maquina(computador: True, vagas: 2, motivo: "")
  let resumo = string.join(perguntas.resumo(r, maquina), "\n")
  resumo |> string.contains("ligado, com 2 vagas") |> should.be_true
  resumo |> string.contains("Com 8 GB de memória seriam 4") |> should.be_true
}

pub fn the_summary_says_why_the_computer_is_off_test() {
  let maquina =
    perguntas.Maquina(computador: False, vagas: 0, motivo: "pouca memória")
  let assert Ok(r) = run(simplest, maquina).result
  let resumo = string.join(perguntas.resumo(r, maquina), "\n")
  resumo
  |> string.contains("Computador das agentes: desligado, porque pouca memória")
  |> should.be_true
  resumo |> string.contains("Sondas") |> should.be_true
  resumo |> string.contains("precisam do computador") |> should.be_true
}

/// Section 5: every output of the wizard is plain text, and every question
/// ends saying its default.
pub fn every_output_is_accessible_test() {
  [
    run(list.append(simplest, [""]), on()),
    run(["", "", "ruim-1", "chave-boa", "", "tg", "n", "n", "", ""], on()),
    run(["3", "", "sk-boa", "", "tg", "n", "n", "", "gem-boa", ""], on()),
    run(["", "", "chave-boa", "n", "s", "dc", "s", "", ""], on()),
    run(["", "", "chave-boa", "", "tg", "n", "n", "2", "pplx", ""], on()),
    run(list.append(simplest, ["abc", ""]), on()),
  ]
  |> list.each(fn(run) {
    let all = text(run)
    instalar_sandbox.assert_accessible(all)
    let resumo = case run.result {
      Ok(r) -> string.join(perguntas.resumo(r, on()), "\n")
      Error(_) -> ""
    }
    instalar_sandbox.assert_accessible(resumo)
  })
}

pub fn every_question_says_its_default_test() {
  let run =
    run(
      ["3", "", "sk-boa", "s", "tg", "s", "dc", "s", "2", "pplx", "", ""],
      on(),
    )
  run.prompts
  |> list.filter(fn(prompt) {
    !string.contains(prompt, "Padrão:")
    && !string.contains(prompt, "Sem padrão")
  })
  |> should.equal([])
  // And there were questions.
  run.prompts |> list.length |> should.equal(12)
}

pub fn a_bot_not_checked_has_no_name_in_the_summary_test() {
  let assert Ok(r) = run(list.append(simplest, [""]), on()).result
  let r = perguntas.Respostas(..r, telegram: Some(#("tg", "")))
  string.join(perguntas.resumo(r, on()), "\n")
  |> string.contains("Canais: Telegram.")
  |> should.be_true
}
