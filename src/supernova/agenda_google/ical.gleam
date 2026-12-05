//// iCalendar (RFC 5545), the part a calendar feed needs (PRD-G, fase 1):
//// the events of a window, with the recurring ones expanded.
////
//// Pure: the text in, the events out. What is understood:
////
//// - folded lines, escaped text, alarms and other nested components;
//// - DTSTART and DTEND or DURATION, as a date (all day), in UTC, with a
////   TZID or floating (the instance's offset);
//// - a TZID by the instance's table (`schedule.timezone_offset`), else by
////   the feed's own VTIMEZONE, at its standard offset (no daylight saving);
//// - RRULE with FREQ DAILY, WEEKLY, MONTHLY or YEARLY; INTERVAL, COUNT,
////   UNTIL; BYDAY (with an ordinal in MONTHLY, as 2TU or -1FR), BYMONTHDAY
////   and BYMONTH; EXDATE; occurrences moved or cancelled by RECURRENCE-ID;
//// - STATUS:CANCELLED leaves the event out.
////
//// Anything else in a rule (BYSETPOS, BYHOUR, HOURLY...) is ignored: the
//// event repeats by what is understood.

import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import supernova/agenda/schedule

const day_ms = 86_400_000

/// How far a rule is followed: periods (days, weeks, months, years).
const max_periods = 20_000

pub type Evento {
  Evento(
    inicio: Int,
    fim: Int,
    dia_inteiro: Bool,
    titulo: String,
    local: String,
  )
}

type Linha {
  Linha(nome: String, params: List(#(String, String)), valor: String)
}

type Comp {
  Comp(nome: String, props: List(Linha), filhos: List(Comp))
}

type Quando {
  Quando(ms: Int, dia_inteiro: Bool, offset: Int)
}

/// The events (and occurrences) that overlap `[de, ate)`, by start.
pub fn eventos(texto: String, de: Int, ate: Int, offset: Int) -> List(Evento) {
  let comps = componentes(texto)
  let calendario =
    list.flat_map(comps, fn(c) {
      case c.nome {
        "VCALENDAR" -> c.filhos
        _ -> [c]
      }
    })
  let fusos = fusos(calendario)
  let vevents = list.filter(calendario, fn(c) { c.nome == "VEVENT" })
  // An occurrence moved or cancelled is left out of its series.
  let movidas =
    list.fold(vevents, dict.new(), fn(acc, c) {
      case prop(c, "RECURRENCE-ID"), valor(c, "UID") {
        Some(linha), uid ->
          case quando(linha, fusos, offset) {
            Ok(q) ->
              dict.upsert(acc, uid, fn(old) { [q.ms, ..option.unwrap(old, [])] })
            Error(Nil) -> acc
          }
        None, _ -> acc
      }
    })
  vevents
  |> list.filter(fn(c) { string.uppercase(valor(c, "STATUS")) != "CANCELLED" })
  |> list.flat_map(fn(c) { do_evento(c, fusos, offset, movidas, de, ate) })
  |> list.sort(fn(a, b) { int.compare(a.inicio, b.inicio) })
}

fn do_evento(
  c: Comp,
  fusos: Dict(String, Int),
  offset: Int,
  movidas: Dict(String, List(Int)),
  de: Int,
  ate: Int,
) -> List(Evento) {
  case option.map(prop(c, "DTSTART"), quando(_, fusos, offset)) {
    Some(Ok(inicio)) -> {
      let fim = case prop(c, "DTEND") {
        Some(linha) ->
          quando(linha, fusos, offset)
          |> result.map(fn(q) { q.ms })
          |> result.unwrap(inicio.ms)
        None ->
          case duracao(valor(c, "DURATION")) {
            Ok(ms) -> inicio.ms + ms
            Error(Nil) ->
              case inicio.dia_inteiro {
                True -> inicio.ms + day_ms
                False -> inicio.ms
              }
          }
      }
      let duracao = int.max(0, fim - inicio.ms)
      let modelo = fn(at) {
        Evento(
          inicio: at,
          fim: at + duracao,
          dia_inteiro: inicio.dia_inteiro,
          titulo: texto(valor(c, "SUMMARY")),
          local: texto(valor(c, "LOCATION")),
        )
      }
      let inicios = case prop(c, "RRULE"), prop(c, "RECURRENCE-ID") {
        Some(regra), None -> {
          let fora =
            list.append(
              excluidas(c, fusos, offset),
              dict.get(movidas, valor(c, "UID")) |> result.unwrap([]),
            )
          repeticoes(regra.valor, inicio, offset, duracao, de, ate)
          |> list.filter(fn(at) { !list.contains(fora, at) })
        }
        _, _ -> [inicio.ms]
      }
      inicios
      |> list.filter(fn(at) { sobrepoe(at, at + duracao, de, ate) })
      |> list.map(modelo)
    }
    _ -> []
  }
}

fn sobrepoe(inicio: Int, fim: Int, de: Int, ate: Int) -> Bool {
  case inicio == fim {
    True -> inicio >= de && inicio < ate
    False -> inicio < ate && fim > de
  }
}

// ---------------------------------------------------------------------------
// Lines and components
// ---------------------------------------------------------------------------

fn componentes(texto: String) -> List(Comp) {
  let linhas =
    texto
    |> string.replace("\r\n", "\n")
    |> string.replace("\r", "\n")
    |> string.replace("\n ", "")
    |> string.replace("\n\t", "")
    |> string.split("\n")
    |> list.filter_map(linha)
  let #(_, filhos, _) = corpo(linhas, [], [])
  filhos
}

fn corpo(
  linhas: List(Linha),
  props: List(Linha),
  filhos: List(Comp),
) -> #(List(Linha), List(Comp), List(Linha)) {
  case linhas {
    [] -> #(list.reverse(props), list.reverse(filhos), [])
    [l, ..resto] ->
      case l.nome {
        "END" -> #(list.reverse(props), list.reverse(filhos), resto)
        "BEGIN" -> {
          let #(p, f, depois) = corpo(resto, [], [])
          let comp = Comp(nome: string.uppercase(l.valor), props: p, filhos: f)
          corpo(depois, props, [comp, ..filhos])
        }
        _ -> corpo(resto, [l, ..props], filhos)
      }
  }
}

fn linha(texto: String) -> Result(Linha, Nil) {
  use #(cabeca, valor) <- result.try(separa(texto))
  case string.split(cabeca, ";") {
    [nome, ..params] if nome != "" ->
      Ok(Linha(
        nome: string.uppercase(nome),
        params: list.filter_map(params, fn(p) {
          case string.split_once(p, "=") {
            Ok(#(k, v)) -> Ok(#(string.uppercase(k), tira_aspas(v)))
            Error(Nil) -> Error(Nil)
          }
        }),
        valor: valor,
      ))
    _ -> Error(Nil)
  }
}

/// Name and parameters, then the value: the first ':' outside quotes.
fn separa(texto: String) -> Result(#(String, String), Nil) {
  use #(cabeca, valor) <- result.try(string.split_once(texto, ":"))
  case string.contains(cabeca, "\"") {
    False -> Ok(#(cabeca, valor))
    True -> separa_aspas(string.to_graphemes(texto), [], False)
  }
}

fn separa_aspas(
  resto: List(String),
  antes: List(String),
  aspas: Bool,
) -> Result(#(String, String), Nil) {
  case resto {
    [] -> Error(Nil)
    ["\"", ..r] -> separa_aspas(r, ["\"", ..antes], !aspas)
    [":", ..r] if !aspas ->
      Ok(#(string.concat(list.reverse(antes)), string.concat(r)))
    [c, ..r] -> separa_aspas(r, [c, ..antes], aspas)
  }
}

fn tira_aspas(texto: String) -> String {
  case string.starts_with(texto, "\""), string.ends_with(texto, "\"") {
    True, True -> string.drop_start(string.drop_end(texto, 1), 1)
    _, _ -> texto
  }
}

fn prop(c: Comp, nome: String) -> Option(Linha) {
  list.find(c.props, fn(l) { l.nome == nome }) |> option.from_result
}

fn valor(c: Comp, nome: String) -> String {
  case prop(c, nome) {
    Some(l) -> l.valor
    None -> ""
  }
}

fn param(l: Linha, nome: String) -> Option(String) {
  list.key_find(l.params, nome) |> option.from_result
}

/// TEXT values: `\,` `\;` `\\` and `\n` unescaped; a new line becomes a space.
fn texto(valor: String) -> String {
  valor
  |> string.replace("\\\\", "\u{0}")
  |> string.replace("\\n", " ")
  |> string.replace("\\N", " ")
  |> string.replace("\\,", ",")
  |> string.replace("\\;", ";")
  |> string.replace("\u{0}", "\\")
  |> string.trim
}

// ---------------------------------------------------------------------------
// Time
// ---------------------------------------------------------------------------

/// TZID to minutes east of UTC: the instance's table first, else the
/// feed's VTIMEZONE, at its standard offset.
fn fusos(comps: List(Comp)) -> Dict(String, Int) {
  list.fold(comps, dict.new(), fn(acc, c) {
    case c.nome, valor(c, "TZID") {
      "VTIMEZONE", tzid if tzid != "" -> {
        let padrao =
          list.find(c.filhos, fn(f) { f.nome == "STANDARD" })
          |> result.lazy_or(fn() { list.first(c.filhos) })
          |> result.try(fn(f) { minutos(valor(f, "TZOFFSETTO")) })
        case padrao {
          Ok(m) -> dict.insert(acc, tzid, m)
          Error(Nil) -> acc
        }
      }
      _, _ -> acc
    }
  })
}

/// "-0300" or "+053000" to minutes.
fn minutos(texto: String) -> Result(Int, Nil) {
  let sinal = case string.starts_with(texto, "-") {
    True -> -1
    False -> 1
  }
  let digitos = string.drop_start(texto, 1)
  use h <- result.try(int.parse(string.slice(digitos, 0, 2)))
  use m <- result.try(int.parse(string.slice(digitos, 2, 2)))
  Ok(sinal * { h * 60 + m })
}

fn offset_de(l: Linha, fusos: Dict(String, Int), offset: Int) -> Int {
  case param(l, "TZID") {
    None -> offset
    Some(tzid) ->
      schedule.timezone_offset(tzid)
      |> result.lazy_or(fn() { dict.get(fusos, tzid) })
      |> result.unwrap(offset)
  }
}

fn quando(
  l: Linha,
  fusos: Dict(String, Int),
  offset: Int,
) -> Result(Quando, Nil) {
  let primeiro = case string.split(l.valor, ",") {
    [v, ..] -> v
    [] -> l.valor
  }
  instante(primeiro, offset_de(l, fusos, offset), offset)
}

/// "20261203", "20261203T140000" (at `zona`) or "20261203T170000Z". A date
/// is midnight at the instance's offset.
fn instante(texto: String, zona: Int, offset: Int) -> Result(Quando, Nil) {
  let texto = string.trim(texto)
  use ano <- result.try(int.parse(string.slice(texto, 0, 4)))
  use mes <- result.try(int.parse(string.slice(texto, 4, 2)))
  use dia <- result.try(int.parse(string.slice(texto, 6, 2)))
  let dias = schedule.days_from_civil(ano, mes, dia)
  case string.length(texto) {
    8 -> Ok(Quando(dias * day_ms - offset * 60_000, True, offset))
    _ -> {
      use <- bool_guard(string.slice(texto, 8, 1) != "T")
      use h <- result.try(int.parse(string.slice(texto, 9, 2)))
      use mi <- result.try(int.parse(string.slice(texto, 11, 2)))
      use s <- result.try(int.parse(string.slice(texto, 13, 2)))
      let local = dias * day_ms + h * 3_600_000 + mi * 60_000 + s * 1000
      case string.ends_with(texto, "Z") {
        True -> Ok(Quando(local, False, 0))
        False -> Ok(Quando(local - zona * 60_000, False, zona))
      }
    }
  }
}

fn bool_guard(
  falha: Bool,
  segue: fn() -> Result(Quando, Nil),
) -> Result(Quando, Nil) {
  case falha {
    True -> Error(Nil)
    False -> segue()
  }
}

/// "PT1H30M", "P1D", "P2W" to milliseconds.
fn duracao(texto: String) -> Result(Int, Nil) {
  case string.starts_with(texto, "P") {
    False -> Error(Nil)
    True ->
      duracao_partes(string.to_graphemes(string.drop_start(texto, 1)), "", 0)
  }
}

fn duracao_partes(
  resto: List(String),
  numero: String,
  total: Int,
) -> Result(Int, Nil) {
  case resto {
    [] -> Ok(total)
    ["T", ..r] -> duracao_partes(r, "", total)
    [c, ..r] ->
      case int.parse(c) {
        Ok(_) -> duracao_partes(r, numero <> c, total)
        Error(Nil) -> {
          use n <- result.try(int.parse(numero))
          use unidade <- result.try(case c {
            "W" -> Ok(7 * day_ms)
            "D" -> Ok(day_ms)
            "H" -> Ok(3_600_000)
            "M" -> Ok(60_000)
            "S" -> Ok(1000)
            _ -> Error(Nil)
          })
          duracao_partes(r, "", total + n * unidade)
        }
      }
  }
}

fn excluidas(c: Comp, fusos: Dict(String, Int), offset: Int) -> List(Int) {
  c.props
  |> list.filter(fn(l) { l.nome == "EXDATE" })
  |> list.flat_map(fn(l) {
    let zona = offset_de(l, fusos, offset)
    string.split(l.valor, ",")
    |> list.filter_map(fn(v) {
      instante(v, zona, offset) |> result.map(fn(q) { q.ms })
    })
  })
}

// ---------------------------------------------------------------------------
// Recurrence
// ---------------------------------------------------------------------------

type Regra {
  Regra(
    freq: String,
    intervalo: Int,
    contagem: Option(Int),
    ate: Option(Int),
    dias_semana: List(#(Option(Int), Int)),
    dias_mes: List(Int),
    meses: List(Int),
  )
}

fn regra(texto: String, zona: Int, offset: Int) -> Regra {
  let partes =
    string.split(texto, ";")
    |> list.filter_map(fn(p) {
      string.split_once(p, "=")
      |> result.map(fn(kv) { #(string.uppercase(kv.0), kv.1) })
    })
    |> dict.from_list
  let get = fn(k) { dict.get(partes, k) }
  let inteiros = fn(k) {
    get(k)
    |> result.map(fn(v) { string.split(v, ",") |> list.filter_map(int.parse) })
    |> result.unwrap([])
  }
  Regra(
    freq: get("FREQ") |> result.unwrap("") |> string.uppercase,
    intervalo: get("INTERVAL")
      |> result.try(int.parse)
      |> result.unwrap(1)
      |> int.max(1),
    contagem: get("COUNT") |> result.try(int.parse) |> option.from_result,
    ate: get("UNTIL")
      |> result.try(fn(v) {
        // A date UNTIL is inclusive: the whole day counts.
        instante(v, zona, offset)
        |> result.map(fn(q) {
          case q.dia_inteiro {
            True -> q.ms + day_ms - 1
            False -> q.ms
          }
        })
      })
      |> option.from_result,
    dias_semana: get("BYDAY")
      |> result.map(fn(v) {
        string.split(v, ",") |> list.filter_map(dia_semana)
      })
      |> result.unwrap([]),
    dias_mes: inteiros("BYMONTHDAY"),
    meses: inteiros("BYMONTH"),
  )
}

/// "MO" to #(None, 0); "2TU" to #(Some(2), 1); "-1FR" to #(Some(-1), 4).
fn dia_semana(texto: String) -> Result(#(Option(Int), Int), Nil) {
  let texto = string.uppercase(string.trim(texto))
  let nome = string.slice(texto, string.length(texto) - 2, 2)
  let ordinal = string.drop_end(texto, 2)
  use dia <- result.try(case nome {
    "MO" -> Ok(0)
    "TU" -> Ok(1)
    "WE" -> Ok(2)
    "TH" -> Ok(3)
    "FR" -> Ok(4)
    "SA" -> Ok(5)
    "SU" -> Ok(6)
    _ -> Error(Nil)
  })
  case ordinal {
    "" -> Ok(#(None, dia))
    _ ->
      int.parse(string.replace(ordinal, "+", ""))
      |> result.map(fn(n) { #(Some(n), dia) })
  }
}

/// Monday 0 ... Sunday 6. Day 0 (1970-01-01) was a Thursday.
fn semana(dia: Int) -> Int {
  { { dia + 3 } % 7 + 7 } % 7
}

fn floor_div(a: Int, b: Int) -> Int {
  int.floor_divide(a, b) |> result.unwrap(0)
}

fn dias_no_mes(ano: Int, mes: Int) -> Int {
  let #(a2, m2) = case mes {
    12 -> #(ano + 1, 1)
    _ -> #(ano, mes + 1)
  }
  schedule.days_from_civil(a2, m2, 1) - schedule.days_from_civil(ano, mes, 1)
}

/// The starts of a series, from its first, up to `ate` (exclusive).
fn repeticoes(
  texto: String,
  inicio: Quando,
  offset: Int,
  duracao: Int,
  de: Int,
  ate: Int,
) -> List(Int) {
  let r = regra(texto, inicio.offset, offset)
  // In the event's own wall clock: its day and time of day.
  let local = inicio.ms + inicio.offset * 60_000
  let d0 = floor_div(local, day_ms)
  let hora = local - d0 * day_ms
  let instante_de = fn(dia) { dia * day_ms + hora - inicio.offset * 60_000 }
  case r.freq {
    "DAILY" | "WEEKLY" | "MONTHLY" | "YEARLY" ->
      seguir(r, d0, instante_de, duracao, de, ate, 0, 0, [])
    _ -> [inicio.ms]
  }
}

fn seguir(
  r: Regra,
  d0: Int,
  instante_de: fn(Int) -> Int,
  duracao: Int,
  de: Int,
  ate: Int,
  periodo: Int,
  contados: Int,
  acc: List(Int),
) -> List(Int) {
  case periodo > max_periods {
    True -> list.reverse(acc)
    False -> {
      let dias =
        dias_do_periodo(r, d0, periodo)
        |> list.filter(fn(d) { d >= d0 })
        |> list.filter(fn(d) {
          case r.meses {
            [] -> True
            meses -> {
              let #(_, mes, _) = schedule.civil_from_days(d)
              list.contains(meses, mes)
            }
          }
        })
      case colher(r, dias, instante_de, duracao, de, ate, contados, acc) {
        #(True, _, acc) -> list.reverse(acc)
        #(False, contados, acc) ->
          seguir(
            r,
            d0,
            instante_de,
            duracao,
            de,
            ate,
            periodo + 1,
            contados,
            acc,
          )
      }
    }
  }
}

/// Take a period's days in order; True when the series is over.
fn colher(
  r: Regra,
  dias: List(Int),
  instante_de: fn(Int) -> Int,
  duracao: Int,
  de: Int,
  ate: Int,
  contados: Int,
  acc: List(Int),
) -> #(Bool, Int, List(Int)) {
  case dias {
    [] -> #(False, contados, acc)
    [dia, ..resto] -> {
      let at = instante_de(dia)
      let acabou_contagem = case r.contagem {
        Some(n) -> contados >= n
        None -> False
      }
      let passou = case r.ate {
        Some(limite) -> at > limite
        None -> False
      }
      case acabou_contagem || passou || at >= ate {
        True -> #(True, contados, acc)
        False -> {
          let acc = case at + duracao > de || at >= de {
            True -> [at, ..acc]
            False -> acc
          }
          colher(r, resto, instante_de, duracao, de, ate, contados + 1, acc)
        }
      }
    }
  }
}

fn dias_do_periodo(r: Regra, d0: Int, periodo: Int) -> List(Int) {
  let #(ano0, mes0, dia0) = schedule.civil_from_days(d0)
  let semana_de = fn(dias) {
    list.filter(dias, fn(d) {
      case r.dias_semana {
        [] -> True
        lista -> list.any(lista, fn(w) { w.1 == semana(d) })
      }
    })
  }
  case r.freq {
    "DAILY" -> semana_de([d0 + periodo * r.intervalo])
    "WEEKLY" -> {
      let inicio_semana = d0 - semana(d0) + periodo * r.intervalo * 7
      let dias = case r.dias_semana {
        [] -> [semana(d0)]
        lista -> list.map(lista, fn(w) { w.1 }) |> list.unique
      }
      dias |> list.sort(int.compare) |> list.map(fn(w) { inicio_semana + w })
    }
    "MONTHLY" -> {
      let indice = ano0 * 12 + mes0 - 1 + periodo * r.intervalo
      let ano = floor_div(indice, 12)
      let mes = indice - ano * 12 + 1
      dias_no_mes_por_regra(r, ano, mes, dia0)
    }
    _ -> {
      let ano = ano0 + periodo * r.intervalo
      let meses = case r.meses {
        [] -> [mes0]
        meses -> list.sort(meses, int.compare)
      }
      list.flat_map(meses, fn(mes) {
        case r.dias_mes {
          [] -> valido(ano, mes, dia0)
          dias -> dias_do_mes(ano, mes, dias)
        }
      })
    }
  }
}

fn dias_no_mes_por_regra(r: Regra, ano: Int, mes: Int, dia0: Int) -> List(Int) {
  case r.dias_semana, r.dias_mes {
    [], [] -> valido(ano, mes, dia0)
    [], dias -> dias_do_mes(ano, mes, dias)
    semanas, _ -> {
      let primeiro = schedule.days_from_civil(ano, mes, 1)
      let total = dias_no_mes(ano, mes)
      let todos = intervalo(primeiro, primeiro + total - 1, [])
      list.flat_map(semanas, fn(w) {
        let desses = list.filter(todos, fn(d) { semana(d) == w.1 })
        case w.0 {
          None -> desses
          Some(n) if n > 0 -> list.drop(desses, n - 1) |> list.take(1)
          Some(n) -> list.reverse(desses) |> list.drop(-n - 1) |> list.take(1)
        }
      })
      |> list.unique
      |> list.sort(int.compare)
    }
  }
}

/// Days of the month by number; negative counts from the end.
fn dias_do_mes(ano: Int, mes: Int, dias: List(Int)) -> List(Int) {
  let total = dias_no_mes(ano, mes)
  dias
  |> list.map(fn(d) {
    case d < 0 {
      True -> total + d + 1
      False -> d
    }
  })
  |> list.filter(fn(d) { d >= 1 && d <= total })
  |> list.unique
  |> list.sort(int.compare)
  |> list.map(fn(d) { schedule.days_from_civil(ano, mes, d) })
}

fn valido(ano: Int, mes: Int, dia: Int) -> List(Int) {
  case dia <= dias_no_mes(ano, mes) {
    True -> [schedule.days_from_civil(ano, mes, dia)]
    False -> []
  }
}

/// `de` to `ate`, inclusive.
fn intervalo(de: Int, ate: Int, acc: List(Int)) -> List(Int) {
  case ate < de {
    True -> acc
    False -> intervalo(de, ate - 1, [ate, ..acc])
  }
}
