//// Access codes (PRD-W, W-06, W10). Whoever sends a good code to the bot,
//// in private, gets the code's role. The first admin's code is made by
//// the installer on the host (`primeiro_admin`), and only while the
//// instance has no admin; later codes come from an admin's
//// `/acesso codigo`.
////
//// A code is good for 30 minutes and one use. Only its SHA-256 is kept,
//// in `<data_dir>/codigos.json`; the access actor redeems codes one at a
//// time, so two people can never both use the same code.

import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import supernova/core/access/pure
import supernova/core/access/types.{type AccessConfig, type Role, Admin, Member}

pub const validade_ms = 1_800_000

const alfabeto = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

type Entrada {
  Entrada(hash: String, papel: Role, expira_ms: Int)
}

@external(erlang, "supernova_codigo_ffi", "random_code")
fn random_code() -> String

@external(erlang, "supernova_codigo_ffi", "sha256_hex")
fn sha256_hex(value: String) -> String

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)

@external(erlang, "supernova_file_system_ffi", "write_file")
fn write_file(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_access_ffi", "rename")
fn rename(from: String, to: String) -> Result(Nil, String)

fn caminho(data_dir: String) -> String {
  data_dir <> "/codigos.json"
}

fn normaliza(texto: String) -> String {
  texto |> string.trim |> string.uppercase
}

/// SN-XXXX-XXXX, in any case, with spaces around: what a person pastes.
pub fn parece_codigo(texto: String) -> Bool {
  case string.split(normaliza(texto), "-") {
    ["SN", a, b] -> bloco(a) && bloco(b)
    _ -> False
  }
}

fn bloco(texto: String) -> Bool {
  string.length(texto) == 4
  && list.all(string.to_graphemes(texto), string.contains(alfabeto, _))
}

/// A new code for this role, good for 30 minutes from `agora`.
pub fn emitir(
  data_dir: String,
  papel: Role,
  agora: Int,
) -> Result(String, String) {
  let bruto = random_code()
  let codigo =
    "SN-" <> string.slice(bruto, 0, 4) <> "-" <> string.slice(bruto, 4, 4)
  let entrada =
    Entrada(
      hash: sha256_hex(codigo),
      papel: papel,
      expira_ms: agora + validade_ms,
    )
  let validas = ler(data_dir) |> list.filter(fn(e) { e.expira_ms > agora })
  use _ <- result.try(gravar(data_dir, [entrada, ..validas]))
  Ok(codigo)
}

/// The role of a good code, which is used up. Error for anything else: a
/// wrong code, an expired one, one already used.
pub fn resgatar(
  data_dir: String,
  texto: String,
  agora: Int,
) -> Result(Role, Nil) {
  case parece_codigo(texto) {
    False -> Error(Nil)
    True -> {
      let hash = sha256_hex(normaliza(texto))
      let validas = ler(data_dir) |> list.filter(fn(e) { e.expira_ms > agora })
      case list.partition(validas, fn(e) { e.hash == hash }) {
        #([entrada, ..], resto) ->
          case gravar(data_dir, resto) {
            Ok(Nil) -> Ok(entrada.papel)
            // Not written means not used up: refuse rather than let the
            // code work twice.
            Error(_) -> Error(Nil)
          }
        #([], _) -> Error(Nil)
      }
    }
  }
}

/// The first admin's code, made by the installer on the host. Refused
/// once the instance has an admin, from the YAML or from /acesso.
pub fn primeiro_admin(
  config: AccessConfig,
  data_dir: String,
  agora: Int,
) -> Result(String, String) {
  let efetiva = case read_file(data_dir <> "/access.json") {
    Ok(texto) ->
      case pure.decode_state(config, texto) {
        Ok(persistido) -> Ok(pure.apply_persisted(config, persistido))
        Error(Nil) -> Error("access.json ilegível")
      }
    Error(_) -> Ok(config)
  }
  use efetiva <- result.try(efetiva)
  case efetiva.admins {
    [] -> emitir(data_dir, Admin, agora)
    _ ->
      Error(
        "esta instância já tem admin; novos códigos, só por /acesso codigo, de um admin",
      )
  }
}

fn ler(data_dir: String) -> List(Entrada) {
  let entrada = {
    use hash <- decode.field("hash", decode.string)
    use papel <- decode.field("papel", decode.string)
    use expira_ms <- decode.field("expira_ms", decode.int)
    decode.success(Entrada(
      hash,
      case papel {
        "admin" -> Admin
        _ -> Member
      },
      expira_ms,
    ))
  }
  read_file(caminho(data_dir))
  |> result.replace_error(Nil)
  |> result.try(fn(texto) {
    json.parse(texto, decode.at(["codigos"], decode.list(entrada)))
    |> result.replace_error(Nil)
  })
  |> result.unwrap([])
}

/// Written whole to a temporary file, then renamed over the old one.
fn gravar(data_dir: String, entradas: List(Entrada)) -> Result(Nil, String) {
  let texto =
    json.object([
      #(
        "codigos",
        json.array(entradas, fn(e) {
          json.object([
            #("hash", json.string(e.hash)),
            #(
              "papel",
              json.string(case e.papel {
                Admin -> "admin"
                Member -> "membro"
              }),
            ),
            #("expira_ms", json.int(e.expira_ms)),
          ])
        }),
      ),
    ])
    |> json.to_string
  use _ <- result.try(ensure_dir(data_dir))
  let temporario = caminho(data_dir) <> ".tmp"
  use _ <- result.try(write_file(temporario, texto))
  rename(temporario, caminho(data_dir))
}
