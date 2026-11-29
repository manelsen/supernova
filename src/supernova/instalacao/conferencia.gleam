//// The installer's key checks (PRD-W, W11): one minimal real call per key,
//// before anything is written. None of them generates text, so none is an
//// LLM call: they read a model, a bot or an account, which costs nothing.
//// The instance is not running yet, so there is no ledger to admit a call.

import gleam/dynamic/decode
import gleam/hackney
import gleam/http
import gleam/http/request
import gleam/json
import gleam/list
import gleam/result
import gleam/string

/// Where each service lives. Tests point them at fake servers.
pub type Bases {
  Bases(
    gemini: String,
    anthropic: String,
    openai: String,
    mistral: String,
    perplexity: String,
    telegram: String,
    discord: String,
  )
}

pub fn bases_reais() -> Bases {
  Bases(
    gemini: "https://generativelanguage.googleapis.com",
    anthropic: "https://api.anthropic.com",
    openai: "https://api.openai.com",
    mistral: "https://api.mistral.ai",
    perplexity: "https://api.perplexity.ai",
    telegram: "https://api.telegram.org",
    discord: "https://discord.com",
  )
}

pub type Falha {
  /// The service refused the key; the text is the service's own reason.
  ChaveRecusada(String)
  /// The key works, but the model does not exist for it.
  ModeloInexistente(String)
  /// The service did not answer, or answered something unexpected.
  SemRede(String)
}

/// What to tell the person, in Portuguese (W13).
pub fn motivo(falha: Falha) -> String {
  case falha {
    ChaveRecusada(razao) -> "a chave foi recusada (" <> razao <> ")"
    ModeloInexistente(modelo) ->
      "o modelo " <> modelo <> " não existe para esta chave"
    SemRede(razao) ->
      "não consegui falar com o serviço ("
      <> razao
      <> "). Confira a internet desta máquina"
  }
}

/// The agents' provider: reads the model with the key, which checks both.
pub fn modelo(
  bases: Bases,
  provedor: String,
  chave: String,
  modelo: String,
) -> Result(Nil, Falha) {
  let #(url, cabecalhos) = case provedor {
    "gemini" -> #(bases.gemini <> "/v1beta/models/" <> modelo, [
      #("x-goog-api-key", chave),
    ])
    "anthropic" -> #(bases.anthropic <> "/v1/models/" <> modelo, [
      #("x-api-key", chave),
      #("anthropic-version", "2023-06-01"),
    ])
    "openai" -> #(bases.openai <> "/v1/models/" <> modelo, [
      #("authorization", "Bearer " <> chave),
    ])
    _ -> #(bases.mistral <> "/v1/models/" <> modelo, [
      #("authorization", "Bearer " <> chave),
    ])
  }
  use #(status, corpo) <- result.try(envia(http.Get, url, cabecalhos, ""))
  case status {
    200 -> Ok(Nil)
    404 -> Error(ModeloInexistente(modelo))
    _ -> Error(recusa(status, corpo))
  }
}

/// A Gemini key on its own (memory, media): lists the models.
pub fn gemini(bases: Bases, chave: String) -> Result(Nil, Falha) {
  use #(status, corpo) <- result.try(envia(
    http.Get,
    bases.gemini <> "/v1beta/models",
    [#("x-goog-api-key", chave)],
    "",
  ))
  case status {
    200 -> Ok(Nil)
    _ -> Error(recusa(status, corpo))
  }
}

/// The Perplexity key (memory): an embedding of nothing. The key is checked
/// before the input, so a good key gets a validation error and nothing is
/// embedded or charged.
pub fn perplexity(bases: Bases, chave: String) -> Result(Nil, Falha) {
  use #(status, corpo) <- result.try(envia(
    http.Post,
    bases.perplexity <> "/v1/embeddings",
    [
      #("authorization", "Bearer " <> chave),
      #("content-type", "application/json"),
    ],
    "{\"model\":\"pplx-embed-v1-0.6b\",\"input\":[]}",
  ))
  case status {
    401 | 403 -> Error(recusa(status, corpo))
    status if status >= 500 -> Error(SemRede("HTTP " <> string.inspect(status)))
    _ -> Ok(Nil)
  }
}

/// A Telegram bot token: getMe. Ok with the bot's @name.
pub fn telegram(bases: Bases, token: String) -> Result(String, Falha) {
  use #(status, corpo) <- result.try(envia(
    http.Get,
    bases.telegram <> "/bot" <> token <> "/getMe",
    [],
    "",
  ))
  let nome =
    json.parse(corpo, {
      use nome <- decode.subfield(["result", "username"], decode.string)
      decode.success(nome)
    })
  case status, nome {
    200, Ok(nome) -> Ok("@" <> nome)
    _, _ -> Error(recusa(status, corpo))
  }
}

/// A Discord bot token: the bot's own user. Ok with its name.
pub fn discord(bases: Bases, token: String) -> Result(String, Falha) {
  use #(status, corpo) <- result.try(envia(
    http.Get,
    bases.discord <> "/api/v10/users/@me",
    [#("authorization", "Bot " <> token)],
    "",
  ))
  let nome =
    json.parse(corpo, {
      use nome <- decode.field("username", decode.string)
      decode.success(nome)
    })
  case status, nome {
    200, Ok(nome) -> Ok(nome)
    _, _ -> Error(recusa(status, corpo))
  }
}

fn recusa(status: Int, corpo: String) -> Falha {
  case status >= 500 {
    True -> SemRede("HTTP " <> string.inspect(status))
    False -> ChaveRecusada(razao(status, corpo))
  }
}

/// The service's own words, from the usual places in an error body.
fn razao(status: Int, corpo: String) -> String {
  let em = fn(caminho) {
    json.parse(corpo, {
      use texto <- decode.subfield(caminho, decode.string)
      decode.success(texto)
    })
  }
  em(["error", "message"])
  |> result.lazy_or(fn() { em(["description"]) })
  |> result.lazy_or(fn() { em(["message"]) })
  |> result.unwrap("HTTP " <> string.inspect(status))
}

fn envia(
  metodo: http.Method,
  url: String,
  cabecalhos: List(#(String, String)),
  corpo: String,
) -> Result(#(Int, String), Falha) {
  case request.to(url) {
    Error(_) -> Error(SemRede("endereço inválido"))
    Ok(req) -> {
      let req =
        cabecalhos
        |> list.fold(
          req |> request.set_method(metodo) |> request.set_body(corpo),
          fn(req, par) { request.set_header(req, par.0, par.1) },
        )
      case hackney.send(req) {
        Ok(resposta) -> Ok(#(resposta.status, resposta.body))
        Error(erro) -> Error(SemRede(string.inspect(erro)))
      }
    }
  }
}
