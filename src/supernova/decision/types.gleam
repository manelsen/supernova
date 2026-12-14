//// What a decision model is asked, and what it answers
//// (docs/rfc/RFC-best-of-3.md, 3).
////
//// A decision model does not write text: it reads an input and answers closed
//// questions with probabilities. Two providers speak the same question format
//// with small differences:
////
//// - Perplexity Decider v1.3 (the default): `state`, `Authorization: Bearer`,
////   `usage.input_tokens`; embeddings `pplx-embed-v2-context-0.6b` (ZDR by
////   default), int8 in base64, many per request.
//// - Gemini Decision 1: `input`, `x-goog-api-key`, `usage.total_input_tokens`;
////   embeddings `gemini-embedding-2`, one per request.
////
//// The types and the constants only: the effects (the transport) and the
//// reading of an answer live in `decision/client` and `decision/pure`.

import gleam/dict.{type Dict}

pub type Provider {
  Perplexity
  Gemini
}

/// Who answers, with which key and models.
pub type Endpoint {
  Endpoint(
    provider: Provider,
    api_key: String,
    decision_model: String,
    embed_model: String,
  )
}

/// POST `body` to `url` with `headers`; the status and the body, or why the
/// request could not be made.
pub type Transport =
  fn(String, List(#(String, String)), String) -> Result(#(Int, String), String)

pub type DecisionError {
  /// No answer within the timeout.
  TimedOut
  /// Admission refused the call: it never happened, and it is not a provider
  /// failure (AGENTS.md: if admission is denied, the operation does not
  /// happen).
  Denied(reason: String)
  /// Refused by a safety filter ("sensitive words"): the input never
  /// reached the model.
  Blocked(String)
  /// Any other HTTP error, with a one-line summary.
  HttpError(status: Int, summary: String)
  /// The request could not be made.
  Unreachable(String)
  /// A 200 the caller cannot read.
  BadResponse(String)
}

/// A closed question.
pub type Question {
  /// Yes or no: the answer is the probability of yes.
  YesNo(key: String, instructions: String)
  /// One of `options` (name, description): the answer is a probability per
  /// option, summing to 1.
  Choice(key: String, instructions: String, options: List(#(String, String)))
}

/// Probabilities of yes by yes/no key, probabilities per option by choice
/// key, and the input tokens billed.
pub type Answers {
  Answers(
    yes: Dict(String, Float),
    choices: Dict(String, Dict(String, Float)),
    input_tokens: Int,
  )
}

pub type EmbedTask {
  /// An excerpt that goes into the index.
  Document
  /// The question the short list is built for.
  Query
}

/// Gemini vectors are cut to this many dimensions; Perplexity's 0.6B model
/// only gives 1024.
pub const gemini_dimensions = 256

/// Texts per embeddings request to Perplexity (the API takes up to 512 and
/// 120 thousand tokens).
pub const embed_batch = 32
