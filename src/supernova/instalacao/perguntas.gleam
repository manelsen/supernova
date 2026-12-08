//// The installer's questions (PRD-W, W-04). They run inside the published
//// image (`docker compose run --rm supernova ...`), after instalar.sh has
//// prepared the host, so the host needs no Gleam.
////
//// Written for a screen reader (W2): plain text, one question per line,
//// every question ends saying its default and how to answer; no drawn
//// boxes, no arrow menus, no colours. In Portuguese (W13). Each key is
//// checked with one minimal real call before it is kept (W11).

import gleam/bit_array
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/instalacao/conferencia.{type Falha}

/// How the wizard talks: one line out, one answer in. `pergunte` gives
/// Error at the end of the input.
pub type Io {
  Io(diga: fn(String) -> Nil, pergunte: fn(String) -> Result(String, Nil))
}

/// How the keys are checked. `conferir` uses the real services.
pub type Conferir {
  Conferir(
    modelo: fn(String, String, String) -> Result(Nil, Falha),
    gemini: fn(String) -> Result(Nil, Falha),
    perplexity: fn(String) -> Result(Nil, Falha),
    telegram: fn(String) -> Result(String, Falha),
    discord: fn(String) -> Result(String, Falha),
  )
}

pub fn conferir(bases: conferencia.Bases) -> Conferir {
  Conferir(
    modelo: fn(provedor, chave, modelo) {
      conferencia.modelo(bases, provedor, chave, modelo)
    },
    gemini: fn(chave) { conferencia.gemini(bases, chave) },
    perplexity: fn(chave) { conferencia.perplexity(bases, chave) },
    telegram: fn(token) { conferencia.telegram(bases, token) },
    discord: fn(token) { conferencia.discord(bases, token) },
  )
}

/// What instalar.sh found on the host: whether the agents' computer can be
/// on, with how many places, and why not.
pub type Maquina {
  Maquina(computador: Bool, vagas: Int, motivo: String)
}

pub type Memoria {
  SemMemoria
  MemoriaPerplexity(chave: String)
  /// With the Gemini key in `Respostas.gemini`.
  MemoriaGemini
}

pub type Tela {
  /// The computer is off: no screen to show.
  SemTela
  /// Cloudflare's free temporary tunnel; the address changes at each start.
  TelaTemporaria
  /// A tunnel of the person's own Cloudflare account, with its address.
  TelaFixa(token: String, endereco: String)
}

pub type Respostas {
  Respostas(
    provedor: String,
    modelo: String,
    chave: String,
    /// Token and the bot's @name.
    telegram: Option(#(String, String)),
    /// Token and the bot's name.
    discord: Option(#(String, String)),
    whatsapp: Bool,
    /// A Gemini key for reading media (and memory, with MemoriaGemini).
    gemini: Option(String),
    memoria: Memoria,
    tela: Tela,
  )
}

pub type Erro {
  /// The input ended before the last answer.
  Cancelado
}

type Provedor {
  Provedor(nome: String, rotulo: String, modelo: String)
}

/// The defaults follow supernova.yaml.example.
const provedores = [
  Provedor("gemini", "Gemini, do Google", "gemini-3.8-flash"),
  Provedor(
    "mistral",
    "Mistral, que também serve o DeepSeek",
    "deepseek-v4-1-flash-1017",
  ),
  Provedor("openai", "OpenAI", "gpt-5.4-2026-03-05"),
  Provedor("anthropic", "Anthropic, o Claude", "claude-sonnet-4-20260217"),
]

/// The default model of a provider this installer offers.
pub fn modelo_padrao(provedor: String) -> Result(String, Nil) {
  list.find(provedores, fn(p) { p.nome == provedor })
  |> result.map(fn(p) { p.modelo })
}

/// Ask everything, in order.
pub fn perguntar(
  io: Io,
  conferir: Conferir,
  maquina: Maquina,
) -> Result(Respostas, Erro) {
  io.diga(
    "Agora, as perguntas. Cada uma diz o padrão: aperte Enter para ficar com ele.",
  )
  use #(provedor, modelo, chave) <- result.try(pergunta_modelo(io, conferir))
  use #(telegram, discord, whatsapp) <- result.try(canais(io, conferir))
  let gemini = case provedor.nome {
    "gemini" -> Some(chave)
    _ -> None
  }
  use #(memoria, gemini) <- result.try(memoria(io, conferir, gemini))
  use gemini <- result.try(midia(io, conferir, gemini))
  use tela <- result.try(case maquina.computador {
    True -> tela(io)
    False -> Ok(SemTela)
  })
  Ok(Respostas(
    provedor: provedor.nome,
    modelo: modelo,
    chave: chave,
    telegram: telegram,
    discord: discord,
    whatsapp: whatsapp,
    gemini: gemini,
    memoria: memoria,
    tela: tela,
  ))
}

// --- The agents' model ------------------------------------------------------

fn pergunta_modelo(
  io: Io,
  conferir: Conferir,
) -> Result(#(Provedor, String, String), Erro) {
  io.diga("")
  io.diga("O modelo das agentes.")
  use provedor <- result.try(escolha(
    io,
    "Qual provedor de modelo as agentes vão usar?",
    list.map(provedores, fn(p) { p.rotulo }),
    1,
  ))
  let assert Ok(provedor) = list.drop(provedores, provedor - 1) |> list.first
  use modelo <- result.try(texto(
    io,
    "Qual modelo? Aperte Enter para o padrão.",
    Some(provedor.modelo),
  ))
  chave_do_modelo(io, conferir, provedor, modelo)
}

fn chave_do_modelo(
  io: Io,
  conferir: Conferir,
  provedor: Provedor,
  modelo: String,
) -> Result(#(Provedor, String, String), Erro) {
  use chave <- result.try(segredo(
    io,
    "Cole a chave da API do "
      <> primeira_palavra(provedor.rotulo)
      <> " e aperte Enter.",
  ))
  confere_modelo(io, conferir, provedor, modelo, chave)
}

fn confere_modelo(
  io: Io,
  conferir: Conferir,
  provedor: Provedor,
  modelo: String,
  chave: String,
) -> Result(#(Provedor, String, String), Erro) {
  io.diga(
    "Conferindo a chave com o " <> primeira_palavra(provedor.rotulo) <> ".",
  )
  case conferir.modelo(provedor.nome, chave, modelo) {
    Ok(Nil) -> {
      io.diga("Certo: a chave funciona, e o modelo " <> modelo <> " existe.")
      Ok(#(provedor, modelo, chave))
    }
    Error(conferencia.ModeloInexistente(_) as falha) -> {
      io.diga("Este modelo não funcionou: " <> conferencia.motivo(falha) <> ".")
      use modelo <- result.try(texto(
        io,
        "Qual modelo? Aperte Enter para o padrão.",
        Some(provedor.modelo),
      ))
      confere_modelo(io, conferir, provedor, modelo, chave)
    }
    Error(falha) -> {
      io.diga("Esta chave não funcionou: " <> conferencia.motivo(falha) <> ".")
      chave_do_modelo(io, conferir, provedor, modelo)
    }
  }
}

fn primeira_palavra(rotulo: String) -> String {
  case string.split_once(rotulo, ",") {
    Ok(#(nome, _)) -> nome
    Error(Nil) -> rotulo
  }
}

// --- Channels (W7) ----------------------------------------------------------

fn canais(
  io: Io,
  conferir: Conferir,
) -> Result(#(Option(#(String, String)), Option(#(String, String)), Bool), Erro) {
  io.diga("")
  io.diga("Os canais onde as pessoas conversam com as agentes.")
  use telegram <- result.try(telegram(io, conferir))
  use discord <- result.try(discord(io, conferir))
  use whatsapp <- result.try(sim_ou_nao(io, "Ligar o WhatsApp?", False))
  case whatsapp {
    True -> {
      io.diga(
        "O WhatsApp precisa de um número só para a agente, num chip próprio.",
      )
      io.diga("O pareamento do número é feito depois da primeira subida,")
      io.diga("pelo guia docs/operations/WHATSAPP.md.")
    }
    False -> Nil
  }
  case telegram, discord, whatsapp {
    None, None, False -> {
      io.diga(
        "Escolha pelo menos um canal: sem canal, ninguém fala com as agentes.",
      )
      canais(io, conferir)
    }
    _, _, _ -> Ok(#(telegram, discord, whatsapp))
  }
}

fn telegram(
  io: Io,
  conferir: Conferir,
) -> Result(Option(#(String, String)), Erro) {
  use liga <- result.try(sim_ou_nao(io, "Ligar o Telegram?", True))
  case liga {
    False -> Ok(None)
    True -> {
      io.diga("Como criar o bot do Telegram:")
      io.diga("1. No Telegram, abra uma conversa com @BotFather.")
      io.diga("2. Mande /newbot e responda o nome e o usuário do bot.")
      io.diga("   O usuário termina em bot, por exemplo belle_bot.")
      io.diga(
        "3. O BotFather responde com um token, parecido com 123456:ABC-DEF.",
      )
      token(
        io,
        "Cole o token do bot do Telegram e aperte Enter.",
        conferir.telegram,
      )
      |> result.map(Some)
    }
  }
}

fn discord(
  io: Io,
  conferir: Conferir,
) -> Result(Option(#(String, String)), Erro) {
  use liga <- result.try(sim_ou_nao(io, "Ligar o Discord?", False))
  case liga {
    False -> Ok(None)
    True -> {
      io.diga("Como criar o bot do Discord:")
      io.diga("1. Abra https://discord.com/developers/applications")
      io.diga("   e crie uma aplicação, em New Application.")
      io.diga("2. Em Bot, aperte Reset Token e copie o token.")
      io.diga("3. Na mesma página, ligue Message Content Intent.")
      io.diga(
        "O convite do bot para o servidor está em docs/operations/DISCORD.md.",
      )
      token(
        io,
        "Cole o token do bot do Discord e aperte Enter.",
        conferir.discord,
      )
      |> result.map(Some)
    }
  }
}

fn token(
  io: Io,
  pergunta: String,
  confere: fn(String) -> Result(String, Falha),
) -> Result(#(String, String), Erro) {
  use valor <- result.try(segredo(io, pergunta))
  io.diga("Conferindo o token.")
  case confere(valor) {
    Ok(nome) -> {
      io.diga("Certo: o bot " <> nome <> " respondeu.")
      Ok(#(valor, nome))
    }
    Error(falha) -> {
      io.diga("Este token não funcionou: " <> conferencia.motivo(falha) <> ".")
      token(io, pergunta, confere)
    }
  }
}

// --- Memory and media -------------------------------------------------------

fn memoria(
  io: Io,
  conferir: Conferir,
  gemini: Option(String),
) -> Result(#(Memoria, Option(String)), Erro) {
  io.diga("")
  io.diga("A memória deixa as agentes lembrarem de conversas antigas.")
  io.diga("Para isso, trechos das conversas vão ao provedor da memória.")
  use opcao <- result.try(escolha(
    io,
    "Ligar a memória?",
    ["não ligar", "ligar, com a Perplexity", "ligar, com o Gemini"],
    1,
  ))
  case opcao, gemini {
    2, _ -> {
      use chave <- result.try(chave_conferida(
        io,
        "Cole a chave da API da Perplexity e aperte Enter.",
        conferir.perplexity,
      ))
      Ok(#(MemoriaPerplexity(chave), gemini))
    }
    3, Some(chave) -> {
      use mesma <- result.try(sim_ou_nao(
        io,
        "Usar a mesma chave do Gemini das agentes?",
        True,
      ))
      case mesma {
        True -> Ok(#(MemoriaGemini, Some(chave)))
        False -> memoria_gemini_nova(io, conferir)
      }
    }
    3, None -> memoria_gemini_nova(io, conferir)
    _, _ -> Ok(#(SemMemoria, gemini))
  }
}

fn memoria_gemini_nova(
  io: Io,
  conferir: Conferir,
) -> Result(#(Memoria, Option(String)), Erro) {
  use chave <- result.try(chave_conferida(
    io,
    "Cole a chave da API do Gemini e aperte Enter.",
    conferir.gemini,
  ))
  Ok(#(MemoriaGemini, Some(chave)))
}

/// Reading audio, video and documents needs a Gemini key. Asked only when
/// none was given yet (W12: ask only what needs a key).
fn midia(
  io: Io,
  conferir: Conferir,
  gemini: Option(String),
) -> Result(Option(String), Erro) {
  case gemini {
    Some(_) -> Ok(gemini)
    None -> {
      io.diga("")
      io.diga("Ler áudios, vídeos e documentos que as pessoas mandam")
      io.diga("precisa de uma chave do Gemini.")
      opcional_conferida(
        io,
        "Cole uma chave do Gemini, ou só aperte Enter para deixar desligado.",
        conferir.gemini,
      )
    }
  }
}

// --- The screen's tunnel (section 3.1) --------------------------------------

fn tela(io: Io) -> Result(Tela, Erro) {
  io.diga("")
  io.diga(
    "A tela do computador deixa a pessoa ver o navegador da agente e ajudar.",
  )
  io.diga("Ela abre por um link, que precisa de um endereço na internet.")
  io.diga("Com um túnel do Cloudflare num domínio seu, o endereço é fixo.")
  io.diga("Sem ele, a tela usa um túnel temporário gratuito,")
  io.diga("com um endereço que muda a cada reinício.")
  tela_token(io)
}

fn tela_token(io: Io) -> Result(Tela, Erro) {
  io.diga("Se tiver o token de um túnel do Cloudflare, cole e aperte Enter.")
  use resposta <- result.try(responde(
    io,
    "Token do túnel, ou só Enter para o túnel temporário. Padrão: temporário.",
  ))
  case resposta {
    "" -> Ok(TelaTemporaria)
    token ->
      case token_de_tunel(token) {
        True -> tela_endereco(io, token)
        False -> {
          io.diga("Isto não parece um token de túnel do Cloudflare.")
          io.diga(
            "Ele fica no painel do Cloudflare, em Zero Trust, Networks, Tunnels.",
          )
          tela_token(io)
        }
      }
  }
}

fn tela_endereco(io: Io, token: String) -> Result(Tela, Erro) {
  use endereco <- result.try(responde(
    io,
    "Qual o endereço da tela, por exemplo https://tela.exemplo.org? Sem padrão.",
  ))
  case string.starts_with(endereco, "https://") && string.length(endereco) > 8 {
    True -> Ok(TelaFixa(token, endereco))
    False -> {
      io.diga(
        "O endereço começa com https://, por exemplo https://tela.exemplo.org.",
      )
      tela_endereco(io, token)
    }
  }
}

/// A Cloudflare tunnel token is base64 of a JSON object with the account
/// (a), the tunnel (t) and the secret (s). Checked here, without a call:
/// the token is not an API key, and cloudflared refuses a wrong one.
pub fn token_de_tunel(token: String) -> Bool {
  let campos = {
    use a <- decode.field("a", decode.string)
    use t <- decode.field("t", decode.string)
    use s <- decode.field("s", decode.string)
    decode.success(a != "" && t != "" && s != "")
  }
  bit_array.base64_decode(token)
  |> result.try(bit_array.to_string)
  |> result.try(fn(texto) {
    json.parse(texto, campos) |> result.replace_error(Nil)
  })
  |> result.unwrap(False)
}

// --- The summary (W12, W14) -------------------------------------------------

/// What will be on, and why something is off.
pub fn resumo(r: Respostas, maquina: Maquina) -> List(String) {
  let assert Ok(provedor) =
    list.find(provedores, fn(p) { p.nome == r.provedor })
  let canais =
    [
      option.map(r.telegram, fn(t) { com_nome("Telegram", t.1) }),
      option.map(r.discord, fn(d) { com_nome("Discord", d.1) }),
      case r.whatsapp {
        True -> Some("WhatsApp (pareamento depois da subida)")
        False -> None
      },
    ]
    |> option.values
    |> string.join(", ")
  let computador = case maquina.computador {
    True -> {
      let vagas = case maquina.vagas {
        1 -> "1 vaga"
        n -> int.to_string(n) <> " vagas"
      }
      [
        "Computador das agentes: ligado, com " <> vagas <> ".",
        ..case maquina.vagas < 4 {
          True -> [
            "  Cada vaga é um computador ligado ao mesmo tempo.",
            "  Com 8 GB de memória seriam 4.",
          ]
          False -> []
        }
      ]
      |> list.append([
        "Sondas, as pesquisas e tarefas demoradas: ligadas.",
        "A busca na web das sondas fica desligada até configurar SUPERNOVA_TAVILY_API_KEY no .env.",
      ])
    }
    False -> [
      "Computador das agentes: desligado, porque " <> maquina.motivo <> ".",
      "Sondas, as pesquisas e tarefas demoradas: desligadas, porque precisam do computador.",
    ]
  }
  let memoria = case r.memoria {
    SemMemoria -> "Memória de conversas antigas: desligada."
    MemoriaPerplexity(_) ->
      "Memória de conversas antigas: ligada, com a Perplexity."
    MemoriaGemini -> "Memória de conversas antigas: ligada, com o Gemini."
  }
  let midia = case r.gemini {
    Some(_) -> "Leitura de áudio, vídeo e documentos: ligada, com o Gemini."
    None ->
      "Leitura de áudio, vídeo e documentos: desligada, sem chave do Gemini."
  }
  let tela = case r.tela {
    SemTela -> []
    TelaTemporaria -> [
      "Tela do computador: túnel temporário; o endereço muda a cada reinício.",
    ]
    TelaFixa(_, endereco) -> [
      "Tela do computador: endereço fixo, " <> endereco <> ".",
    ]
  }
  list.flatten([
    [
      "Resumo do que vai ligar:",
      "Agentes: "
        <> primeira_palavra(provedor.rotulo)
        <> ", modelo "
        <> r.modelo
        <> ".",
      "Canais: " <> canais <> ".",
    ],
    computador,
    tela,
    [memoria, midia],
    [
      "Acesso: grupo fechado. Só conversa quem um admin liberar.",
      "  O primeiro admin entra com o código de acesso, mostrado depois da subida.",
    ],
  ])
}

/// The bot's name, when the check gave one.
fn com_nome(canal: String, nome: String) -> String {
  case nome {
    "" -> canal
    _ -> canal <> " (" <> nome <> ")"
  }
}

// --- Asking -----------------------------------------------------------------

fn responde(io: Io, pergunta: String) -> Result(String, Erro) {
  io.pergunte(pergunta)
  |> result.map(string.trim)
  |> result.replace_error(Cancelado)
}

fn texto(
  io: Io,
  pergunta: String,
  padrao: Option(String),
) -> Result(String, Erro) {
  let sufixo = case padrao {
    Some(valor) -> " Padrão: " <> valor <> "."
    None -> " Sem padrão."
  }
  use resposta <- result.try(responde(io, pergunta <> sufixo))
  case resposta, padrao {
    "", Some(valor) -> Ok(valor)
    "", None -> texto(io, pergunta, padrao)
    resposta, _ -> Ok(resposta)
  }
}

fn segredo(io: Io, pergunta: String) -> Result(String, Erro) {
  use resposta <- result.try(responde(io, pergunta <> " Sem padrão."))
  case resposta {
    "" -> {
      io.diga("Esta resposta é necessária.")
      segredo(io, pergunta)
    }
    _ -> Ok(resposta)
  }
}

fn chave_conferida(
  io: Io,
  pergunta: String,
  confere: fn(String) -> Result(Nil, Falha),
) -> Result(String, Erro) {
  use chave <- result.try(segredo(io, pergunta))
  io.diga("Conferindo a chave.")
  case confere(chave) {
    Ok(Nil) -> {
      io.diga("Certo: a chave funciona.")
      Ok(chave)
    }
    Error(falha) -> {
      io.diga("Esta chave não funcionou: " <> conferencia.motivo(falha) <> ".")
      chave_conferida(io, pergunta, confere)
    }
  }
}

fn opcional_conferida(
  io: Io,
  pergunta: String,
  confere: fn(String) -> Result(Nil, Falha),
) -> Result(Option(String), Erro) {
  use resposta <- result.try(responde(io, pergunta <> " Padrão: desligado."))
  case resposta {
    "" -> Ok(None)
    chave -> {
      io.diga("Conferindo a chave.")
      case confere(chave) {
        Ok(Nil) -> {
          io.diga("Certo: a chave funciona.")
          Ok(Some(chave))
        }
        Error(falha) -> {
          io.diga(
            "Esta chave não funcionou: " <> conferencia.motivo(falha) <> ".",
          )
          opcional_conferida(io, pergunta, confere)
        }
      }
    }
  }
}

/// A yes or no question; Enter gives the default.
pub fn sim_ou_nao(
  io: Io,
  pergunta: String,
  padrao: Bool,
) -> Result(Bool, Erro) {
  let padrao_texto = case padrao {
    True -> "s"
    False -> "n"
  }
  use resposta <- result.try(responde(
    io,
    pergunta
      <> " Responda s para sim ou n para não. Padrão: "
      <> padrao_texto
      <> ".",
  ))
  case string.lowercase(resposta) {
    "" -> Ok(padrao)
    "s" | "sim" -> Ok(True)
    "n" | "não" | "nao" -> Ok(False)
    _ -> {
      io.diga("Não entendi. Responda s ou n.")
      sim_ou_nao(io, pergunta, padrao)
    }
  }
}

/// Options one per line, numbered; the answer is the number.
fn escolha(
  io: Io,
  pergunta: String,
  opcoes: List(String),
  padrao: Int,
) -> Result(Int, Erro) {
  io.diga(pergunta)
  list.index_map(opcoes, fn(opcao, i) {
    io.diga(int.to_string(i + 1) <> ": " <> opcao <> ".")
  })
  let total = list.length(opcoes)
  use resposta <- result.try(responde(
    io,
    "Responda com o número, de 1 a "
      <> int.to_string(total)
      <> ". Padrão: "
      <> int.to_string(padrao)
      <> ".",
  ))
  case resposta, int.parse(resposta) {
    "", _ -> Ok(padrao)
    _, Ok(n) if n >= 1 && n <= total -> Ok(n)
    _, _ -> {
      io.diga(
        "Não entendi. Responda com um número de 1 a "
        <> int.to_string(total)
        <> ".",
      )
      escolha(io, pergunta, opcoes, padrao)
    }
  }
}
