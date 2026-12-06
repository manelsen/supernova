//// PRD-G, fase 1 (iCal): the secret address, recognised in a message,
//// kept sealed, taken out of what is stored; the commands; and the tool,
//// with the download injected (no network).

import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/agenda/schedule
import supernova/agenda_google/comando
import supernova/self/agenda_google
import supernova/tools/agenda_google as tool
import test_workspace

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read(path: String) -> Result(String, String)

const endereco =
  "https://calendar.google.com/calendar/ical/belle%40gmail.com/private-0123456789abcdef0123456789abcdef/basic.ics"

const sp = -180

pub fn the_address_is_recognised_test() {
  agenda_google.reconhecer(endereco) |> should.equal(Some(endereco))
  agenda_google.reconhecer("olha: <" <> endereco <> ">.")
  |> should.equal(Some(endereco))
  agenda_google.reconhecer(
    "https://calendar.google.com/calendar/ical/x/public/basic.ics",
  )
  |> should.be_some
  // Not the secret address.
  agenda_google.reconhecer("https://calendar.google.com/calendar/u/0/r")
  |> should.equal(None)
  agenda_google.reconhecer(
    "https://calendar.google.com/calendar/ical/x/private-/basic.ics",
  )
  |> should.equal(None)
  agenda_google.reconhecer(
    "https://evil.example/calendar/ical/x/public/basic.ics",
  )
  |> should.equal(None)
}

pub fn the_address_is_taken_out_of_a_message_test() {
  let texto = agenda_google.ocultar("minha agenda: " <> endereco <> " valeu")
  texto |> string.contains("private-") |> should.be_false
  texto |> should.equal("minha agenda: " <> agenda_google.omitido <> " valeu")
  agenda_google.ocultar("nada aqui") |> should.equal("nada aqui")
  // A malformed one may still hold the secret: taken out too.
  agenda_google.ocultar(
    "https://calendar.google.com/calendar/ical/x/private-abc/basic.icz",
  )
  |> should.equal(agenda_google.omitido)
  // Glued to what comes before it, quoted, or without a scheme: still out.
  agenda_google.ocultar("agenda:" <> endereco <> " ok")
  |> should.equal("agenda:" <> agenda_google.omitido <> " ok")
  agenda_google.ocultar("'" <> endereco <> "'")
  |> should.equal("'" <> agenda_google.omitido <> "'")
  agenda_google.ocultar("`" <> endereco <> "`")
  |> should.equal("`" <> agenda_google.omitido <> "`")
  agenda_google.ocultar("[" <> endereco <> "]")
  |> should.equal("[" <> agenda_google.omitido <> "]")
  agenda_google.ocultar("aqui:\u{00A0}" <> endereco)
  |> should.equal("aqui:\u{00A0}" <> agenda_google.omitido)
  agenda_google.ocultar(string.drop_start(endereco, string.length("https://")))
  |> should.equal(agenda_google.omitido)
  agenda_google.ocultar("http://" <> string.drop_start(endereco, 8))
  |> should.equal(agenda_google.omitido)
  // Two in one message, and a query string after one.
  agenda_google.ocultar(endereco <> "?x=1 e " <> endereco)
  |> should.equal(agenda_google.omitido <> "?x=1 e " <> agenda_google.omitido)
  // Whatever is detected is taken out.
  let colado = "minha agenda:" <> endereco
  agenda_google.parece_endereco(colado) |> should.be_true
  agenda_google.ocultar(colado)
  |> string.contains("private-")
  |> should.be_false
}

pub fn the_address_is_recognised_glued_test() {
  agenda_google.reconhecer("agenda:" <> endereco)
  |> should.equal(Some(endereco))
  agenda_google.reconhecer("'" <> endereco <> "'")
  |> should.equal(Some(endereco))
  agenda_google.reconhecer(string.drop_start(endereco, 8))
  |> should.equal(Some(endereco))
  comando.parse("minha agenda:" <> endereco)
  |> should.equal(Some(comando.Guardar(endereco)))
}

pub fn the_address_is_kept_sealed_test() {
  test_workspace.with_isolated_workspace("agenda_google", fn(dir) {
    agenda_google.endereco(dir, "sim:belle", "chave") |> should.equal(Ok(None))
    let assert Ok(Nil) =
      agenda_google.guardar(dir, "sim:belle", "chave", endereco)
    let assert Ok(texto) = read(agenda_google.path(dir, "sim:belle"))
    texto |> string.contains("private-") |> should.be_false
    agenda_google.endereco(dir, "sim:belle", "chave")
    |> should.equal(Ok(Some(endereco)))
    // Another person has none.
    agenda_google.endereco(dir, "sim:ana", "chave") |> should.equal(Ok(None))
    // Another key cannot open it.
    agenda_google.endereco(dir, "sim:belle", "outra") |> should.be_error
    agenda_google.apagar(dir, "sim:belle") |> should.equal(Ok(True))
    agenda_google.apagar(dir, "sim:belle") |> should.equal(Ok(False))
    agenda_google.endereco(dir, "sim:belle", "chave") |> should.equal(Ok(None))
  })
}

pub fn the_commands_test() {
  comando.parse("/conectar agenda")
  |> should.equal(Some(comando.Explicar(errado: False)))
  comando.parse("/conectar")
  |> should.equal(Some(comando.Explicar(errado: False)))
  comando.parse("/conectar agenda " <> endereco)
  |> should.equal(Some(comando.Guardar(endereco)))
  comando.parse(endereco) |> should.equal(Some(comando.Guardar(endereco)))
  comando.parse("/conectar agenda https://calendar.google.com/calendar/u/0/r")
  |> should.equal(Some(comando.Explicar(errado: True)))
  comando.parse("/desconectar agenda")
  |> should.equal(Some(comando.Desconectar))
  comando.parse("o que eu tenho amanhã?") |> should.equal(None)
  // Pasted, but malformed: the code answers, not the model.
  comando.parse(
    "https://calendar.google.com/calendar/ical/x/private-abc/basic.icz",
  )
  |> should.equal(Some(comando.Explicar(errado: True)))
  comando.parse("/conectar google") |> should.equal(None)
}

fn feed() -> String {
  [
    "BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:a",
    "DTSTART;TZID=America/Sao_Paulo:20261201T140000",
    "DTEND;TZID=America/Sao_Paulo:20261201T150000", "SUMMARY:Fisioterapia",
    "LOCATION:Clínica", "END:VEVENT", "BEGIN:VEVENT", "UID:b",
    "DTSTART;VALUE=DATE:20261203", "DTEND;VALUE=DATE:20261204",
    "SUMMARY:Feriado", "END:VEVENT", "END:VCALENDAR",
  ]
  |> string.join("\r\n")
}

fn now() -> Int {
  let assert Ok(ms) = schedule.parse_local("2026-11-30 10:00", sp)
  ms
}

fn run(dir: String, args: String, get) {
  tool.execute_for(dir, "sim:belle", "chave", now(), sp, args, get)
}

pub fn the_tool_lists_the_week_test() {
  test_workspace.with_isolated_workspace("agenda_google", fn(dir) {
    let assert Ok(Nil) =
      agenda_google.guardar(dir, "sim:belle", "chave", endereco)
    let get = fn(url, max) {
      url |> should.equal(endereco)
      max |> should.equal(tool.max_bytes)
      Ok(#(200, <<feed():utf8>>))
    }
    let assert Ok(texto) = run(dir, "{}", get)
    texto
    |> should.equal(
      tool.header
      <> "\nDe 30/11/2026 a 06/12/2026 (horário local).\nterça-feira, 01/12/2026\n- 14:00 a 15:00: Fisioterapia (Clínica)\nquinta-feira, 03/12/2026\n- dia inteiro: Feriado",
    )
    // The address never comes back to the model.
    texto |> string.contains("private-") |> should.be_false
    let assert Ok(um_dia) = run(dir, "{\"de\":\"2026-12-03\",\"dias\":1}", get)
    um_dia |> string.contains("Fisioterapia") |> should.be_false
    um_dia |> string.contains("Feriado") |> should.be_true
    let assert Ok(vazio) =
      run(dir, "{\"de\":\"2026-12-10\",\"dias\":\"2\"}", get)
    vazio |> string.contains("Nenhum evento.") |> should.be_true
  })
}

pub fn the_tool_without_a_calendar_test() {
  test_workspace.with_isolated_workspace("agenda_google", fn(dir) {
    let get = fn(_, _) { panic as "no download without an address" }
    let assert Error(texto) = run(dir, "{}", get)
    texto |> string.contains("/conectar agenda") |> should.be_true
  })
}

pub fn the_tool_when_google_refuses_test() {
  test_workspace.with_isolated_workspace("agenda_google", fn(dir) {
    let assert Ok(Nil) =
      agenda_google.guardar(dir, "sim:belle", "chave", endereco)
    let assert Error(texto) = run(dir, "{}", fn(_, _) { Ok(#(404, <<>>)) })
    texto |> string.contains("redefinido") |> should.be_true
    let assert Error(texto) = run(dir, "{}", fn(_, _) { Error(tool.Network) })
    texto |> string.contains("Google") |> should.be_true
    let assert Error(texto) =
      run(dir, "{}", fn(_, _) { Ok(#(200, <<"<html></html>":utf8>>)) })
    texto |> string.contains("não devolveu uma agenda") |> should.be_true
    let assert Error(_) =
      run(dir, "{\"de\":\"amanhã\"}", fn(_, _) { Error(tool.Network) })
  })
}
