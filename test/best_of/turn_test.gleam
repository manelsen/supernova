//// O turno com três candidatos (docs/prd/PRD-best-of-3.md, E3): as três
//// gerações em paralelo com o mesmo prompt, o julgamento de cada uma, e só as
//// ferramentas do vencedor. Provedor falso, decisor falso, ledger falso: nada
//// aqui toca a rede.

import gleam/erlang/process
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/best_of/types as best_of_types
import supernova/casca/closed_group_global
import supernova/core/executor
import supernova/decision/pure as decision_pure
import supernova/decision/types as decision
import supernova/llm/provider
import supernova/metrics/actor as metrics_actor
import supernova/metrics/global as metrics_global

const faults = [
  "false_action",
  "invented_fact",
  "swapped_detail",
  "invented_mechanic",
  "bad_size_or_tone",
]

/// The fidelity answers with one probability for every fault, so the risk of a
/// candidate is deterministic: 0 is a clean answer, 1 is every fault at once.
fn answers_body(probability: Float) -> String {
  let entries =
    list.map(faults, fn(key) {
      "\"" <> key <> "\":{\"noul\":" <> float.to_string(probability) <> "}"
    })
  "{\"answers\":{"
  <> string.join(entries, ",")
  <> "},\"usage\":{\"input_tokens\":320}}"
}

fn mock_config() -> provider.ProviderConfig {
  provider.ProviderConfig(
    thinking_level: None,
    name: "mock",
    api_key: None,
    base_url: None,
    default_model: "mock-model",
  )
}

fn settings(transport: decision.Transport) -> best_of_types.Settings {
  best_of_types.Settings(
    decider: decision_pure.endpoint(decision.Perplexity, "chave-principal"),
    reserve: Some(decision_pure.endpoint(decision.Gemini, "chave-reserva")),
    transport: transport,
    candidates: 3,
    margin: 0.15,
    generation_timeout_ms: 5000,
    decision_timeout_ms: 5000,
  )
}

/// Publish the settings for the body and forget them after: the executor reads
/// them from the environment the boot publishes.
fn with_best_of(settings: best_of_types.Settings, body: fn() -> a) -> a {
  closed_group_global.set_best_of(settings)
  let result = body()
  closed_group_global.clear_best_of()
  result
}

fn drain(subject: process.Subject(a), acc: List(a)) -> List(a) {
  case process.receive(subject, 0) {
    Ok(value) -> drain(subject, [value, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

/// A decider that sees `winner` in the judged text and calls it clean, giving
/// every other candidate the same, worse, probability. Every request body goes
/// back through `seen`, so a test counts the calls and reads what was judged.
fn judging(
  winner: String,
  seen: process.Subject(String),
) -> decision.Transport {
  fn(_url, _headers, body) {
    process.send(seen, body)
    case string.contains(body, winner) {
      True -> Ok(#(200, answers_body(0.0)))
      False -> Ok(#(200, answers_body(0.5)))
    }
  }
}

fn turn(
  content: String,
  transport: decision.Transport,
) -> Result(provider.ChatResponse, executor.ExecutorError) {
  with_best_of(settings(transport), fn() {
    executor.run_with_context(
      [provider.user_message(content)],
      mock_config(),
      [],
      executor.empty_run_context(),
      ambiente: closed_group_global.ambiente(),
    )
  })
}

pub fn the_turn_delivers_the_candidate_the_decider_chose_test() {
  let seen = process.new_subject()
  let assert Ok(response) =
    turn(
      "[mock-candidatos:t1] conte uma história",
      judging("candidato 2", seen),
    )
  // Three different answers to the same prompt, and the second was judged the
  // one of least risk: its text is what the person receives.
  response.content |> should.equal("candidato 2")
  // One judging call per candidate (D7): three isolated judgements, never a
  // single prompt carrying all of them.
  let judged = drain(seen, [])
  judged |> list.length |> should.equal(3)
  list.each(judged, fn(body) {
    should.be_true(string.contains(body, "candidato"))
  })
}

pub fn a_candidate_that_fails_leaves_the_others_to_compete_test() {
  let seen = process.new_subject()
  let assert Ok(response) =
    turn(
      "[mock-candidatos-falha:t2] conte uma história",
      judging("candidato 2", seen),
    )
  // The first generation failed and did not end the turn: the other two still
  // competed, and the winner is delivered.
  response.content |> should.equal("candidato 2")
  drain(seen, []) |> list.length |> should.equal(2)
}

pub fn only_the_winners_tools_run_test() {
  let seen = process.new_subject()
  let ran = process.new_subject()
  let invoke = fn(name: String, _arguments: String) -> Result(String, String) {
    process.send(ran, name)
    Ok("feito")
  }
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      invoke_tool: Some(invoke),
    )
  let tools =
    list.map([1, 2, 3], fn(index) {
      provider.new_tool(
        name: "teste_" <> int.to_string(index),
        description: "a ferramenta da candidata",
        parameters: [],
      )
    })
  let assert Ok(response) =
    with_best_of(settings(judging("candidato 2", seen)), fn() {
      executor.run_with_context(
        [
          provider.user_message(
            "[mock-candidatos-ferramenta:t3] conte uma história",
          ),
        ],
        mock_config(),
        tools,
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  // Each candidate asked for its own tool; only the winner's ran (D4), so the
  // effects never multiply by three.
  drain(ran, []) |> should.equal(["teste_2"])
  // And what each one proposed to do was judged with it: the calls travel
  // inside the judged text, as data.
  let judged = drain(seen, [])
  judged
  |> list.any(string.contains(_, "[ferramenta] teste_3"))
  |> should.be_true()
  response.content |> should.equal("pronto")
}

pub fn a_principal_that_fails_hands_every_judgement_to_the_reserve_test() {
  let seen = process.new_subject()
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)
  // The principal refuses to judge the third candidate, and the reserve
  // answers every question: the turn still chooses (D9).
  let transport = fn(
    url: String,
    _headers: List(#(String, String)),
    body: String,
  ) {
    process.send(seen, url)
    case
      string.contains(url, "perplexity") && string.contains(body, "candidato 3")
    {
      True -> Ok(#(500, "{\"error\":\"indisponível\"}"))
      False ->
        case string.contains(body, "candidato 2") {
          True -> Ok(#(200, answers_body(0.0)))
          False -> Ok(#(200, answers_body(0.5)))
        }
    }
  }
  let assert Ok(response) =
    turn("[mock-candidatos:t4] conte uma história", transport)
  response.content |> should.equal("candidato 2")
  // The reserve re-judged all three, and every one of its calls went to its own
  // provider: no score of the principal mixed in.
  drain(seen, [])
  |> list.filter(string.contains(_, "generativelanguage"))
  |> list.length
  |> should.equal(3)
  let exposed = metrics_actor.get_metrics(metrics)
  // The failure is counted against the principal, and the turn still counts as
  // chosen (PRD-D9).
  exposed
  |> string.contains("best_of_decider_failed_total{decisor=\"principal\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("best_of_turns_total{outcome=\"chosen\"} 1")
  |> should.be_true()
  metrics_global.clear_metrics()
}

pub fn both_deciders_failing_deliver_no_candidate_test() {
  let refusing = fn(
    _url: String,
    _headers: List(#(String, String)),
    _body: String,
  ) {
    Ok(#(503, "{\"error\":\"fora do ar\"}"))
  }
  let result = turn("[mock-candidatos:t5] conte uma história", refusing)
  // Nothing was judged, so nothing is delivered: an explicit error instead of
  // an unjudged answer (D9).
  case result {
    Ok(_) -> should.fail()
    Error(executor.LLMError(provider.APIError(502, message))) ->
      string.contains(message, "ninguém julgou") |> should.be_true()
    Error(_) -> should.fail()
  }
}

pub fn every_generation_and_every_decision_is_admitted_test() {
  let admitted = process.new_subject()
  let admit = fn(
    call_id: String,
    _provider: String,
    _model: String,
    _tokens: Int,
  ) -> Result(Nil, String) {
    process.send(admitted, call_id)
    Ok(Nil)
  }
  let context =
    executor.RunContext(..executor.empty_run_context(), admit_llm: Some(admit))
  let seen = process.new_subject()
  let assert Ok(_) =
    with_best_of(settings(judging("candidato 2", seen)), fn() {
      executor.run_with_context(
        [provider.user_message("[mock-candidatos:t6] conte uma história")],
        mock_config(),
        [],
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  let call_ids = drain(admitted, [])
  // Three generations, each with its own call id, and one decision call per
  // candidate: every one of them went through the ledger (D5). Without
  // admission the call does not happen.
  call_ids
  |> list.filter(string.contains(_, ":b"))
  |> list.length
  |> should.equal(3)
  call_ids
  |> list.filter(string.contains(_, ":d"))
  |> list.length
  |> should.equal(3)
}

/// Not one candidate came back: the turn has nothing to deliver, and it is
/// counted as its own outcome — a failed turn reported as `single` would look
/// like a saved one in the E4 comparison.
pub fn a_turn_without_any_candidate_is_its_own_outcome_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)
  let refusing = fn(
    _url: String,
    _headers: List(#(String, String)),
    _body: String,
  ) {
    Ok(#(200, answers_body(0.0)))
  }
  // `[mock-400]` makes every generation fail, so no judgement is ever asked.
  let result =
    turn("[mock-candidatos:t7] [mock-400] conte uma história", refusing)
  case result {
    Ok(_) -> should.fail()
    Error(_) -> {
      metrics_actor.get_metrics(metrics)
      |> string.contains("best_of_turns_total{outcome=\"no_candidate\"} 1")
      |> should.be_true()
    }
  }
  metrics_global.clear_metrics()
}

/// A generation the deadline cut leaves an admission open. The turn releases
/// it by the id it was admitted under, once per generation, and charges
/// nothing: the provider may have billed it, and a call we gave up on is not
/// one we can price.
pub fn a_generation_cut_by_the_deadline_is_released_test() {
  let released = process.new_subject()
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      on_llm_failure: Some(fn(call_id) { process.send(released, call_id) }),
    )
  let settings =
    best_of_types.Settings(
      ..settings(judging("candidato 2", process.new_subject())),
      generation_timeout_ms: 80,
    )
  // The mock sleeps on `[mock-delay-ms=N]`, so all three arrive after the
  // deadline: they are cut, and each one is released.
  let result =
    with_best_of(settings, fn() {
      executor.run_with_context(
        [
          provider.user_message(
            "[mock-candidatos:t8] [mock-delay-ms=4000] conte",
          ),
        ],
        mock_config(),
        [],
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  result |> should.be_error()
  // One release per generation, by the id it was admitted under and by no
  // other: `:b1`, `:b2` and `:b3`, once each.
  let suffixes =
    drain(released, [])
    |> list.map(fn(call_id) { string.split(call_id, ":") |> list.last })
  suffixes
  |> list.map(fn(suffix) {
    case suffix {
      Ok(value) -> value
      Error(_) -> "?"
    }
  })
  |> list.sort(string.compare)
  |> should.equal(["b1", "b2", "b3"])
}

/// A generation that crashes answers with its failure instead of holding the
/// turn: a worker that dies silently would keep everyone waiting for the whole
/// deadline.
pub fn a_generation_that_crashes_does_not_hold_the_turn_test() {
  let started = monotonic_ms()
  let result =
    turn(
      "[mock-candidatos:t9] [mock-crash] conte uma história",
      judging("candidato 2", process.new_subject()),
    )
  let elapsed = monotonic_ms() - started
  case result {
    Ok(_) -> should.fail()
    Error(executor.LLMError(provider.NetworkError(message))) ->
      string.contains(message, "caiu") |> should.be_true()
    Error(_) -> should.fail()
  }
  // Nowhere near the 5 s deadline of `settings`: the crash came back at once.
  { elapsed < 2000 } |> should.be_true()
}

/// A turn whose three generations the ledger refused is a denial, not a bad
/// network: the call never happened, and whoever reads the error must be able
/// to tell the two apart.
pub fn a_turn_the_ledger_refused_is_a_denial_test() {
  let admit = fn(
    _call_id: String,
    _provider: String,
    _model: String,
    _tokens: Int,
  ) -> Result(Nil, String) {
    Error("orçamento da hora estourado")
  }
  let context =
    executor.RunContext(..executor.empty_run_context(), admit_llm: Some(admit))
  let result =
    with_best_of(settings(judging("candidato 2", process.new_subject())), fn() {
      executor.run_with_context(
        [provider.user_message("[mock-candidatos:t10] conte uma história")],
        mock_config(),
        [],
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  case result {
    Ok(_) -> should.fail()
    Error(executor.PolicyDenied(message)) ->
      string.contains(message, "orçamento") |> should.be_true()
    Error(_) -> should.fail()
  }
}

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn monotonic_ms() -> Int

/// A provider that failed (a missing key, a bad endpoint) is not a denial: the
/// call was attempted, and the turn must not report a misconfiguration as a
/// budget refusal. Only admission can refuse a call.
pub fn a_failed_provider_is_not_a_denial_test() {
  let broken =
    provider.ProviderConfig(
      thinking_level: None,
      name: "openai",
      api_key: None,
      base_url: None,
      default_model: "gpt-inexistente",
    )
  let result =
    with_best_of(settings(judging("candidato 2", process.new_subject())), fn() {
      executor.run_with_context(
        [provider.user_message("[mock-candidatos:t11] conte uma história")],
        broken,
        [],
        executor.empty_run_context(),
        ambiente: closed_group_global.ambiente(),
      )
    })
  case result {
    Ok(_) -> should.fail()
    Error(executor.PolicyDenied(_)) -> should.fail()
    // A failed provider, with the reasons it gave — never a denial.
    Error(executor.LLMError(provider.NetworkError(message))) ->
      string.contains(message, "nenhum candidato voltou") |> should.be_true()
    Error(executor.LLMError(_)) -> should.fail()
    Error(_) -> should.fail()
  }
}

/// The budget can run out between the generations and the judgements: when the
/// ledger refuses every judgement, the turn is a denial, not a bad gateway, and
/// no candidate is delivered unjudged.
pub fn a_judgement_the_ledger_refused_is_a_denial_test() {
  let admit = fn(
    call_id: String,
    _provider: String,
    _model: String,
    _tokens: Int,
  ) -> Result(Nil, String) {
    case string.contains(call_id, ":d") {
      True -> Error("orçamento acabou no julgamento")
      False -> Ok(Nil)
    }
  }
  let context =
    executor.RunContext(..executor.empty_run_context(), admit_llm: Some(admit))
  let result =
    with_best_of(settings(judging("candidato 2", process.new_subject())), fn() {
      executor.run_with_context(
        [provider.user_message("[mock-candidatos:t12] conte uma história")],
        mock_config(),
        [],
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  case result {
    Ok(_) -> should.fail()
    Error(executor.PolicyDenied(message)) ->
      string.contains(message, "orçamento acabou") |> should.be_true()
    Error(_) -> should.fail()
  }
}

// ============================================================================
// E4-04: só o vencedor age (D4), e a prova fica no painel
// ============================================================================

/// A pergunta que a E4-04 responde não é "o vencedor agiu?", é "os outros não
/// agiram?" — e a diferença entre as duas precisa ser observável num turno
/// real, não só num teste. As três candidatas pedem ferramentas diferentes; a
/// segunda vence. Só a dela executa, e as duas propostas que morreram ficam
/// contadas, com o nome de cada ferramenta, para que a afirmação "os perdedores
/// não agiram" seja lida no painel em vez de acreditada.
pub fn the_losers_tool_calls_never_run_and_are_counted_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)
  let ran = process.new_subject()
  let seen = process.new_subject()
  let invoke = fn(name: String, _arguments: String) -> Result(String, String) {
    process.send(ran, name)
    Ok("feito")
  }
  let tools =
    list.map([1, 2, 3], fn(index) {
      provider.new_tool(
        name: "teste_" <> int.to_string(index),
        description: "a ferramenta da candidata",
        parameters: [],
      )
    })
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      invoke_tool: Some(invoke),
    )
  let result =
    with_best_of(settings(judging("candidato 2", seen)), fn() {
      executor.run_with_context(
        [
          provider.user_message(
            "[mock-candidatos-ferramenta:t40] faça o de sempre",
          ),
        ],
        mock_config(),
        tools,
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })

  // Tudo o que a execução deixou é lido e o registro global é limpo antes da
  // primeira asserção: um `should` que falhe interrompe o teste ali, e deixar o
  // painel apontando para o ator deste teste faria os seguintes lerem lixo —
  // uma cascata de falhas que esconde a primeira.
  let exposed = metrics_actor.get_metrics(metrics)
  let tools_that_ran = drain(ran, [])
  metrics_global.clear_metrics()

  let assert Ok(response) = result
  response.content |> should.equal("pronto")

  // A única ferramenta que rodou é a da vencedora.
  tools_that_ran |> should.equal(["teste_2"])

  // E as das duas que perderam ficam no painel: propostas, não execuções.
  exposed
  |> string.contains("best_of_discarded_tool_calls_total{tool=\"teste_1\"} 1")
  |> should.be_true()
  exposed
  |> string.contains("best_of_discarded_tool_calls_total{tool=\"teste_3\"} 1")
  |> should.be_true()
  // A da vencedora não é descartada: se aparecesse aqui, o painel diria que a
  // ferramenta que rodou também foi jogada fora.
  exposed
  |> string.contains("best_of_discarded_tool_calls_total{tool=\"teste_2\"}")
  |> should.be_false()
}

/// O contrário também tem de valer: quando nenhuma perdedora propõe
/// ferramenta, não há o que descartar. Se o contador subisse só por existir
/// perdedora, o painel diria que uma ação foi jogada fora quando nenhuma foi
/// proposta, e o número deixaria de provar qualquer coisa.
pub fn a_loser_that_proposes_no_tool_discards_nothing_test() {
  let assert Ok(metrics) = metrics_actor.start()
  metrics_global.set_metrics(metrics)
  let ran = process.new_subject()
  let invoke = fn(name: String, _arguments: String) -> Result(String, String) {
    process.send(ran, name)
    Ok("feito")
  }
  let context =
    executor.RunContext(
      ..executor.empty_run_context(),
      invoke_tool: Some(invoke),
    )
  let tools = [
    provider.new_tool(
      name: "teste_2",
      description: "a ferramenta da candidata",
      parameters: [],
    ),
  ]
  // Sem `-ferramenta`, nenhuma das três propõe nada: há disputa e há perdedoras,
  // mas nenhuma ação foi pedida.
  let result =
    with_best_of(settings(judging("candidato 2", process.new_subject())), fn() {
      executor.run_with_context(
        [provider.user_message("[mock-candidatos:t41] faça o de sempre")],
        mock_config(),
        tools,
        context,
        ambiente: closed_group_global.ambiente(),
      )
    })
  let exposed = metrics_actor.get_metrics(metrics)
  metrics_global.clear_metrics()

  let assert Ok(_) = result
  exposed
  |> string.contains("best_of_discarded_tool_calls_total")
  |> should.be_false()
}
