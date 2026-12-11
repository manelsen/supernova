//// Small audit helper shared by reflection and forgetting.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import supernova/core/audit_log/actor as audit_actor
import supernova/core/audit_log/types as audit_types
import supernova/core/closed_group/types as cg_types

pub fn record(
  principal: String,
  operation: String,
  target: String,
  result: audit_types.AuditResult,
  details: String,
  ambiente ambiente: cg_types.Ambiente,
) -> Nil {
  case ambiente.audit() {
    Some(log) ->
      audit_actor.log_entry(
        log,
        audit_types.AuditEntry(
          timestamp: ambiente.now(),
          agent_id: principal,
          operation: operation,
          target: target,
          result: result,
          details: details,
        ),
      )
    None -> Nil
  }
}

pub fn counts(pairs: List(#(String, Int))) -> String {
  pairs
  |> list.map(fn(pair) {
    let #(name, value) = pair
    name <> "=" <> int.to_string(value)
  })
  |> string.join(",")
}
