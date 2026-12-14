//// Support for the hexagonal architecture checks (PRD Hexagonal, E1).
////
//// The rules are about the source text, so this reads `src/` rather than
//// running anything. See docs/rfc/RFC-hexagonal.md, sections 3 and 4.

import gleam/int
import gleam/list
import gleam/string

/// Where the registry of Erlang targets that only compute lives.
pub const registro_path = "scripts/arquitetura/ffi_puros.txt"

/// The targets listed in a registry text, one `module:function` per line.
/// Blank lines and everything after a `#` are ignored.
pub fn registro(text: String) -> List(String) {
  text
  |> string.split("\n")
  |> list.map(fn(line) {
    case string.split_once(line, "#") {
      Ok(#(before, _)) -> string.trim(before)
      Error(Nil) -> string.trim(line)
    }
  })
  |> list.filter(fn(line) { line != "" })
}

/// Every Erlang target some module under `src/` declares with `@external`.
pub fn alvos_declarados() -> List(String) {
  source_files()
  |> list.flat_map(fn(path) { external_targets(read_file(path)) })
  |> list.unique
}

/// Where the list of exceptions lives.
pub const excecoes_path = "scripts/arquitetura/excecoes.txt"

/// Violations against exceptions: the ones the list does not cover, and
/// the exceptions that cover nothing any more.
pub type Confronto {
  Confronto(novas: List(String), vencidas: List(String))
}

/// The exceptions listed in a text: one violation per line, as the
/// verifier prints it, with the reason after a `#`.
pub fn excecoes(text: String) -> List(String) {
  registro(text)
  |> list.map(fn(line) {
    string.split(line, " ")
    |> list.filter(fn(word) { word != "" })
    |> string.join(" ")
  })
}

pub fn confronta(violacoes: List(String), excecoes: List(String)) -> Confronto {
  Confronto(
    novas: list.filter(violacoes, fn(v) { !list.contains(excecoes, v) }),
    vencidas: list.filter(excecoes, fn(e) { !list.contains(violacoes, e) }),
  )
}

/// The exceptions of one rule (`R1`, `R2`).
pub fn da_regra(excecoes: List(String), regra: String) -> List(String) {
  list.filter(excecoes, fn(e) { string.starts_with(e, regra <> " ") })
}

/// How many exceptions remain, by rule.
pub fn resumo(excecoes: List(String)) -> String {
  let conta = fn(regra: String) {
    list.count(excecoes, fn(e) { string.starts_with(e, regra <> " ") })
    |> int.to_string
  }
  "exceções: R1 " <> conta("R1") <> ", R2 " <> conta("R2")
}

/// A function the verifier found impure, and the next step towards the
/// effect: the effect itself, or the function it calls.
pub type Impura {
  Impura(modulo: String, funcao: String, motivo: String)
}

/// An import of one project module by another.
pub type Seta {
  Seta(de: String, para: String)
}

/// The impure functions of a set of modules, given as `#(name, source)`.
/// A function is impure at the origin when it is an `@external` whose
/// target is not in `puros`, or when it calls a process, an actor, a file,
/// the environment, the network or a log directly. Impurity spreads through
/// calls, inside the module and across modules. A function received as a
/// parameter is pure for whoever receives it.
pub fn impuras(
  modulos: List(#(String, String)),
  puros: List(String),
) -> List(Impura) {
  ffi_impure(modulos, puros)
  |> list.map(fn(found) { Impura(found.0, found.1, found.2) })
}

pub fn nomes(impuras: List(Impura)) -> List(#(String, String)) {
  list.map(impuras, fn(impura) { #(impura.modulo, impura.funcao) })
}

/// R1: a `pure` or `types` module of the core has no impure function.
pub fn violacoes_r1(impuras: List(Impura)) -> List(String) {
  impuras
  |> list.filter(responde_a_r1)
  |> list.map(fn(impura) { "R1 " <> impura.modulo <> "." <> impura.funcao })
}

/// The R1 violations outside the exceptions, each with the next step of
/// its chain.
pub fn explicadas_r1(
  impuras: List(Impura),
  excecoes: List(String),
) -> List(String) {
  impuras
  |> list.filter(responde_a_r1)
  |> list.filter(fn(impura) {
    !list.contains(excecoes, "R1 " <> impura.modulo <> "." <> impura.funcao)
  })
  |> list.map(fn(impura) {
    "R1 "
    <> impura.modulo
    <> "."
    <> impura.funcao
    <> " é impura: "
    <> impura.motivo
  })
}

fn responde_a_r1(impura: Impura) -> Bool {
  let no_core = string.starts_with(impura.modulo, "supernova/core/")
  // A `pure` module outside the core answers to R1 too while its name
  // promises purity: the decision port's pure half and the Best-of-3's
  // judgement are the reason the rule exists. The rest of the tree's `types`
  // modules still mix effect and data (`llm/retry/types`), and splitting them
  // is not this rule's job yet.
  let porta_pura =
    list.contains(
      ["supernova/decision/pure", "supernova/best_of/pure"],
      impura.modulo,
    )
  case no_core || porta_pura {
    True -> {
      string.ends_with(impura.modulo, "/pure")
      || string.ends_with(impura.modulo, "/types")
    }
    False -> False
  }
}

/// The imports between project modules.
pub fn setas(modulos: List(#(String, String))) -> List(Seta) {
  list.flat_map(modulos, fn(modulo) {
    ffi_imports(modulo.1)
    |> list.filter(fn(para) {
      para == "supernova" || string.starts_with(para, "supernova/")
    })
    |> list.map(fn(para) { Seta(modulo.0, para) })
  })
}

/// The layers of RFC Hexagonal, section 2.
pub type Camada {
  Nucleo
  Porta
  /// What the channels share, between the ports and the adapters.
  Canal
  Adaptador
  Casca
  SemCamada
}

pub fn camada(modulo: String) -> Camada {
  let em = fn(areas: List(String)) {
    list.any(areas, fn(area) {
      modulo == "supernova/" <> area
      || string.starts_with(modulo, "supernova/" <> area <> "/")
    })
  }
  let porta =
    modulo == "supernova/channel/port"
    || modulo == "supernova/llm/provider"
    // The decision port is its types and its pure half. `decision/client`
    // holds the real transport, so it is no port: calling an effect a
    // contract would let the core import the network without this check
    // noticing. It stays without a layer, as `memory/decision` was, until the
    // Hexagonal epics say where a port's own transport lives.
    || em(["channel/traits", "decision/types", "decision/pure"])
  let casca =
    modulo == "supernova"
    || string.ends_with(modulo, "_main")
    || em(["config", "casca", "harness", "sim", "stress", "instalacao"])
  case porta, casca {
    True, _ -> Porta
    _, True -> Casca
    _, _ ->
      case
        em(["core", "self", "memory", "agenda", "aprovacao"]),
        em(["channel"]),
        em(["adapters", "tools", "llm"])
      {
        True, _, _ -> Nucleo
        _, True, _ -> Canal
        _, _, True -> Adaptador
        _, _, _ -> SemCamada
      }
  }
}

/// R2: dependencies point inwards. The core reaches only the core and the
/// ports; ports and what the channels share reach no adapter; only the
/// shell reaches the shell.
pub fn violacoes_r2(setas: List(Seta)) -> List(String) {
  setas
  |> list.filter(fn(seta) {
    case camada(seta.de), camada(seta.para) {
      Nucleo, Canal | Nucleo, Adaptador | Nucleo, Casca -> True
      Porta, Canal | Porta, Adaptador | Porta, Casca -> True
      Canal, Adaptador | Canal, Casca -> True
      Adaptador, Casca -> True
      _, _ -> False
    }
  })
  |> list.map(fn(seta) { "R2 " <> seta.de <> " -> " <> seta.para })
}

/// Every module under `src/`, as `#(name, source)`.
pub fn modulos() -> List(#(String, String)) {
  list.map(source_files(), fn(path) {
    let name =
      path
      |> string.drop_start(string.length("src/"))
      |> string.drop_end(string.length(".gleam"))
    #(name, read_file(path))
  })
}

@external(erlang, "hexagonal_ffi", "impure")
fn ffi_impure(
  modulos: List(#(String, String)),
  puros: List(String),
) -> List(#(String, String, String))

@external(erlang, "hexagonal_ffi", "imports")
fn ffi_imports(source: String) -> List(String)

/// The `.gleam` files under `src/`.
pub fn source_files() -> List(String) {
  gleam_files_under("src")
}

@external(erlang, "hexagonal_ffi", "external_targets")
pub fn external_targets(source: String) -> List(String)

@external(erlang, "isolation_test_ffi", "gleam_files_under")
fn gleam_files_under(dir: String) -> List(String)

@external(erlang, "isolation_test_ffi", "read_file")
pub fn read_file(path: String) -> String
