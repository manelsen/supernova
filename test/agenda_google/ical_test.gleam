//// PRD-G, fase 1 (iCal): the events of a calendar feed in a window, with
//// the recurring ones expanded. Times are epoch ms; the instance's offset
//// is São Paulo's (-180).

import gleam/list
import gleam/string
import gleeunit/should
import supernova/agenda/schedule
import supernova/agenda_google/ical

const sp = -180

fn at(text: String) -> Int {
  let assert Ok(ms) = schedule.parse_local(text, sp)
  ms
}

fn feed(events: List(String)) -> String {
  [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//Google Inc//Google Calendar 70.9054//EN",
    "BEGIN:VTIMEZONE",
    "TZID:America/Sao_Paulo",
    "BEGIN:STANDARD",
    "TZOFFSETFROM:-0300",
    "TZOFFSETTO:-0300",
    "TZNAME:GMT-3",
    "DTSTART:19700101T000000",
    "END:STANDARD",
    "END:VTIMEZONE",
    "BEGIN:VTIMEZONE",
    "TZID:Asia/Tokyo",
    "BEGIN:STANDARD",
    "TZOFFSETFROM:+0900",
    "TZOFFSETTO:+0900",
    "DTSTART:19700101T000000",
    "END:STANDARD",
    "END:VTIMEZONE",
    ..list.append(events, ["END:VCALENDAR"])
  ]
  |> string.join("\r\n")
}

fn event(lines: List(String)) -> String {
  ["BEGIN:VEVENT", ..list.append(lines, ["END:VEVENT"])]
  |> string.join("\r\n")
}

fn titles(text: String, from: String, to: String) -> List(String) {
  ical.eventos(text, at(from), at(to), sp)
  |> list.map(fn(e) { e.titulo })
}

fn starts(text: String, from: String, to: String) -> List(String) {
  ical.eventos(text, at(from), at(to), sp)
  |> list.map(fn(e) { schedule.format_local(e.inicio, sp) })
}

pub fn a_single_event_in_the_window_test() {
  let text =
    feed([
      event([
        "UID:a",
        "DTSTART;TZID=America/Sao_Paulo:20261203T140000",
        "DTEND;TZID=America/Sao_Paulo:20261203T150000",
        "SUMMARY:Reunião\\, com café",
        "LOCATION:Sala 2",
      ]),
    ])
  let assert [e] =
    ical.eventos(text, at("2026-12-01 00:00"), at("2026-12-08 00:00"), sp)
  e.titulo |> should.equal("Reunião, com café")
  e.local |> should.equal("Sala 2")
  e.dia_inteiro |> should.be_false
  e.inicio |> should.equal(at("2026-12-03 14:00"))
  e.fim |> should.equal(at("2026-12-03 15:00"))
  titles(text, "2026-12-04 00:00", "2026-12-08 00:00") |> should.equal([])
}

pub fn utc_and_other_zones_test() {
  let text =
    feed([
      event(["UID:u", "DTSTART:20261203T170000Z", "SUMMARY:Em UTC"]),
      event([
        "UID:t",
        "DTSTART;TZID=Asia/Tokyo:20261204T090000",
        "SUMMARY:Em Tóquio",
      ]),
    ])
  starts(text, "2026-12-01 00:00", "2026-12-08 00:00")
  |> should.equal(["03/12/2026 14:00", "03/12/2026 21:00"])
}

pub fn an_all_day_event_test() {
  let text =
    feed([
      event([
        "UID:f",
        "DTSTART;VALUE=DATE:20261225",
        "DTEND;VALUE=DATE:20261226",
        "SUMMARY:Natal",
      ]),
    ])
  let assert [e] =
    ical.eventos(text, at("2026-12-25 10:00"), at("2026-12-25 11:00"), sp)
  e.dia_inteiro |> should.be_true
  e.inicio |> should.equal(at("2026-12-25 00:00"))
  titles(text, "2026-12-26 00:00", "2026-12-27 00:00") |> should.equal([])
}

pub fn folded_lines_and_alarms_test() {
  let text =
    feed([
      "BEGIN:VEVENT\r\nUID:d\r\nDTSTART:20261203T170000Z\r\nSUMMARY:Um título\r\n  bem longo\r\nBEGIN:VALARM\r\nACTION:DISPLAY\r\nSUMMARY:alarme\r\nEND:VALARM\r\nEND:VEVENT",
    ])
  titles(text, "2026-12-01 00:00", "2026-12-08 00:00")
  |> should.equal(["Um título bem longo"])
}

pub fn a_weekly_event_test() {
  let text =
    feed([
      event([
        "UID:w",
        "DTSTART;TZID=America/Sao_Paulo:20261102T190000",
        "DTEND;TZID=America/Sao_Paulo:20261102T200000",
        "RRULE:FREQ=WEEKLY;BYDAY=MO,WE",
        "SUMMARY:Aula",
      ]),
    ])
  starts(text, "2026-11-30 00:00", "2026-12-07 00:00")
  |> should.equal(["30/11/2026 19:00", "02/12/2026 19:00"])
}

pub fn every_other_week_with_count_test() {
  let text =
    feed([
      event([
        "UID:w2",
        "DTSTART;TZID=America/Sao_Paulo:20261102T190000",
        "RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=3",
        "SUMMARY:Quinzenal",
      ]),
    ])
  starts(text, "2026-11-01 00:00", "2027-01-31 00:00")
  |> should.equal(["02/11/2026 19:00", "16/11/2026 19:00", "30/11/2026 19:00"])
}

pub fn daily_until_and_exdate_test() {
  let text =
    feed([
      event([
        "UID:d",
        "DTSTART:20261201T110000Z",
        "RRULE:FREQ=DAILY;UNTIL=20261204T110000Z",
        "EXDATE:20261202T110000Z",
        "SUMMARY:Remédio",
      ]),
    ])
  starts(text, "2026-11-01 00:00", "2026-12-31 00:00")
  |> should.equal(["01/12/2026 08:00", "03/12/2026 08:00", "04/12/2026 08:00"])
}

pub fn monthly_by_day_of_month_and_by_weekday_test() {
  let text =
    feed([
      event([
        "UID:m1",
        "DTSTART;TZID=America/Sao_Paulo:20260131T090000",
        "RRULE:FREQ=MONTHLY",
        "SUMMARY:Dia 31",
      ]),
      event([
        "UID:m2",
        "DTSTART;TZID=America/Sao_Paulo:20260113T100000",
        "RRULE:FREQ=MONTHLY;BYDAY=2TU",
        "SUMMARY:Segunda terça",
      ]),
      event([
        "UID:m3",
        "DTSTART;TZID=America/Sao_Paulo:20260130T100000",
        "RRULE:FREQ=MONTHLY;BYDAY=-1FR",
        "SUMMARY:Última sexta",
      ]),
    ])
  // February has no 31st; the second Tuesday of February 2026 is the 10th;
  // its last Friday, the 27th.
  starts(text, "2026-02-01 00:00", "2026-03-01 00:00")
  |> should.equal(["10/02/2026 10:00", "27/02/2026 10:00"])
  starts(text, "2026-03-01 00:00", "2026-04-01 00:00")
  |> should.equal(["10/03/2026 10:00", "27/03/2026 10:00", "31/03/2026 09:00"])
}

pub fn yearly_birthday_test() {
  let text =
    feed([
      event([
        "UID:y",
        "DTSTART;VALUE=DATE:20000615",
        "DTEND;VALUE=DATE:20000616",
        "RRULE:FREQ=YEARLY",
        "SUMMARY:Aniversário da Belle",
      ]),
    ])
  titles(text, "2027-06-15 08:00", "2027-06-15 09:00")
  |> should.equal(["Aniversário da Belle"])
}

pub fn a_moved_and_a_cancelled_occurrence_test() {
  let text =
    feed([
      event([
        "UID:r",
        "DTSTART;TZID=America/Sao_Paulo:20261201T090000",
        "RRULE:FREQ=DAILY;COUNT=3",
        "SUMMARY:Terapia",
      ]),
      event([
        "UID:r",
        "RECURRENCE-ID;TZID=America/Sao_Paulo:20261202T090000",
        "DTSTART;TZID=America/Sao_Paulo:20261202T160000",
        "SUMMARY:Terapia (remarcada)",
      ]),
      event([
        "UID:r",
        "RECURRENCE-ID;TZID=America/Sao_Paulo:20261203T090000",
        "DTSTART;TZID=America/Sao_Paulo:20261203T090000",
        "STATUS:CANCELLED",
        "SUMMARY:Terapia",
      ]),
    ])
  ical.eventos(text, at("2026-12-01 00:00"), at("2026-12-08 00:00"), sp)
  |> list.map(fn(e) { #(schedule.format_local(e.inicio, sp), e.titulo) })
  |> should.equal([
    #("01/12/2026 09:00", "Terapia"),
    #("02/12/2026 16:00", "Terapia (remarcada)"),
  ])
}

pub fn an_event_still_going_on_test() {
  let text =
    feed([
      event([
        "UID:v",
        "DTSTART;VALUE=DATE:20261128",
        "DTEND;VALUE=DATE:20261203",
        "SUMMARY:Viagem",
      ]),
    ])
  titles(text, "2026-12-01 00:00", "2026-12-02 00:00")
  |> should.equal(["Viagem"])
}

pub fn not_a_calendar_test() {
  ical.eventos("<html>oops</html>", 0, at("2030-01-01 00:00"), sp)
  |> should.equal([])
}
