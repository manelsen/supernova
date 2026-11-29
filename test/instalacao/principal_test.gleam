//// PRD-W, W-05: the summary, the explicit confirmation, and only then the
//// files. Without a yes, nothing is written and nothing starts.

import gleam/erlang/process
import gleam/list
import gleam/string
import gleeunit/should
import supernova/instalacao/conferencia
import supernova/instalacao/perguntas
import supernova/instalacao_main

const answers = ["", "", "chave-boa", "", "tg", "n", "n", "", ""]

fn checks() -> perguntas.Conferir {
  perguntas.Conferir(
    modelo: fn(_, _, _) { Ok(Nil) },
    gemini: fn(_) { Ok(Nil) },
    perplexity: fn(_) { Ok(Nil) },
    telegram: fn(_) { Ok("@bot") },
    discord: fn(_) { Ok("bot") },
  )
}

type Ran {
  Ran(code: Int, out: List(String), files: List(#(String, Bool, String)))
}

fn run(extra: List(String)) -> Ran {
  run_with(extra, fn(_, _, _) { Ok(Nil) })
}

fn run_with(
  extra: List(String),
  fail: fn(String, Bool, String) -> Result(Nil, String),
) -> Ran {
  let inbox = process.new_subject()
  let outbox = process.new_subject()
  let written = process.new_subject()
  list.each(list.append(answers, extra), process.send(inbox, _))
  let io =
    perguntas.Io(
      diga: fn(line) { process.send(outbox, line) },
      pergunte: fn(prompt) {
        process.send(outbox, prompt)
        process.receive(inbox, 0)
      },
    )
  let gravar = fn(name, private, content) {
    process.send(written, #(name, private, content))
    fail(name, private, content)
  }
  let code =
    instalacao_main.executar(
      io,
      checks(),
      perguntas.Maquina(computador: True, vagas: 4, motivo: ""),
      gravar,
    )
  Ran(code, drain(outbox, []), drain(written, []))
}

fn drain(subject, acc) {
  case process.receive(subject, 0) {
    Ok(x) -> drain(subject, [x, ..acc])
    Error(_) -> list.reverse(acc)
  }
}

pub fn a_yes_writes_the_files_test() {
  let ran = run(["s"])
  ran.code |> should.equal(0)
  ran.files
  |> list.map(fn(f) { #(f.0, f.1) })
  |> should.equal([#("supernova.yaml", False), #(".env", True)])
}

pub fn the_summary_comes_before_the_question_test() {
  let ran = run(["s"])
  let text = string.join(ran.out, "\n")
  let assert Ok(#(before, _)) =
    string.split_once(text, "Subir a Supernova agora")
  before |> string.contains("Resumo do que vai ligar:") |> should.be_true
}

pub fn without_a_yes_nothing_is_written_test() {
  ["n", ""]
  |> list.each(fn(answer) {
    let ran = run([answer])
    ran.code |> should.equal(3)
    ran.files |> should.equal([])
    string.join(ran.out, "\n")
    |> string.contains("Nada foi gravado")
    |> should.be_true
  })
}

pub fn the_end_of_the_input_writes_nothing_test() {
  let ran = run([])
  ran.code |> should.equal(1)
  ran.files |> should.equal([])
}

pub fn a_file_that_cannot_be_written_is_an_error_test() {
  let ran = run_with(["s"], fn(_, _, _) { Error("eacces") })
  ran.code |> should.equal(1)
  string.join(ran.out, "\n") |> string.contains("eacces") |> should.be_true
}

pub fn the_machine_comes_from_the_environment_test() {
  instalacao_main.maquina([
    #("SUPERNOVA_INSTALAR_COMPUTADOR", "ligado"),
    #("SUPERNOVA_INSTALAR_VAGAS", "2"),
  ])
  |> should.equal(perguntas.Maquina(computador: True, vagas: 2, motivo: ""))
  instalacao_main.maquina([
    #("SUPERNOVA_INSTALAR_COMPUTADOR", "desligado"),
    #("SUPERNOVA_INSTALAR_MOTIVO", "o gVisor não funcionou"),
  ])
  |> should.equal(perguntas.Maquina(
    computador: False,
    vagas: 0,
    motivo: "o gVisor não funcionou",
  ))
  // Nothing said: off, fail closed.
  instalacao_main.maquina([]).computador |> should.be_false
}

pub fn conferencia_is_used_for_real_keys_test() {
  // The real checks point at the real services.
  conferencia.bases_reais().telegram
  |> should.equal("https://api.telegram.org")
}

// PRD-W, W-07: without questions. The same summary, the same files; the
// yes is INSTALAR_CONFIRMO=sim.

const respostas = [
  #("INSTALAR_PROVEDOR", "gemini"),
  #("INSTALAR_CHAVE", "chave"),
  #("INSTALAR_TELEGRAM", "tg"),
]

fn sem_perguntas(
  ambiente: List(#(String, String)),
  confere: perguntas.Conferir,
) -> Ran {
  let outbox = process.new_subject()
  let written = process.new_subject()
  let io =
    perguntas.Io(diga: fn(line) { process.send(outbox, line) }, pergunte: fn(_) {
      panic as "no question without questions"
    })
  let code =
    instalacao_main.executar_sem_perguntas(
      io,
      confere,
      perguntas.Maquina(computador: True, vagas: 4, motivo: ""),
      ambiente,
      fn(name, private, content) {
        process.send(written, #(name, private, content))
        Ok(Nil)
      },
    )
  Ran(code, drain(outbox, []), drain(written, []))
}

pub fn without_questions_and_with_a_yes_test() {
  let ran =
    sem_perguntas(
      list.append(respostas, [#("INSTALAR_CONFIRMO", "sim")]),
      checks(),
    )
  ran.code |> should.equal(0)
  list.map(ran.files, fn(f) { f.0 }) |> should.equal(["supernova.yaml", ".env"])
  string.join(ran.out, "\n")
  |> string.contains("Resumo do que vai ligar:")
  |> should.be_true
}

pub fn without_questions_nothing_without_the_yes_test() {
  let ran = sem_perguntas(respostas, checks())
  ran.code |> should.equal(3)
  ran.files |> should.equal([])
  string.join(ran.out, "\n")
  |> string.contains("INSTALAR_CONFIRMO=sim")
  |> should.be_true
}

pub fn without_questions_wrong_answers_stop_test() {
  let ran = sem_perguntas([#("INSTALAR_CONFIRMO", "sim")], checks())
  ran.code |> should.equal(1)
  ran.files |> should.equal([])
  string.join(ran.out, "\n")
  |> string.contains("INSTALAR_CHAVE")
  |> should.be_true
}

pub fn without_questions_a_refused_key_stops_test() {
  let refuse =
    perguntas.Conferir(..checks(), telegram: fn(_) {
      Error(conferencia.ChaveRecusada("Unauthorized"))
    })
  let ran =
    sem_perguntas(
      list.append(respostas, [#("INSTALAR_CONFIRMO", "sim")]),
      refuse,
    )
  ran.code |> should.equal(1)
  ran.files |> should.equal([])
}

pub fn the_checks_can_be_turned_off_for_the_smoke_test_test() {
  let refuse =
    perguntas.Conferir(..checks(), telegram: fn(_) {
      Error(conferencia.ChaveRecusada("Unauthorized"))
    })
  let ran =
    sem_perguntas(
      list.append(respostas, [
        #("INSTALAR_CONFIRMO", "sim"),
        #("INSTALAR_CONFERIR", "nao"),
      ]),
      refuse,
    )
  ran.code |> should.equal(0)
  string.join(ran.out, "\n")
  |> string.contains("sem conferir as chaves")
  |> should.be_true
}
