//// The Fênix tree (PRD Fênix, E2; RFC Fênix, sections 2, 4a and 5).
////
//// Every process that should live while Supernova lives hangs from this
//// tree. A child that falls is restarted by its group. A group that falls
//// past its limit dies, and the death goes up without stopping: the levels
//// above have no tolerance, so the root dies too, the `main` linked to it
//// leaves, the VM ends and Docker starts everything again, clean.
////
//// ```
//// fenix          one_for_one, tolerance 0
////  ├─ canais     one_for_one, tolerance 0
////  │   └─ <channel>   5 in 60 s
////  └─ relogios   one_for_one, 5 in 60 s
//// ```
////
//// Only the leaves' groups have a restart budget: with a budget at each
//// level the budgets would multiply (5 × 5 × 5).

import gleam/erlang/process.{type Pid}
import gleam/list
import gleam/otp/static_supervisor.{type Strategy}
import gleam/otp/supervision.{type ChildSpecification}
import gleam/string
import supernova/infra/safe_io
import supernova/metrics/record

/// How many falls a group forgives in how many seconds. One more and the
/// group dies.
pub type Tolerancia {
  Tolerancia(quedas: Int, segundos: Int)
}

/// A node of the tree: a named child, or a named group of nodes.
pub type No {
  Folha(nome: String, filho: ChildSpecification(Nil))
  Grupo(
    nome: String,
    estrategia: Strategy,
    tolerancia: Tolerancia,
    filhos: List(No),
  )
}

/// A started tree.
pub opaque type Fenix {
  Fenix(pid: Pid)
}

/// A fall of a child of the tree, as its supervisor reported it.
pub type Queda {
  Queda(
    /// Milliseconds since the epoch.
    quando: Int,
    supervisor: String,
    filho: String,
    /// What the supervisor was doing: `child_terminated` when a running
    /// child fell, `shutdown` when the group gave up, `start_error` when a
    /// child did not start.
    contexto: String,
    motivo: String,
  )
}

/// Why the `main` stopped waiting.
pub type Parada {
  /// `docker stop`.
  Sigterm
  /// A process linked to the `main` left, and not normally.
  Saida(pid: Pid, motivo: String)
  /// Only with a timeout (tests).
  Timeout
}

/// The budget of a group of leaves: 5 falls in 60 seconds.
pub const das_folhas = Tolerancia(quedas: 5, segundos: 60)

/// The first fall is the last.
const nenhuma = Tolerancia(quedas: 0, segundos: 1)

/// A child, by name. The name is what the log, the metric and the note to
/// the admins call it.
pub fn folha(nome: String, filho: ChildSpecification(a)) -> No {
  Folha(nome, supervision.map_data(filho, fn(_) { Nil }))
}

/// The group of one channel, with the leaves' budget.
pub fn grupo_de_canal(
  nome: String,
  estrategia: Strategy,
  filhos: List(No),
) -> No {
  Grupo(nome, estrategia, das_folhas, filhos)
}

/// The tree: the channels' groups and the clocks.
pub fn arvore(canais: List(No), relogios: List(No)) -> No {
  arvore_com(das_folhas, canais, relogios)
}

/// The tree with another budget for the clocks (tests).
pub fn arvore_com(
  dos_relogios: Tolerancia,
  canais: List(No),
  relogios: List(No),
) -> No {
  Grupo("fenix", static_supervisor.OneForOne, nenhuma, [
    Grupo("canais", static_supervisor.OneForOne, nenhuma, canais),
    Grupo("relogios", static_supervisor.OneForOne, dos_relogios, relogios),
  ])
}

/// Start the tree, linked to the caller, and write down its supervisors so
/// their reports are kept (`quedas`).
pub fn iniciar(raiz: No) -> Result(Fenix, String) {
  case raiz {
    Folha(nome, _) -> Error("fenix: the root must be a group, got " <> nome)
    Grupo(_, estrategia, tolerancia, filhos) ->
      case static_supervisor.start(construtor(estrategia, tolerancia, filhos)) {
        Ok(started) -> {
          registrar(started.pid, nomes(raiz))
          Ok(Fenix(started.pid))
        }
        Error(error) ->
          Error("fenix: the tree did not start: " <> string.inspect(error))
      }
  }
}

pub fn pid(fenix: Fenix) -> Pid {
  fenix.pid
}

/// Stop the tree in order, children last started first. The caller does
/// not receive the exit. A tree already dead is left alone.
pub fn parar(fenix: Fenix) -> Nil {
  case process.is_alive(fenix.pid) {
    True -> ffi_parar(fenix.pid)
    False -> Nil
  }
}

/// Publish `supervisor_restarts_total{filho}` at zero for every child of
/// the tree, so the first restart of each is counted.
pub fn declarar_metricas(raiz: No) -> Nil {
  case raiz {
    Folha(nome, _) -> declarar(nome)
    Grupo(_, _, _, filhos) -> list.each(filhos, declarar_no)
  }
}

fn declarar_no(no: No) -> Nil {
  declarar(no.nome)
  case no {
    Folha(_, _) -> Nil
    Grupo(_, _, _, filhos) -> list.each(filhos, declarar_no)
  }
}

fn declarar(nome: String) -> Nil {
  record.declare("supervisor_restarts_total", [#("filho", nome)])
}

/// What the boot hands to `preparar`: each fall of a running child is
/// counted in `supervisor_restarts_total{filho}` and said in one log line.
pub fn registrar_reinicio(queda: Queda) -> Nil {
  record.count("supervisor_restarts_total", [#("filho", queda.filho)])
  safe_io.println(linha_de_reinicio(queda))
}

/// The log line of a restart.
pub fn linha_de_reinicio(queda: Queda) -> String {
  "fenix: restart filho="
  <> queda.filho
  <> " supervisor="
  <> queda.supervisor
  <> " motivo="
  <> queda.motivo
}

fn construtor(
  estrategia: Strategy,
  tolerancia: Tolerancia,
  filhos: List(No),
) -> static_supervisor.Builder {
  list.fold(
    filhos,
    static_supervisor.new(estrategia)
      |> static_supervisor.restart_tolerance(
        intensity: tolerancia.quedas,
        period: tolerancia.segundos,
      ),
    fn(builder, no) {
      case no {
        Folha(_, filho) -> static_supervisor.add(builder, filho)
        Grupo(_, estrategia, tolerancia, netos) ->
          static_supervisor.add(
            builder,
            static_supervisor.supervised(construtor(
              estrategia,
              tolerancia,
              netos,
            )),
          )
      }
    },
  )
}

/// The names of a node and of what hangs from it, in the order added.
type Nomes {
  Nomes(nome: String, filhos: List(Nomes))
}

fn nomes(no: No) -> Nomes {
  case no {
    Folha(nome, _) -> Nomes(nome, [])
    Grupo(nome, _, _, filhos) -> Nomes(nome, list.map(filhos, nomes))
  }
}

/// Install the memory of the tree: from here on the reports of its
/// supervisors are kept. `ao_cair` runs at each fall of a running child, in
/// the supervisor's own process: it must be quick. Calling it again only
/// replaces `ao_cair`.
@external(erlang, "supernova_fenix_logger", "instalar")
pub fn preparar(ao_cair: fn(Queda) -> Nil) -> Nil

/// The last falls kept (at most 20), oldest first.
@external(erlang, "supernova_fenix_logger", "quedas")
pub fn quedas() -> List(Queda)

/// Forget the falls and the supervisors written down.
@external(erlang, "supernova_fenix_logger", "limpar")
pub fn limpar() -> Nil

/// An exit reason as one short line that may be kept and sent: cut at 300
/// characters, with whatever looks like a credential taken out.
@external(erlang, "supernova_fenix_logger", "motivo")
pub fn motivo(razao: a) -> String

/// Block until Supernova must stop, and say why. `installed` runs once the
/// SIGTERM handler is in place.
@external(erlang, "supernova_signal_ffi", "esperar_parada")
pub fn esperar_parada(timeout: Int, installed: fn() -> Nil) -> Parada

@external(erlang, "supernova_fenix_logger", "registrar")
fn registrar(pid: Pid, nomes: Nomes) -> Nil

@external(erlang, "supernova_fenix_logger", "parar")
fn ffi_parar(pid: Pid) -> Nil
