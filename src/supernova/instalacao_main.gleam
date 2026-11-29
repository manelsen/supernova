//// The installer's questions, run inside the published image by
//// instalar.sh (PRD-W, W-04 and W-05):
////
////   docker run --rm -i -v /opt/supernova:/instalacao <image> \
////     sh -c "exec erl -pa build/dev/erlang/*/ebin -noshell \
////       -eval 'supernova@instalacao_main:main()'"
////
//// It asks, checks the keys, shows the summary and asks for an explicit
//// yes. Only then it writes /instalacao/supernova.yaml and
//// /instalacao/.env (mode 600). It never starts anything: this container
//// has no Docker socket, ever (K-I6). instalar.sh starts the services
//// when the exit code says yes.
////
//// Exit codes: 0 confirmed and written; 3 not confirmed, nothing written;
//// 1 cancelled or failed, nothing started.

import envoy
import gleam/int
import gleam/io
import gleam/list
import gleam/result
import supernova/instalacao/arquivos
import supernova/instalacao/conferencia
import supernova/instalacao/perguntas.{type Conferir, type Io, type Maquina}

pub const confirmado = 0

pub const recusado = 3

pub const falhou = 1

@external(erlang, "supernova_instalacao_ffi", "read_line")
fn read_line(prompt: String) -> Result(String, Nil)

@external(erlang, "supernova_instalacao_ffi", "write_private")
fn write_private(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_instalacao_ffi", "write_public")
fn write_public(path: String, content: String) -> Result(Nil, String)

@external(erlang, "supernova_instalacao_ffi", "halt")
fn halt(code: Int) -> Nil

pub fn main() -> Nil {
  let dir = envoy.get("SUPERNOVA_INSTALAR_DIR") |> result.unwrap("/instalacao")
  let ambiente =
    [
      "SUPERNOVA_INSTALAR_COMPUTADOR", "SUPERNOVA_INSTALAR_VAGAS",
      "SUPERNOVA_INSTALAR_MOTIVO",
    ]
    |> list.filter_map(fn(nome) {
      envoy.get(nome) |> result.map(fn(valor) { #(nome, valor) })
    })
  let io = perguntas.Io(diga: io.println, pergunte: read_line)
  let gravar = fn(nome, privado, conteudo) {
    case privado {
      True -> write_private(dir <> "/" <> nome, conteudo)
      False -> write_public(dir <> "/" <> nome, conteudo)
    }
  }
  executar(
    io,
    perguntas.conferir(conferencia.bases_reais()),
    maquina(ambiente),
    gravar,
  )
  |> halt
}

/// What instalar.sh found, from its environment. Nothing said means the
/// computer is off (fail closed).
pub fn maquina(ambiente: List(#(String, String))) -> Maquina {
  let valor = fn(nome) { list.key_find(ambiente, nome) |> result.unwrap("") }
  case valor("SUPERNOVA_INSTALAR_COMPUTADOR") {
    "ligado" ->
      perguntas.Maquina(
        computador: True,
        vagas: int.parse(valor("SUPERNOVA_INSTALAR_VAGAS"))
          |> result.unwrap(1)
          |> int.clamp(1, 4),
        motivo: "",
      )
    _ ->
      perguntas.Maquina(
        computador: False,
        vagas: 0,
        motivo: case valor("SUPERNOVA_INSTALAR_MOTIVO") {
          "" -> "o instalador não o preparou"
          motivo -> motivo
        },
      )
  }
}

/// The whole conversation. `gravar(name, private, content)` writes one
/// file of the installation directory.
pub fn executar(
  io: Io,
  conferir: Conferir,
  maquina: Maquina,
  gravar: fn(String, Bool, String) -> Result(Nil, String),
) -> Int {
  case perguntas.perguntar(io, conferir, maquina) {
    Error(perguntas.Cancelado) -> {
      io.diga("As perguntas foram interrompidas. Nada foi gravado.")
      falhou
    }
    Ok(respostas) -> {
      io.diga("")
      list.each(perguntas.resumo(respostas, maquina), io.diga)
      io.diga("")
      case
        perguntas.sim_ou_nao(io, "Subir a Supernova agora, com isso?", False)
      {
        Error(perguntas.Cancelado) -> {
          io.diga("As perguntas foram interrompidas. Nada foi gravado.")
          falhou
        }
        Ok(False) -> {
          io.diga("Nada foi gravado, e nada subiu.")
          io.diga("Para recomeçar, rode o instalador de novo.")
          recusado
        }
        Ok(True) -> grava(io, respostas, maquina, gravar)
      }
    }
  }
}

fn grava(
  io: Io,
  respostas: perguntas.Respostas,
  maquina: Maquina,
  gravar: fn(String, Bool, String) -> Result(Nil, String),
) -> Int {
  let resultado = {
    use env <- result.try(arquivos.env(
      respostas,
      maquina,
      arquivos.segredos_novos(),
    ))
    use _ <- result.try(gravar(
      "supernova.yaml",
      False,
      arquivos.yaml(respostas),
    ))
    gravar(".env", True, env)
  }
  case resultado {
    Ok(Nil) -> {
      io.diga("Gravados supernova.yaml e .env; o .env só o dono lê.")
      confirmado
    }
    Error(motivo) -> {
      io.diga("Não consegui gravar os arquivos: " <> motivo <> ".")
      falhou
    }
  }
}
