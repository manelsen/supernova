//// A personal board is a record of work, not an instruction to run it.
//// The oldest ready card is first. Blocked is derived from prerequisites.

import gleam/int
import gleam/list
import gleam/result
import gleam/string
import supernova/core/task_graph

pub const usage =
  "Use /kanban listar, arquivados, criar título, ver N, proxima, assumir, iniciar N, pausar N, concluir N, reabrir N, depender N M, liberar N M, renomear N título, comentar N texto ou arquivar N."

pub type Card {
  Card(
    id: Int,
    title: String,
    status: String,
    deps: List(Int),
    history: List(String),
  )
}

pub const pending = "a fazer"

pub const active = "em andamento"

pub const done = "concluída"

pub const archived = "arquivada"

const blocked = "bloqueada"

fn finished(card: Card) -> Bool {
  card.status == done || card.status == archived
}

fn ref(id: Int) -> String {
  "#" <> int.to_string(id)
}

fn lookup(cards: List(Card), id: Int) -> Result(Card, String) {
  list.find(cards, fn(c) { c.id == id })
  |> result.replace_error("Não encontrei o cartão " <> ref(id) <> ".")
}

fn waiting(cards: List(Card), card: Card) -> List(Int) {
  list.filter(card.deps, fn(id) {
    !list.any(cards, fn(c) { c.id == id && finished(c) })
  })
}

fn status(cards: List(Card), card: Card) -> String {
  case waiting(cards, card) {
    [] -> card.status
    _ -> blocked
  }
}

fn label(cards: List(Card), card: Card) -> String {
  let suffix = case waiting(cards, card) {
    [] -> ""
    pending -> " · aguarda " <> string.join(list.map(pending, ref), ", ")
  }
  ref(card.id) <> " " <> card.title <> " · " <> status(cards, card) <> suffix
}

fn listing(cards: List(Card), offset: Int, view: String) -> String {
  let columns = case view {
    "arquivados" -> [archived]
    _ -> [pending, active, blocked, done]
  }
  let visible =
    columns
    |> list.flat_map(fn(column) {
      list.filter(cards, fn(c) { status(cards, c) == column })
    })
    |> list.drop(offset)
  let page = list.take(visible, 10)
  let more = case list.length(visible) > 10 {
    True -> [
      "Mais cartões com /kanban " <> view <> " " <> int.to_string(offset + 10),
    ]
    False -> []
  }
  case page {
    [] -> "Quadro vazio nesta página. Use /kanban criar título."
    _ ->
      list.map(page, label(cards, _)) |> list.append(more) |> string.join("\n")
  }
}

fn graph(cards: List(Card)) -> task_graph.TaskGraph {
  list.fold(cards, task_graph.new(), fn(g, c) {
    task_graph.add_task(g, ref(c.id), c.title, list.map(c.deps, ref))
  })
}

pub fn valid(cards: List(Card)) -> Bool {
  let ids = list.map(cards, fn(c) { c.id })
  list.length(cards) <= 500
  && ids == list.sort(list.unique(ids), int.compare)
  && list.all(cards, fn(c) {
    c.id > 0
    && c.title != ""
    && string.length(c.title) <= 160
    && list.contains([pending, active, done, archived], c.status)
    && c.deps == list.unique(c.deps)
    && list.all(c.deps, list.contains(ids, _))
    && { c.status == pending || waiting(cards, c) == [] }
  })
  && task_graph.validate(graph(cards)) == Ok(Nil)
}

fn word(text: String) -> #(String, String) {
  case string.split_once(string.trim(text), " ") {
    Ok(#(head, tail)) -> #(head, string.trim(tail))
    Error(_) -> #(string.trim(text), "")
  }
}

fn next(cards: List(Card)) -> Result(Card, String) {
  list.find(cards, fn(c) { status(cards, c) == pending })
  |> result.replace_error("Não há cartão pronto para iniciar.")
}

/// Only a successful change returns a new snapshot to publish.
pub type Change {
  Read(String)
  Write(List(Card), String)
}

pub fn apply(
  cards: List(Card),
  command: String,
  stamp: String,
) -> Result(Change, String) {
  let #(verb, args) = word(command)
  let #(number, text) = word(args)
  let record = stamp <> " · " <> string.trim(command)
  case string.lowercase(verb), args {
    "", "" -> Ok(Read(listing(cards, 0, "listar")))
    view, _ if view == "listar" || view == "arquivados" ->
      case int.parse(args) {
        _ if args == "" -> Ok(Read(listing(cards, 0, view)))
        Ok(n) if n >= 0 && n <= 500 -> Ok(Read(listing(cards, n, view)))
        _ -> Error(usage)
      }
    "ajuda", "" -> Ok(Read(usage))
    "proxima", "" ->
      next(cards) |> result.map(fn(card) { Read(label(cards, card)) })
    "assumir", "" -> {
      use card <- result.try(next(cards))
      update(cards, card, "iniciar", "", record)
    }
    "criar", title ->
      case valid_title(title) && list.length(cards) < 500 {
        False ->
          Error(
            "Use um título de 1 a 160 caracteres. O quadro admite até 500 cartões.",
          )
        True -> {
          let id = case list.last(cards) {
            Ok(c) -> c.id + 1
            Error(_) -> 1
          }
          let card = Card(id, title, pending, [], [record])
          Ok(Write(list.append(cards, [card]), label(cards, card)))
        }
      }
    action, _ -> {
      use id <- result.try(int.parse(number) |> result.replace_error(usage))
      use card <- result.try(lookup(cards, id))
      case action, text {
        "ver", "" -> {
          let deps = case card.deps {
            [] -> []
            ids -> ["Depende de " <> string.join(list.map(ids, ref), ", ")]
          }
          Ok(
            Read(string.join(
              [
                label(cards, card),
                ..list.append(deps, list.reverse(card.history))
              ],
              "\n",
            )),
          )
        }
        _, _ -> update(cards, card, action, text, record)
      }
    }
  }
}

fn valid_title(title: String) -> Bool {
  title != ""
  && string.length(title) <= 160
  && !string.contains(title, "\n")
  && !string.contains(title, "\r")
}

fn update(
  cards: List(Card),
  card: Card,
  action: String,
  text: String,
  record: String,
) -> Result(Change, String) {
  use changed <- result.try(transition(cards, card, action, text))
  let changed =
    Card(..changed, history: list.take([record, ..card.history], 10))
  let updated =
    list.map(cards, fn(c) {
      case c.id == card.id {
        True -> changed
        False -> c
      }
    })
  case valid(updated) {
    True -> Ok(Write(updated, label(updated, changed)))
    False ->
      Error(
        "Essa mudança criaria um ciclo ou bloquearia uma tarefa já iniciada.",
      )
  }
}

fn transition(
  cards: List(Card),
  card: Card,
  action: String,
  text: String,
) -> Result(Card, String) {
  case action, card.status, text {
    _, "arquivada", _ -> Error("Esse cartão está arquivado.")
    "iniciar", "a fazer", ""
    | "concluir", "a fazer", ""
    | "concluir", "em andamento", ""
    ->
      case waiting(cards, card) {
        [] ->
          Ok(
            Card(..card, status: case action {
              "iniciar" -> active
              _ -> done
            }),
          )
        ids -> Error("Aguarda " <> string.join(list.map(ids, ref), ", ") <> ".")
      }
    "pausar", "em andamento", "" | "reabrir", "concluída", "" ->
      Ok(Card(..card, status: pending))
    "arquivar", "concluída", "" -> Ok(Card(..card, status: archived))
    "renomear", _, _ ->
      case valid_title(text) {
        True -> Ok(Card(..card, title: text))
        False -> Error(usage)
      }
    "comentar", _, _ ->
      case text != "" && string.length(text) <= 240 {
        True -> Ok(card)
        False -> Error("Use um comentário de 1 a 240 caracteres.")
      }
    "depender", "a fazer", _ | "liberar", "a fazer", _ -> {
      use id <- result.try(int.parse(text) |> result.replace_error(usage))
      use _ <- result.try(lookup(cards, id))
      case action, list.contains(card.deps, id) {
        "depender", False -> Ok(Card(..card, deps: [id, ..card.deps]))
        "liberar", True ->
          Ok(Card(..card, deps: list.filter(card.deps, fn(d) { d != id })))
        _, _ -> Error("A dependência já está nesse estado.")
      }
    }
    _, _, _ -> Error("Operação inválida para o cartão. " <> usage)
  }
}
