//// The installer's answers without questions (PRD-W, W-07): from the
//// environment, which instalar.sh fills from a respostas file with
//// `docker run --env-file` (read by Docker, never run as shell). The same
//// rules as the questions, and the same key checks; what is wrong is said
//// all at once, by the variable's name.
////
//// INSTALAR_PROVEDOR (gemini, mistral, openai, anthropic), INSTALAR_MODELO,
//// INSTALAR_CHAVE; INSTALAR_TELEGRAM, INSTALAR_DISCORD (tokens),
//// INSTALAR_WHATSAPP (sim); INSTALAR_MEMORIA (nao, perplexity, gemini),
//// INSTALAR_MEMORIA_CHAVE; INSTALAR_GEMINI (media); INSTALAR_TELA
//// (temporaria, fixa), INSTALAR_TELA_TOKEN, INSTALAR_TELA_ENDERECO.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/instalacao/conferencia
import supernova/instalacao/perguntas.{
  type Conferir, type Maquina, type Respostas, MemoriaGemini, MemoriaPerplexity,
  SemMemoria, SemTela, TelaFixa, TelaTemporaria,
}

/// The answers, or every problem found.
pub fn respostas(
  ambiente: List(#(String, String)),
  maquina: Maquina,
) -> Result(Respostas, List(String)) {
  let valor = fn(nome) {
    case list.key_find(ambiente, nome) |> result.map(string.trim) {
      Ok("") | Error(Nil) -> None
      Ok(v) -> Some(v)
    }
  }
  let provedor = valor("INSTALAR_PROVEDOR") |> option.unwrap("gemini")
  let modelo_padrao = perguntas.modelo_padrao(provedor)
  let chave = valor("INSTALAR_CHAVE")
  let telegram = valor("INSTALAR_TELEGRAM")
  let discord = valor("INSTALAR_DISCORD")
  let whatsapp = valor("INSTALAR_WHATSAPP") == Some("sim")
  let gemini_do_provedor = case provedor {
    "gemini" -> chave
    _ -> None
  }
  let memoria = case valor("INSTALAR_MEMORIA") {
    None | Some("nao") | Some("não") -> Ok(SemMemoria)
    Some("perplexity") ->
      valor("INSTALAR_MEMORIA_CHAVE")
      |> option.map(MemoriaPerplexity)
      |> option.to_result(
        "A memória com a Perplexity pede INSTALAR_MEMORIA_CHAVE.",
      )
    Some("gemini") ->
      case option.or(valor("INSTALAR_MEMORIA_CHAVE"), gemini_do_provedor) {
        Some(_) -> Ok(MemoriaGemini)
        None -> Error("A memória com o Gemini pede INSTALAR_MEMORIA_CHAVE.")
      }
    Some(outro) ->
      Error(
        "INSTALAR_MEMORIA="
        <> outro
        <> " não vale: use nao, perplexity ou gemini.",
      )
  }
  let gemini = case memoria {
    Ok(MemoriaGemini) ->
      option.or(valor("INSTALAR_MEMORIA_CHAVE"), gemini_do_provedor)
    _ -> option.or(gemini_do_provedor, valor("INSTALAR_GEMINI"))
  }
  let tela = case maquina.computador, valor("INSTALAR_TELA") {
    False, _ -> Ok(SemTela)
    True, None | True, Some("temporaria") | True, Some("temporária") ->
      Ok(TelaTemporaria)
    True, Some("fixa") -> {
      let token = case valor("INSTALAR_TELA_TOKEN") {
        Some(t) ->
          case perguntas.token_de_tunel(t) {
            True -> Ok(t)
            False ->
              Error(
                "INSTALAR_TELA_TOKEN não parece um token de túnel do Cloudflare.",
              )
          }
        None -> Error("A tela fixa pede INSTALAR_TELA_TOKEN.")
      }
      let endereco = case valor("INSTALAR_TELA_ENDERECO") {
        Some("https://" <> resto) if resto != "" -> Ok("https://" <> resto)
        _ ->
          Error(
            "A tela fixa pede INSTALAR_TELA_ENDERECO, começando com https://.",
          )
      }
      case token, endereco {
        Ok(t), Ok(e) -> Ok(TelaFixa(t, e))
        Error(a), Error(b) -> Error(a <> "\n" <> b)
        Error(a), _ | _, Error(a) -> Error(a)
      }
    }
    True, Some(outro) ->
      Error("INSTALAR_TELA=" <> outro <> " não vale: use temporaria ou fixa.")
  }
  let erros =
    [
      case modelo_padrao {
        Ok(_) -> None
        Error(Nil) ->
          Some(
            "INSTALAR_PROVEDOR="
            <> provedor
            <> " não vale: use gemini, mistral, openai ou anthropic.",
          )
      },
      case chave {
        Some(_) -> None
        None -> Some("Falta INSTALAR_CHAVE, a chave da API do provedor.")
      },
      case telegram, discord, whatsapp {
        None, None, False ->
          Some(
            "Ligue pelo menos um canal: INSTALAR_TELEGRAM, INSTALAR_DISCORD ou INSTALAR_WHATSAPP=sim.",
          )
        _, _, _ -> None
      },
      erro(memoria),
      erro(tela),
    ]
    |> option.values
    |> list.flat_map(string.split(_, "\n"))
  case erros, modelo_padrao, chave, memoria, tela {
    [], Ok(padrao), Some(chave), Ok(memoria), Ok(tela) ->
      Ok(perguntas.Respostas(
        provedor: provedor,
        modelo: valor("INSTALAR_MODELO") |> option.unwrap(padrao),
        chave: chave,
        telegram: option.map(telegram, fn(t) { #(t, "") }),
        discord: option.map(discord, fn(d) { #(d, "") }),
        whatsapp: whatsapp,
        gemini: gemini,
        memoria: memoria,
        tela: tela,
      ))
    _, _, _, _, _ -> Error(erros)
  }
}

fn erro(resultado: Result(a, String)) -> Option(String) {
  case resultado {
    Ok(_) -> None
    Error(motivo) -> Some(motivo)
  }
}

/// The same checks as the questions, every key; the bots' names come back.
pub fn conferir(
  r: Respostas,
  conferir: Conferir,
) -> Result(Respostas, List(String)) {
  let falha = fn(nome, f) { nome <> ": " <> conferencia.motivo(f) <> "." }
  let modelo =
    conferir.modelo(r.provedor, r.chave, r.modelo)
    |> result.map_error(falha("INSTALAR_CHAVE", _))
  let bot = fn(token, nome, confere) {
    case token {
      None -> Ok(None)
      Some(#(t, _)) ->
        confere(t)
        |> result.map(fn(n) { Some(#(t, n)) })
        |> result.map_error(falha(nome, _))
    }
  }
  let telegram = bot(r.telegram, "INSTALAR_TELEGRAM", conferir.telegram)
  let discord = bot(r.discord, "INSTALAR_DISCORD", conferir.discord)
  let memoria = case r.memoria {
    MemoriaPerplexity(c) ->
      conferir.perplexity(c)
      |> result.map_error(falha("INSTALAR_MEMORIA_CHAVE", _))
    _ -> Ok(Nil)
  }
  let gemini = case r.gemini {
    Some(c) if c != r.chave ->
      conferir.gemini(c) |> result.map_error(falha("INSTALAR_GEMINI", _))
    _ -> Ok(Nil)
  }
  let erros =
    [erro(modelo), erro(telegram), erro(discord), erro(memoria), erro(gemini)]
    |> option.values
  case erros, telegram, discord {
    [], Ok(telegram), Ok(discord) ->
      Ok(perguntas.Respostas(..r, telegram: telegram, discord: discord))
    _, _, _ -> Error(erros)
  }
}
