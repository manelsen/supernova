//// The note of the Fênix (PRD Fênix, E2-02; RFC Fênix, section 5).
////
//// A fall that takes the `main` leaves its reason in
//// `<data_dir>/fenix/ultima.json` before the VM ends. The next boot that
//// finds the file tells each admin in one short message and moves the file
//// to `fenix/arquivo/`. If no message goes out, the file stays and the
//// next boot tries again.

import gleam/dynamic/decode
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import supernova/casca/fenix.{type Parada, type Queda, Saida, Sigterm, Timeout}

/// What fell, as it is kept and told.
pub type Recado {
  Recado(
    /// When the `main` heard the fall, in milliseconds since the epoch.
    quando: Int,
    /// The child that fell past its group's limit.
    filho: String,
    /// How many times it fell, among the falls kept.
    quedas: Int,
    /// Its last reasons, oldest first, already without credentials.
    motivos: List(String),
  )
}

/// How many reasons a note keeps.
const motivos_guardados = 3

const sem_filho = "um processo ligado ao principal"

/// The note of a fall, from the reports kept. The child named is the one
/// whose group gave up first; without a group that gave up, the last child
/// that fell; without any report, the exit `main` received speaks alone.
pub fn de_quedas(
  agora: Int,
  motivo_da_saida: String,
  quedas: List(Queda),
) -> Recado {
  let desistiu = list.find(quedas, fn(queda) { queda.contexto == "shutdown" })
  let caidas =
    list.filter(quedas, fn(queda) { queda.contexto == "child_terminated" })
  let culpado = case desistiu {
    Ok(queda) -> Some(#(queda.supervisor, queda.filho))
    Error(Nil) ->
      case list.last(caidas) {
        Ok(queda) -> Some(#(queda.supervisor, queda.filho))
        Error(Nil) -> None
      }
  }
  case culpado {
    None ->
      Recado(quando: agora, filho: sem_filho, quedas: 1, motivos: [
        motivo_da_saida,
      ])
    Some(#(supervisor, filho)) -> {
      let dele =
        list.filter(caidas, fn(queda) {
          queda.supervisor == supervisor && queda.filho == filho
        })
      let motivos = list.map(dele, fn(queda) { queda.motivo })
      Recado(
        quando: agora,
        filho: filho,
        quedas: int.max(1, list.length(dele)),
        motivos: case ultimos(motivos, motivos_guardados) {
          [] -> [motivo_da_saida]
          alguns -> alguns
        },
      )
    }
  }
}

fn ultimos(itens: List(a), quantos: Int) -> List(a) {
  list.drop(itens, int.max(0, list.length(itens) - quantos))
}

pub fn codificar(recado: Recado) -> String {
  json.object([
    #("quando", json.int(recado.quando)),
    #("filho", json.string(recado.filho)),
    #("quedas", json.int(recado.quedas)),
    #("motivos", json.array(recado.motivos, json.string)),
  ])
  |> json.to_string
}

pub fn decodificar(texto: String) -> Result(Recado, Nil) {
  let decoder = {
    use quando <- decode.field("quando", decode.int)
    use filho <- decode.field("filho", decode.string)
    use quedas <- decode.field("quedas", decode.int)
    use motivos <- decode.field("motivos", decode.list(decode.string))
    decode.success(Recado(quando:, filho:, quedas:, motivos:))
  }
  case json.parse(texto, decoder) {
    Ok(recado) -> Ok(recado)
    Error(_) -> Error(Nil)
  }
}

/// The message an admin receives. `offset` is the instance's UTC offset in
/// minutes, so the hour is the one on the admin's wall.
pub fn texto(recado: Recado, offset: Int) -> String {
  let minutos = { recado.quando / 60_000 + offset } % 1440
  let minutos = case minutos < 0 {
    True -> minutos + 1440
    False -> minutos
  }
  let hora = dois_digitos(minutos / 60) <> ":" <> dois_digitos(minutos % 60)
  let vezes = case recado.quedas {
    1 -> "1 vez"
    n -> int.to_string(n) <> " vezes"
  }
  let motivo = case list.last(recado.motivos) {
    Ok(motivo) -> motivo
    Error(Nil) -> "desconhecido"
  }
  "Voltei de uma queda às "
  <> hora
  <> ". O que caiu: "
  <> recado.filho
  <> ", "
  <> vezes
  <> ". Último motivo: "
  <> motivo
}

fn dois_digitos(n: Int) -> String {
  string.pad_start(int.to_string(n), 2, "0")
}

fn pasta(data_dir: String) -> String {
  data_dir <> "/fenix"
}

fn ultima(data_dir: String) -> String {
  pasta(data_dir) <> "/ultima.json"
}

/// Write the note where the next boot looks for it.
pub fn gravar(data_dir: String, recado: Recado) -> Result(Nil, String) {
  case ensure_dir(pasta(data_dir)) {
    Ok(Nil) -> write_file_atomic(ultima(data_dir), codificar(recado))
    Error(reason) -> Error(reason)
  }
}

/// The note waiting to be told, if there is one that can be read.
pub fn ler(data_dir: String) -> Option(Recado) {
  case read_file(ultima(data_dir)) {
    Ok(conteudo) -> option.from_result(decodificar(conteudo))
    Error(_) -> None
  }
}

/// What `main` does when it stops waiting: a process that left abnormally
/// leaves the note; SIGTERM leaves nothing. A note that cannot be written
/// is said in the log and the stop goes on.
pub fn ao_parar(
  data_dir: String,
  parada: Parada,
  agora: Int,
  quedas: List(Queda),
) -> Nil {
  case parada {
    Sigterm | Timeout -> Nil
    Saida(_, motivo) -> {
      let recado = de_quedas(agora, motivo, quedas)
      io.println_error(
        "error: fenix: "
        <> recado.filho
        <> " fell and took the main: "
        <> motivo,
      )
      case gravar(data_dir, recado) {
        Ok(Nil) -> Nil
        Error(reason) ->
          io.println_error("error: fenix: note not written: " <> reason)
      }
    }
  }
}

/// Tell each admin the note waiting, if any, and return how many received
/// it. With at least one message out, the note goes to the archive: it is
/// told once. With none, it stays for the next boot.
pub fn avisar(
  data_dir: String,
  admins: List(String),
  offset: Int,
  enviar: fn(String, String) -> Result(Nil, String),
) -> Int {
  case ler(data_dir) {
    None -> 0
    Some(recado) -> {
      let mensagem = texto(recado, offset)
      io.println("fenix: " <> mensagem)
      let entregues =
        list.count(admins, fn(admin) {
          case enviar(admin, mensagem) {
            Ok(Nil) -> True
            Error(reason) -> {
              io.println_error(
                "error: fenix: note not sent to " <> admin <> ": " <> reason,
              )
              False
            }
          }
        })
      case entregues > 0 {
        True -> arquivar(data_dir, recado)
        False -> Nil
      }
      entregues
    }
  }
}

fn arquivar(data_dir: String, recado: Recado) -> Nil {
  let arquivo = pasta(data_dir) <> "/arquivo"
  let guardado = case ensure_dir(arquivo) {
    Ok(Nil) ->
      write_file_atomic(
        arquivo <> "/" <> int.to_string(recado.quando) <> ".json",
        codificar(recado),
      )
    Error(reason) -> Error(reason)
  }
  case guardado {
    Ok(Nil) -> Nil
    Error(reason) ->
      io.println_error("error: fenix: note not archived: " <> reason)
  }
  // Told is told: the file leaves even if the archive could not be written.
  case delete_file(ultima(data_dir)) {
    Ok(Nil) -> Nil
    Error(reason) ->
      io.println_error("error: fenix: note not removed: " <> reason)
  }
}

@external(erlang, "supernova_file_system_ffi", "ensure_dir")
fn ensure_dir(path: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "write_file_atomic")
fn write_file_atomic(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read_file(path: String) -> Result(String, String)

@external(erlang, "supernova_file_system_ffi", "delete_file")
fn delete_file(path: String) -> Result(Nil, String)
