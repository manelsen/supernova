//// The note of the Fênix (PRD Fênix, E2-02; invariant I5): a fall that
//// takes the `main` leaves `fenix/ultima.json`, and the next boot tells the
//// admins once.

import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/casca/fenix.{Queda, Saida, Sigterm}
import supernova/casca/fenix_recado.{Recado}
import test_workspace

/// 2026-12-04 22:15:00 in São Paulo (UTC−3).
const quando = 1_796_433_300_000

const sao_paulo = -180

fn quedas_do_polling() -> List(fenix.Queda) {
  [
    Queda(1, "relogios", "agenda", "child_terminated", "antigo"),
    Queda(2, "telegram", "polling", "child_terminated", "primeiro"),
    Queda(3, "telegram", "polling", "child_terminated", "segundo"),
    Queda(4, "telegram", "polling", "child_terminated", "terceiro"),
    Queda(5, "telegram", "polling", "child_terminated", "quarto"),
    Queda(6, "telegram", "polling", "shutdown", "reached_max_restart_intensity"),
    Queda(7, "canais", "telegram", "child_terminated", "shutdown"),
    Queda(8, "canais", "telegram", "shutdown", "reached_max_restart_intensity"),
    Queda(9, "fenix", "canais", "child_terminated", "shutdown"),
  ]
}

pub fn the_note_names_the_child_that_ran_out_test() {
  fenix_recado.de_quedas(quando, "shutdown", quedas_do_polling())
  |> should.equal(
    Recado(quando: quando, filho: "polling", quedas: 4, motivos: [
      "segundo",
      "terceiro",
      "quarto",
    ]),
  )
}

pub fn without_a_group_that_gave_up_the_last_fall_is_named_test() {
  fenix_recado.de_quedas(quando, "shutdown", [
    Queda(1, "relogios", "agenda", "child_terminated", "a"),
    Queda(2, "relogios", "proativa", "child_terminated", "b"),
  ])
  |> should.equal(
    Recado(quando: quando, filho: "proativa", quedas: 1, motivos: ["b"]),
  )
}

pub fn without_falls_the_note_keeps_the_reason_of_the_exit_test() {
  fenix_recado.de_quedas(quando, "boom", [])
  |> should.equal(
    Recado(
      quando: quando,
      filho: "um processo ligado ao principal",
      quedas: 1,
      motivos: [
        "boom",
      ],
    ),
  )
}

pub fn the_note_survives_the_file_test() {
  let recado =
    Recado(quando: quando, filho: "polling", quedas: 5, motivos: ["a", "b"])

  fenix_recado.decodificar(fenix_recado.codificar(recado))
  |> should.equal(Ok(recado))
}

pub fn what_is_not_a_note_is_refused_test() {
  fenix_recado.decodificar("{\"quando\": \"ontem\"}")
  |> should.equal(Error(Nil))
}

pub fn the_text_is_short_and_in_the_local_hour_test() {
  Recado(quando: quando, filho: "polling", quedas: 5, motivos: [
    "primeiro",
    "telegram rejected the bot token",
  ])
  |> fenix_recado.texto(sao_paulo)
  |> should.equal(
    "Voltei de uma queda às 22:15. O que caiu: polling, 5 vezes. Último motivo: telegram rejected the bot token",
  )
}

pub fn the_text_of_one_fall_test() {
  Recado(quando: quando, filho: "agenda", quedas: 1, motivos: ["boom"])
  |> fenix_recado.texto(0)
  |> should.equal(
    "Voltei de uma queda às 01:15. O que caiu: agenda, 1 vez. Último motivo: boom",
  )
}

pub fn a_fall_that_takes_the_main_leaves_the_file_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")

  fenix_recado.ao_parar(data_dir, Saida(process.self(), "boom"), quando, [])

  fenix_recado.ler(data_dir)
  |> should.equal(
    Some(
      Recado(
        quando: quando,
        filho: "um processo ligado ao principal",
        quedas: 1,
        motivos: [
          "boom",
        ],
      ),
    ),
  )
}

pub fn a_sigterm_leaves_no_file_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")

  fenix_recado.ao_parar(data_dir, Sigterm, quando, quedas_do_polling())

  fenix_recado.ler(data_dir) |> should.equal(None)
}

pub fn the_next_boot_tells_each_admin_once_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")
  let enviados = process.new_subject()
  let enviar = fn(admin, texto) {
    process.send(enviados, #(admin, texto))
    Ok(Nil)
  }
  let recado =
    Recado(quando: quando, filho: "polling", quedas: 5, motivos: ["boom"])
  let assert Ok(Nil) = fenix_recado.gravar(data_dir, recado)

  fenix_recado.avisar(data_dir, ["telegram:1", "discord:2"], sao_paulo, enviar)
  |> should.equal(2)

  let texto = fenix_recado.texto(recado, sao_paulo)
  process.receive(enviados, 0) |> should.equal(Ok(#("telegram:1", texto)))
  process.receive(enviados, 0) |> should.equal(Ok(#("discord:2", texto)))

  // The file went to the archive: a second boot says nothing.
  fenix_recado.ler(data_dir) |> should.equal(None)
  let assert Ok(arquivados) = list_dir(data_dir <> "/fenix/arquivo")
  arquivados |> should.equal(["1796433300000.json"])

  fenix_recado.avisar(data_dir, ["telegram:1", "discord:2"], sao_paulo, enviar)
  |> should.equal(0)
  process.receive(enviados, 0) |> should.equal(Error(Nil))
}

pub fn when_no_send_works_the_file_stays_for_the_next_boot_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")
  let recado =
    Recado(quando: quando, filho: "polling", quedas: 5, motivos: ["boom"])
  let assert Ok(Nil) = fenix_recado.gravar(data_dir, recado)

  fenix_recado.avisar(data_dir, ["telegram:1"], sao_paulo, fn(_, _) {
    Error("channel down")
  })
  |> should.equal(0)

  fenix_recado.ler(data_dir) |> should.equal(Some(recado))

  // The channel works again: the note goes out, once.
  fenix_recado.avisar(data_dir, ["telegram:1"], sao_paulo, fn(_, _) { Ok(Nil) })
  |> should.equal(1)
  fenix_recado.ler(data_dir) |> should.equal(None)
}

pub fn one_send_that_works_is_enough_to_archive_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")
  let assert Ok(Nil) =
    fenix_recado.gravar(
      data_dir,
      Recado(quando: quando, filho: "polling", quedas: 5, motivos: ["boom"]),
    )

  fenix_recado.avisar(
    data_dir,
    ["telegram:1", "discord:2"],
    sao_paulo,
    fn(admin, _) {
      case string.starts_with(admin, "discord") {
        True -> Ok(Nil)
        False -> Error("channel down")
      }
    },
  )
  |> should.equal(1)

  fenix_recado.ler(data_dir) |> should.equal(None)
}

pub fn without_admins_the_file_stays_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")
  let recado =
    Recado(quando: quando, filho: "polling", quedas: 5, motivos: ["boom"])
  let assert Ok(Nil) = fenix_recado.gravar(data_dir, recado)

  fenix_recado.avisar(data_dir, [], sao_paulo, fn(_, _) { Ok(Nil) })
  |> should.equal(0)

  fenix_recado.ler(data_dir) |> should.equal(Some(recado))
}

pub fn without_a_file_nothing_is_sent_test() {
  use data_dir <- test_workspace.with_isolated_workspace("fenix-recado")

  fenix_recado.avisar(data_dir, ["telegram:1"], sao_paulo, fn(_, _) {
    panic as "nothing to send"
  })
  |> should.equal(0)
}

pub fn the_motives_kept_are_the_last_three_test() {
  let recado = fenix_recado.de_quedas(quando, "shutdown", quedas_do_polling())

  list.length(recado.motivos) |> should.equal(3)
}

@external(erlang, "supernova_file_system_ffi", "list_dir")
fn list_dir(path: String) -> Result(List(String), String)
