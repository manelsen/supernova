//// lembrar (PRD-M, 6.4): excerpts in compact form, a short list by vector
//// and by words, the tone from the general probability, the excerpts word
//// for word, the index kept next to the conversations and gone with
//// /esquecer, only the caller's conversations, and every failure turned
//// into a pointer to buscar_conversa.

import exception
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit/should
import supernova/core/session/history_store.{HistoryStore, StoredMessage}
import supernova/memory/decision
import supernova/memory/recall
import supernova/memory/runtime
import supernova/tools/buscar_conversa
import test_workspace

// 2026-11-26 12:00 UTC, in milliseconds.
const base = 1_795_694_400_000

const minute = 60_000

const day = 86_400_000

fn with_dir(body: fn(String) -> a) -> a {
  let dir = test_workspace.create_temp_dir("recall")
  use <- exception.defer(fn() { test_workspace.remove_dir_recursive(dir) })
  body(dir)
}

fn say(dir: String, session: String, messages: List(#(String, String, Int))) {
  let store = HistoryStore(data_dir: dir, limit: 100)
  let stored =
    list.map(messages, fn(m) {
      StoredMessage(role: m.0, content: m.1, at: base + m.2 * minute)
    })
  let assert Ok(Nil) = history_store.append(store, session, stored)
  Nil
}

/// Twelve filler exchanges, then the heart doctor, in another chat.
fn seed(dir: String) {
  say(
    dir,
    "telegram:42:42",
    int.range(0, 24, [], list.prepend)
      |> list.reverse
      |> list.map(fn(i) {
        case i % 2 {
          0 -> #("user", "fiz bolo de fubá hoje", i)
          _ -> #("assistant", "Que delícia!", i)
        }
      }),
  )
  say(dir, "telegram:-100:42", [
    #("user", "levei minha mãe no cardiologista", 30),
    #("assistant", "Como foi?", 31),
    #("user", "é o dr. Otávio Lacerda", 32),
  ])
}

/// Vectors by topic. The doctor starts a new excerpt in a different chat.
fn fake(general: Float, calls: process.Subject(String)) -> decision.Transport {
  fn(url, _headers, body) {
    case url == decision.embed_url(decision.Gemini) {
      True -> {
        let kind = case string.contains(body, "RETRIEVAL_QUERY") {
          True -> "query"
          False -> "document"
        }
        process.send(calls, kind)
        let v = case string.contains(body, "cardiolog") {
          True -> "[1,0]"
          False -> "[0,1]"
        }
        Ok(#(200, "{\"embedding\":{\"values\":" <> v <> "}}"))
      }
      False -> {
        process.send(calls, "decide")
        Ok(#(
          200,
          "{\"answers\":{\"falado\":{\"noul\":"
            <> float_json(general)
            <> "},\"t4\":{\"noul\":0.9},\"t1\":{\"noul\":0.05}},\"usage\":{\"total_input_tokens\":700}}",
        ))
      }
    }
  }
}

fn float_json(f: Float) -> String {
  let cents = { f *. 100.0 } |> float_round
  "0." <> string.pad_start(int.to_string(cents), 2, "0")
}

@external(erlang, "erlang", "round")
fn float_round(f: Float) -> Int

fn settings(transport: decision.Transport) -> runtime.Settings {
  runtime.Settings(
    transport: transport,
    endpoint: decision.endpoint(decision.Gemini, "k"),
    thresholds: runtime.default_thresholds(decision.Gemini),
    temporal: False,
    gate_timeout_ms: 2000,
    recall_timeout_ms: 5000,
    admit: runtime.no_ledger,
  )
}

fn drain(calls: process.Subject(String), acc: List(String)) -> List(String) {
  case process.receive(calls, 0) {
    Ok(kind) -> drain(calls, [kind, ..acc])
    Error(Nil) -> list.reverse(acc)
  }
}

pub fn compact_text_says_the_date_once_and_who_spoke_test() {
  let excerpt =
    recall.Excerpt(index: 4, messages: [
      StoredMessage(role: "user", content: "oi\ntudo bem?", at: base),
      StoredMessage(role: "assistant", content: "Tudo!", at: base + minute),
      StoredMessage(role: "user", content: "e amanhã?", at: base + day),
    ])
  recall.compact_text(excerpt, -180)
  |> should.equal(
    "### Trecho 5, 26/11/2026\nP: oi tudo bem?\nA: Tudo!\n(27/11/2026)\nP: e amanhã?",
  )
  recall.full_text(excerpt, -180)
  |> string.starts_with(
    "### Trecho 5\n[26/11/2026 09:00] pessoa: oi tudo bem?\n[26/11/2026 09:01] você: Tudo!",
  )
  |> should.be_true()
}

pub fn words_fold_cut_and_skip_the_commonest_test() {
  recall.words("Qual o nome do CARDIOLOGISTA da minha mãe?")
  |> should.equal(["nome", "cardi"])
  recall.words("consultas e consulta") |> should.equal(["consu", "consu"])
}

pub fn shortlist_takes_the_nearest_and_the_shared_words_test() {
  let compact = ["fubá bolo", "nada", "cardiologista", "reunião", "nada"]
  let similarity = fn(i) {
    case i {
      // The vector likes the meeting best; excerpt 1 has no vector yet.
      3 -> Some(0.9)
      2 -> Some(0.5)
      1 -> None
      _ -> Some(0.1)
    }
  }
  let list = recall.shortlist("o cardiologista", compact, similarity)
  // Every excerpt with a vector (fewer than 30) plus the one sharing a word,
  // in order of time; the one without a vector only by words.
  list |> should.equal([0, 2, 3, 4])
}

pub fn tone_follows_the_general_probability_test() {
  let gemini = runtime.default_thresholds(decision.Gemini)
  recall.tone(gemini, 0.08)
  |> string.contains("Diga que acha que não, sem afirmar com certeza")
  |> should.be_true()
  recall.tone(gemini, 0.5)
  |> string.contains("diga que não se lembra bem e pergunte")
  |> should.be_true()
  recall.tone(gemini, 0.93)
  |> should.equal(
    "Provável que vocês já tenham falado disso (probabilidade 0.93).",
  )
  // The Decider's scale is lower: 0.1 is already "talvez", 0.65 confident.
  let pplx = runtime.default_thresholds(decision.Perplexity)
  recall.band(pplx, 0.03) |> should.equal("unlikely")
  recall.band(pplx, 0.1) |> should.equal("maybe")
  recall.band(pplx, 0.65) |> should.equal("likely")
  recall.band(gemini, 0.65) |> should.equal("maybe")
}

pub fn recall_shows_the_excerpt_word_for_word_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let outcome =
    recall.recall(
      settings(fake(0.93, calls)),
      dir,
      "telegram:42",
      -180,
      "nome do cardiologista",
    )
  outcome.probability |> should.equal(Some(0.93))
  outcome.failure |> should.equal(None)
  outcome.decision_tokens |> should.equal(700)
  let text = outcome.text
  text
  |> string.starts_with(
    "Provável que vocês já tenham falado disso (probabilidade 0.93).",
  )
  |> should.be_true()
  text |> string.contains("pessoa: é o dr. Otávio Lacerda") |> should.be_true()
  // Only the excerpt the Decision pointed to. The private chat stays out.
  text |> string.contains("### Trecho 4\n") |> should.be_true()
  text |> string.contains("### Trecho 3\n") |> should.be_false()
  text |> string.contains("bolo de fubá") |> should.be_false()
  text |> string.contains("### Trecho 1\n") |> should.be_false()
  text |> string.contains("### Trecho 2\n") |> should.be_false()
  text |> string.ends_with(buscar_conversa.found_hint) |> should.be_true()
  // 24 messages in one chat, 3 in another. Four excerpts and the query.
  let kinds = drain(calls, [])
  list.count(kinds, fn(k) { k == "document" }) |> should.equal(4)
  list.count(kinds, fn(k) { k == "query" }) |> should.equal(1)

  // The second call reads the index: only the query is embedded.
  let _ =
    recall.recall(
      settings(fake(0.93, calls)),
      dir,
      "telegram:42",
      -180,
      "o médico",
    )
  drain(calls, [])
  |> list.count(fn(k) { k == "document" })
  |> should.equal(0)
}

pub fn recall_says_unlikely_with_doubt_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let outcome =
    recall.recall(
      settings(fake(0.05, calls)),
      dir,
      "telegram:42",
      -180,
      "viagem pra Lisboa",
    )
  outcome.text
  |> string.starts_with(
    "Pouco provável que vocês tenham falado disso (probabilidade 0.05).",
  )
  |> should.be_true()
}

/// Another person's words are never read (I3).
pub fn recall_reads_only_the_callers_conversations_test() {
  use dir <- with_dir
  seed(dir)
  say(dir, "telegram:7:7", [#("user", "segredo da outra pessoa", 1)])
  let calls = process.new_subject()
  let outcome =
    recall.recall(
      settings(fake(0.93, calls)),
      dir,
      "telegram:42",
      -180,
      "segredo",
    )
  outcome.text |> string.contains("segredo") |> should.be_false()
  let assert Ok(said) = recall.said(dir, "telegram:42")
  list.length(said) |> should.equal(27)
}

pub fn recall_with_nothing_said_test() {
  use dir <- with_dir
  let calls = process.new_subject()
  recall.recall(settings(fake(0.9, calls)), dir, "telegram:42", -180, "algo").text
  |> should.equal(
    "Vocês ainda não têm conversas guardadas além das mensagens que você vê.",
  )
  drain(calls, []) |> should.equal([])
}

/// The safety filter, a timeout and an error all become a pointer to
/// buscar_conversa, never an error for the person (I6).
pub fn recall_failures_point_to_buscar_conversa_test() {
  use dir <- with_dir
  seed(dir)
  let blocked = fn(url, _headers, _body) {
    case url == decision.embed_url(decision.Gemini) {
      True -> Ok(#(200, "{\"embedding\":{\"values\":[1,0]}}"))
      False ->
        Ok(#(
          400,
          "{\"error\":{\"message\":\"Input blocked: sensitive words\"}}",
        ))
    }
  }
  let outcome = recall.recall(settings(blocked), dir, "telegram:42", -180, "x")
  let assert Some(decision.Blocked(_)) = outcome.failure
  outcome.text |> string.contains("filtro de segurança") |> should.be_true()
  outcome.text |> string.contains("buscar_conversa") |> should.be_true()

  let never = fn(_url, _headers, _body) {
    let nothing = process.new_subject()
    let _ = process.receive(nothing, 60_000)
    Ok(#(200, "{}"))
  }
  let slow =
    recall.recall(
      runtime.Settings(..settings(never), recall_timeout_ms: 50),
      dir,
      "telegram:42",
      -180,
      "x",
    )
  slow.failure |> should.equal(Some(decision.TimedOut))
  slow.text |> string.contains("buscar_conversa") |> should.be_true()
}

/// The index lives with the conversations: /esquecer clears that directory,
/// index and all (I4).
pub fn the_index_lives_with_the_conversations_test() {
  recall.index_path("/d", "telegram:42")
  |> should.equal(history_store.dir("/d", "telegram:42") <> "/recall.idx")
  // Not a conversation file: buscar_conversa only reads *.jsonl.
  recall.index_path("/d", "telegram:42")
  |> string.ends_with(".jsonl")
  |> should.be_false()
}

pub fn recall_stands_aside_past_the_cap_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let capped =
    runtime.Settings(..settings(fake(0.9, calls)), admit: runtime.refuse)
  let outcome = recall.recall(capped, dir, "telegram:42", -180, "o médico")
  outcome.text |> string.contains("limite de gasto do dia") |> should.be_true()
  outcome.text |> string.contains("buscar_conversa") |> should.be_true()
  drain(calls, []) |> should.equal([])
}

/// With Perplexity the excerpts are embedded in batches; the index keys a
/// vector by the model, so another provider embeds again instead of mixing
/// vectors.
pub fn the_index_is_per_embedding_model_test() {
  use dir <- with_dir
  seed(dir)
  let calls = process.new_subject()
  let one = "{\"index\":0,\"embedding\":\"AQ==\"}"
  let pplx_transport = fn(url, _headers, body) {
    case url == decision.embed_url(decision.Perplexity) {
      True -> {
        process.send(calls, "batch")
        let n = list.length(string.split(body, "\"### Trecho ")) - 1
        let n = case n {
          0 -> 1
          _ -> n
        }
        let data =
          int.range(0, n, [], list.prepend)
          |> list.reverse
          |> list.map(fn(i) {
            string.replace(one, "\"index\":0", "\"index\":" <> int.to_string(i))
          })
          |> string.join(",")
        Ok(#(200, "{\"data\":[" <> data <> "],\"usage\":{\"total_tokens\":9}}"))
      }
      False ->
        Ok(#(
          200,
          "{\"answers\":{\"falado\":{\"noul\":0.7},\"t4\":{\"noul\":0.9}},\"usage\":{\"input_tokens\":500}}",
        ))
    }
  }
  let pplx =
    runtime.Settings(
      ..settings(pplx_transport),
      endpoint: decision.endpoint(decision.Perplexity, "k"),
      thresholds: runtime.default_thresholds(decision.Perplexity),
    )
  let outcome = recall.recall(pplx, dir, "telegram:42", -180, "o cardiologista")
  outcome.band |> should.equal("likely")
  outcome.decision_tokens |> should.equal(500)
  { outcome.embed_tokens > 0 } |> should.be_true()
  // Four excerpts in one batch, then the query.
  drain(calls, []) |> list.length |> should.equal(2)
  // Gemini next: its vectors are not Perplexity's, so it embeds again.
  let gemini_calls = process.new_subject()
  let _ =
    recall.recall(
      settings(fake(0.9, gemini_calls)),
      dir,
      "telegram:42",
      -180,
      "x",
    )
  drain(gemini_calls, [])
  |> list.count(fn(k) { k == "document" })
  |> should.equal(4)
}

/// A reply in a private chat must never appear to answer a message in a
/// different chat, even when both were sent by the same principal.
pub fn recall_keeps_each_exchange_in_its_own_chat_test() {
  use dir <- with_dir
  say(dir, "telegram:42:42", [
    #("user", "qual era a cor do presente?", 0),
    #("assistant", "a caixa azul", 2),
  ])
  say(dir, "telegram:-100:42", [
    #("user", "a reunião é hoje?", 1),
    #("assistant", "é amanhã", 3),
  ])
  let respond = fn(url, _, _) {
    case url == decision.embed_url(decision.Gemini) {
      True -> Ok(#(200, "{\"embedding\":{\"values\":[1,0]}}"))
      False ->
        Ok(#(
          200,
          "{\"answers\":{\"falado\":{\"noul\":0.95},\"t1\":{\"noul\":0.99}}}",
        ))
    }
  }
  let outcome =
    recall.recall(settings(respond), dir, "telegram:42", 0, "presente")
  outcome.text |> string.contains("a caixa azul") |> should.be_true()
  outcome.text |> string.contains("reunião") |> should.be_false()
  outcome.text |> string.contains("é amanhã") |> should.be_false()
  outcome.shortlist |> should.equal(2)
}

pub fn a_new_excerpt_in_another_chat_does_not_invalidate_old_vectors_test() {
  use dir <- with_dir
  let calls = process.new_subject()
  let recall_settings = settings(fake(0.9, calls))
  say(dir, "telegram:42:42", [#("user", "outro assunto", 5)])
  let _ = recall.recall(recall_settings, dir, "telegram:42", 0, "assunto")
  let _ = drain(calls, [])
  // An older session becomes available. The ordinal changes, the text does not.
  say(dir, "telegram:-100:42", [#("user", "antes", 0)])
  let outcome = recall.recall(recall_settings, dir, "telegram:42", 0, "antes")
  outcome.shortlist |> should.equal(2)
  drain(calls, []) |> list.count(fn(k) { k == "document" }) |> should.equal(1)
}

/// Hold the semantic decisions fixed. Exercise the real transport contract,
/// source lookup, abstention, and rendering, without asking a live model.
pub fn temporal_recall_selects_the_source_line_for_the_question_test() {
  use dir <- with_dir
  say(dir, "telegram:42:42", [
    #("user", "treino às 7h", 0),
    #("assistant", "que tal às 6h?", 1),
    #("user", "o Paulo treina às 5h", 2),
    #("user", "mudei meu treino para as 8h", 3),
  ])
  let calls = process.new_subject()
  let respond = fn(url, _, body) {
    case url == decision.embed_url(decision.Gemini) {
      True -> Ok(#(200, "{\"embedding\":{\"values\":[1,0]}}"))
      False -> {
        process.send(calls, body)
        let answer = case
          string.contains(body, "horário antigo"),
          string.contains(body, "do Paulo")
        {
          True, _ -> "{\"l1\":0.91,\"l4\":0.09}"
          _, True -> "{\"l3\":0.90,\"nenhuma\":0.10}"
          _, _ -> "{\"l4\":0.85,\"l1\":0.11,\"l2\":0.04}"
        }
        Ok(#(
          200,
          "{\"answers\":{\"falado\":{\"noul\":0.99},\"t1\":{\"probabilities\":"
            <> answer
            <> "}},\"usage\":{\"input_tokens\":321}}",
        ))
      }
    }
  }
  let cfg = runtime.Settings(..settings(respond), temporal: True)
  let ask = fn(q) { recall.recall(cfg, dir, "telegram:42", -180, q) }
  let now = ask("meu horário atual")
  now.decision_tokens |> should.equal(321)
  now.text
  |> string.contains("[26/11/2026 09:03] pessoa: mudei meu treino para as 8h")
  |> should.be_true()
  now.text |> string.contains("7h") |> should.be_false()
  now.text |> string.contains("6h") |> should.be_false()
  now.text |> string.contains("Paulo") |> should.be_false()
  let then = ask("meu horário antigo")
  then.text |> string.contains("treino às 7h") |> should.be_true()
  then.text |> string.contains("8h") |> should.be_false()
  let other = ask("horário do Paulo")
  other.text |> string.contains("o Paulo treina às 5h") |> should.be_true()
  other.text |> string.contains("7h") |> should.be_false()
  let assert [first, _, _] = drain(calls, [])
  first |> string.contains("\"type\":\"choice\"") |> should.be_true()
  first |> string.contains("l4") |> should.be_true()
  first |> string.contains("nenhuma") |> should.be_true()
  first |> string.contains("09:03") |> should.be_true()
  let assert Ok(messages) = recall.said(dir, "telegram:42")
  list.length(messages) |> should.equal(4)
}

pub fn temporal_recall_abstains_on_missing_ambiguous_or_unusable_evidence_test() {
  use dir <- with_dir
  say(dir, "telegram:42:42", [
    #("assistant", "sugeri a cor amarela", 1),
    #("user", "talvez azul", 2),
  ])
  list.each(
    [
      "{\"probabilities\":{\"nenhuma\":0.95,\"l2\":0.05}}",
      "{\"probabilities\":{\"l1\":0.5,\"l2\":0.5}}",
      "{\"probabilities\":{\"l9\":1.0}}",
      "{\"probabilities\":{\"l2\":0.91,\"l9\":0.09}}",
      "{\"probabilities\":{\"l2\":0.61}}",
      "{\"probabilities\":{\"l1\":0.8,\"l2\":0.8}}",
      "{\"probabilities\":{\"l1\":1.1,\"l2\":-0.1}}",
      "{\"probabilities\":{\"l1\":0.4,\"l2\":0.35,\"nenhuma\":0.25}}",
      "{\"noul\":0.99}",
    ],
    fn(answer) {
      let respond = fn(url, _, _) {
        case url == decision.embed_url(decision.Gemini) {
          True -> Ok(#(200, "{\"embedding\":{\"values\":[1,0]}}"))
          False ->
            Ok(#(
              200,
              "{\"answers\":{\"falado\":{\"noul\":0.98},\"t1\":"
                <> answer
                <> "}}",
            ))
        }
      }
      let cfg = runtime.Settings(..settings(respond), temporal: True)
      let result =
        recall.recall(cfg, dir, "telegram:42", 0, "qual a cor que escolhi?")
      result.text |> string.contains("amarela") |> should.be_false()
      result.text |> string.contains("azul") |> should.be_false()
      result.text |> string.contains("confirme") |> should.be_true()
    },
  )
}
