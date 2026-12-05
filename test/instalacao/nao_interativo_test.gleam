//// PRD-W, W-07: the same answers from the environment (a respostas file
//// passed with docker run --env-file), with the same validation.

import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/instalacao/conferencia
import supernova/instalacao/nao_interativo
import supernova/instalacao/perguntas

fn on() -> perguntas.Maquina {
  perguntas.Maquina(computador: True, vagas: 4, motivo: "")
}

const minimo = [
  #("INSTALAR_PROVEDOR", "gemini"),
  #("INSTALAR_CHAVE", "chave-boa"),
  #("INSTALAR_TELEGRAM", "tg"),
]

fn com(extra: List(#(String, String))) -> List(#(String, String)) {
  list.append(minimo, extra)
}

pub fn the_least_is_enough_test() {
  let assert Ok(r) = nao_interativo.respostas(minimo, on())
  r.provedor |> should.equal("gemini")
  r.modelo |> should.equal("gemini-3.8-flash")
  r.chave |> should.equal("chave-boa")
  r.telegram |> should.equal(Some(#("tg", "")))
  r.discord |> should.equal(None)
  r.whatsapp |> should.be_false
  r.gemini |> should.equal(Some("chave-boa"))
  r.memoria |> should.equal(perguntas.SemMemoria)
  r.tela |> should.equal(perguntas.TelaTemporaria)
}

pub fn every_answer_test() {
  let token = "eyJhIjoiY29udGEiLCJ0IjoidHVuZWwiLCJzIjoic2VncmVkbyJ9"
  let assert Ok(r) =
    nao_interativo.respostas(
      [
        #("INSTALAR_PROVEDOR", "openai"),
        #("INSTALAR_MODELO", "gpt-5.4"),
        #("INSTALAR_CHAVE", "sk"),
        #("INSTALAR_DISCORD", "dc"),
        #("INSTALAR_WHATSAPP", "sim"),
        #("INSTALAR_MEMORIA", "perplexity"),
        #("INSTALAR_MEMORIA_CHAVE", "pplx"),
        #("INSTALAR_GEMINI", "gem"),
        #("INSTALAR_TELA", "fixa"),
        #("INSTALAR_TELA_TOKEN", token),
        #("INSTALAR_TELA_ENDERECO", "https://tela.exemplo.org"),
      ],
      on(),
    )
  r.provedor |> should.equal("openai")
  r.modelo |> should.equal("gpt-5.4")
  r.discord |> should.equal(Some(#("dc", "")))
  r.whatsapp |> should.be_true
  r.memoria |> should.equal(perguntas.MemoriaPerplexity("pplx"))
  r.gemini |> should.equal(Some("gem"))
  r.tela
  |> should.equal(perguntas.TelaFixa(token, "https://tela.exemplo.org"))
}

pub fn what_is_wrong_is_said_all_at_once_test() {
  let assert Error(erros) =
    nao_interativo.respostas(
      [
        #("INSTALAR_PROVEDOR", "outro"),
        #("INSTALAR_MEMORIA", "perplexity"),
        #("INSTALAR_TELA", "fixa"),
        #("INSTALAR_TELA_TOKEN", "abc"),
      ],
      on(),
    )
  let texto = string.join(erros, "\n")
  texto |> string.contains("INSTALAR_PROVEDOR") |> should.be_true
  texto |> string.contains("INSTALAR_CHAVE") |> should.be_true
  texto |> string.contains("pelo menos um canal") |> should.be_true
  texto |> string.contains("INSTALAR_MEMORIA_CHAVE") |> should.be_true
  texto |> string.contains("INSTALAR_TELA_TOKEN") |> should.be_true
  texto |> string.contains("INSTALAR_TELA_ENDERECO") |> should.be_true
}

pub fn memory_with_the_gemini_key_test() {
  let assert Ok(r) =
    nao_interativo.respostas(com([#("INSTALAR_MEMORIA", "gemini")]), on())
  r.memoria |> should.equal(perguntas.MemoriaGemini)
  r.gemini |> should.equal(Some("chave-boa"))
}

pub fn without_the_computer_no_screen_test() {
  let off = perguntas.Maquina(computador: False, vagas: 0, motivo: "x")
  let assert Ok(r) =
    nao_interativo.respostas(com([#("INSTALAR_TELA", "fixa")]), off)
  r.tela |> should.equal(perguntas.SemTela)
}

fn checks(recusa: String) -> perguntas.Conferir {
  let chave = fn(c) {
    case c == recusa {
      True -> Error(conferencia.ChaveRecusada("não"))
      False -> Ok(Nil)
    }
  }
  perguntas.Conferir(
    modelo: fn(_, c, _) { chave(c) },
    gemini: chave,
    perplexity: chave,
    telegram: fn(t) {
      case chave(t) {
        Ok(_) -> Ok("@bot")
        Error(e) -> Error(e)
      }
    },
    discord: fn(t) {
      case chave(t) {
        Ok(_) -> Ok("bot")
        Error(e) -> Error(e)
      }
    },
  )
}

pub fn the_keys_are_checked_like_in_the_questions_test() {
  let assert Ok(r) = nao_interativo.respostas(minimo, on())
  let assert Ok(r) = nao_interativo.conferir(r, checks("nenhuma"))
  // The bot's name comes from the check.
  r.telegram |> should.equal(Some(#("tg", "@bot")))
  let assert Error(erros) = nao_interativo.conferir(r, checks("tg"))
  string.join(erros, "\n")
  |> string.contains("INSTALAR_TELEGRAM")
  |> should.be_true
  let assert Error(erros) = nao_interativo.conferir(r, checks("chave-boa"))
  string.join(erros, "\n")
  |> string.contains("INSTALAR_CHAVE")
  |> should.be_true
}
