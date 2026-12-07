//// The audio description rules that go with an image (PRD-A, A-08).

import gleam/string
import gleeunit/should
import supernova/core/media_prompts
import supernova/core/preferences

// A model that takes the rules literally answered a captioned image with
// the description alone and dropped what the person wrote (07/12/2026).
pub fn a_caption_is_answered_after_the_description_test() {
  media_prompts.image_guidance(preferences.Normal, True)
  |> string.contains("responda ao que ela escreveu")
  |> should.be_true
}

pub fn an_image_alone_gets_only_the_description_rules_test() {
  media_prompts.image_guidance(preferences.Normal, False)
  |> string.contains("responda ao que ela escreveu")
  |> should.be_false
}
