//// What the installer's answers become (PRD-W, W-05): supernova.yaml,
//// with no key in it, and .env, with the keys and the secrets the
//// services share, read only by its owner (mode 600, written by
//// instalacao_main). The instance is born a closed group with no admin
//// (W9): the first admin comes in with the pairing code (W10).

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import supernova/instalacao/perguntas.{
  type Maquina, type Respostas, MemoriaGemini, MemoriaPerplexity, SemMemoria,
  TelaFixa, TelaTemporaria,
}

/// The secrets the services share, drawn fresh at installation.
pub type Segredos {
  Segredos(
    computador: String,
    computador_interno: String,
    saida: String,
    saida_credencial: String,
    cofre: String,
    searxng: String,
    whatsapp_senha: String,
    whatsapp_webhook: String,
  )
}

@external(erlang, "supernova_instalacao_ffi", "random_hex")
fn random_hex(bytes: Int) -> String

pub fn segredos_novos() -> Segredos {
  Segredos(
    computador: random_hex(24),
    computador_interno: random_hex(24),
    saida: random_hex(24),
    saida_credencial: random_hex(24),
    cofre: random_hex(32),
    searxng: random_hex(32),
    whatsapp_senha: random_hex(24),
    whatsapp_webhook: random_hex(32),
  )
}

/// supernova.yaml. Keys come from .env (the instance reads
/// SUPERNOVA_PROVIDER_<NOME>_API_KEY and the channels' tokens from the
/// environment); the rest follows supernova.yaml.example.
pub fn yaml(r: Respostas) -> String {
  let ligado = fn(valor) {
    case valor {
      True -> "true"
      False -> "false"
    }
  }
  let memoria = case r.memoria {
    SemMemoria -> "  recall:\n    enabled: false\n"
    MemoriaPerplexity(_) ->
      "  recall:\n    enabled: true\n    provider: perplexity\n"
    MemoriaGemini -> "  recall:\n    enabled: true\n    provider: gemini\n"
  }
  string.concat([
    "# Gerado pelo instalador (PRD-W). As chaves ficam no .env.\n",
    "# Para mudar algo, edite e reinicie: docker compose up -d\n",
    "app_name: \"supernova\"\n",
    "environment: production\n",
    "log_level: info\n",
    "\n",
    "providers:\n",
    "  ",
    r.provedor,
    ":\n",
    "    api_key: \"${",
    chave_do_provedor(r.provedor),
    "}\"\n",
    "    model: \"",
    r.modelo,
    "\"\n",
    "\n",
    "telegram:\n",
    "  token: \"${SUPERNOVA_TELEGRAM_TOKEN}\"\n",
    "  enabled: ",
    ligado(option.is_some(r.telegram)),
    "\n",
    "discord:\n",
    "  token: \"${SUPERNOVA_DISCORD_TOKEN}\"\n",
    "  enabled: ",
    ligado(option.is_some(r.discord)),
    "\n",
    "whatsapp:\n",
    "  enabled: ",
    ligado(r.whatsapp),
    "\n",
    "  bridge_url: \"http://gowa:3000\"\n",
    "  allow_groups: false\n",
    "\n",
    "channels:\n",
    "  internal_hosts: [gowa]\n",
    "  webhook:\n",
    "    bind: 0.0.0.0\n",
    "    port: 8790\n",
    "\n",
    "# Grupo fechado (W9). O primeiro admin entra com o código de pareamento\n",
    "# mostrado pelo instalador; os outros, por /acesso.\n",
    "access:\n",
    "  mode: allowlist\n",
    "  admins: []\n",
    "  members: []\n",
    "  denied_reply: \"Esta instância é privada.\"\n",
    "  allowed_chats: []\n",
    "\n",
    "budget:\n",
    "  member:\n",
    "    tokens_per_hour: 200000\n",
    "    tool_calls_per_hour: 60\n",
    "  admin:\n",
    "    tokens_per_hour: -1\n",
    "    tool_calls_per_hour: -1\n",
    "\n",
    "capabilities:\n",
    "  member:\n",
    "    allowed: [\"web\", \"web_fetch\", \"file_system\", \"canvas\", \"github\", \"agenda\", \"buscar_conversa\", \"lembrar\", \"tarefa\", \"sonda\", \"permissoes\", \"computador\", \"proativa\"]\n",
    "    denied: [\"safe_shell\"]\n",
    "  admin:\n",
    "    allowed: [\"*\"]\n",
    "    denied: []\n",
    "\n",
    "rate_limit:\n",
    "  member:\n",
    "    messages_per_minute: 10\n",
    "  admin:\n",
    "    messages_per_minute: -1\n",
    "\n",
    "instance_budget:\n",
    "  daily_usd: 5.0\n",
    "  timezone: \"America/Sao_Paulo\"\n",
    "  reserve_output_tokens: 1000\n",
    "\n",
    "conversation:\n",
    "  history_limit: 100\n",
    memoria,
    "\n",
    "data_dir: \"/data\"\n",
  ])
}

fn chave_do_provedor(provedor: String) -> String {
  "SUPERNOVA_PROVIDER_" <> string.uppercase(provedor) <> "_API_KEY"
}

/// .env: one KEY='value' per line. A value with a quote or a line break
/// would break the file, so it is refused (no key or token has one).
pub fn env(
  r: Respostas,
  maquina: Maquina,
  s: Segredos,
) -> Result(String, String) {
  let computador = maquina.computador
  let perfis =
    [
      case computador {
        True -> Some("computador")
        False -> None
      },
      case computador, r.tela {
        True, TelaTemporaria -> Some("tela-temporaria")
        True, TelaFixa(_, _) -> Some("tela-fixa")
        _, _ -> None
      },
      case r.whatsapp {
        True -> Some("whatsapp")
        False -> None
      },
    ]
    |> option.values
    |> string.join(",")
  let pares =
    list.flatten([
      [#("COMPOSE_PROFILES", perfis), #(chave_do_provedor(r.provedor), r.chave)],
      opcional("SUPERNOVA_GEMINI_API_KEY", r.gemini),
      case r.memoria {
        MemoriaPerplexity(chave) -> [#("SUPERNOVA_PERPLEXITY_API_KEY", chave)]
        _ -> []
      },
      opcional(
        "SUPERNOVA_TELEGRAM_TOKEN",
        option.map(r.telegram, fn(t) { t.0 }),
      ),
      opcional("SUPERNOVA_DISCORD_TOKEN", option.map(r.discord, fn(d) { d.0 })),
      case r.whatsapp {
        True -> [
          #("SUPERNOVA_WHATSAPP_ENABLED", "true"),
          #("SUPERNOVA_WHATSAPP_BASIC_AUTH", "supernova:" <> s.whatsapp_senha),
          #("SUPERNOVA_WHATSAPP_WEBHOOK_SECRET", s.whatsapp_webhook),
        ]
        False -> []
      },
      #("SUPERNOVA_COFRE_KEY", s.cofre) |> list.wrap,
      case computador {
        False -> []
        True -> [
          #("SUPERNOVA_COMPUTADOR_VAGAS", int.to_string(maquina.vagas)),
          #("SUPERNOVA_COMPUTER_URL", "http://despachante:7071"),
          #("SUPERNOVA_COMPUTER_TOKEN", s.computador),
          #("SUPERNOVA_COMPUTADOR_TOKEN_INTERNO", s.computador_interno),
          #("SUPERNOVA_SAIDA_TOKEN", s.saida),
          #("SUPERNOVA_SAIDA_CREDENCIAL", s.saida_credencial),
          #("SUPERNOVA_SEARXNG_SECRET", s.searxng),
        ]
      },
      case computador, r.tela {
        True, TelaTemporaria -> [
          #(
            "SUPERNOVA_TELA_TEMPORARIA",
            "http://cloudflared-temporario:2000/quicktunnel",
          ),
        ]
        True, TelaFixa(token, endereco) -> [
          #("SUPERNOVA_TELA_TOKEN", token),
          #("SUPERNOVA_TELA_URL", endereco),
        ]
        _, _ -> []
      },
    ])
  use linhas <- result.try(list.try_map(pares, linha))
  Ok(
    string.join(
      [
        "# Gerado pelo instalador (PRD-W). Só o dono lê este arquivo (modo 600).",
        "# Guarde uma cópia em lugar seguro: sem SUPERNOVA_COFRE_KEY, as senhas",
        "# guardadas pelas pessoas se perdem.",
        ..linhas
      ],
      "\n",
    )
    <> "\n",
  )
}

fn opcional(
  nome: String,
  valor: option.Option(String),
) -> List(#(String, String)) {
  case valor {
    Some(v) -> [#(nome, v)]
    None -> []
  }
}

fn linha(par: #(String, String)) -> Result(String, String) {
  let #(nome, valor) = par
  case
    string.contains(valor, "'")
    || string.contains(valor, "\n")
    || string.contains(valor, "\r")
  {
    True -> Error("o valor de " <> nome <> " tem aspas ou quebra de linha")
    False -> Ok(nome <> "='" <> valor <> "'")
  }
}
