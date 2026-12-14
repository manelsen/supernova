//// Closed Group — Runtime types
////
//// The closed-group runtime owns every handle needed to gate an inbound
//// message before the LLM sees it.

import gleam/option.{type Option}
import supernova/best_of/types as best_of_types
import supernova/config
import supernova/core/access/actor as access_actor
import supernova/core/alerts/group_actor as alerts_actor
import supernova/core/audit_log/actor as audit_actor
import supernova/core/budget_policy/actor as budget_actor
import supernova/core/instance_budget/actor as instance_budget
import supernova/core/rate_limit/actor as rate_limiter
import supernova/core/resource_ledger/actor as ledger_actor
import supernova/core/syscall/actor as syscall_actor

/// Handles shared by the router and the executor.
pub type Runtime {
  Runtime(
    config: config.Config,
    access: access_actor.AccessActor,
    budget: budget_actor.BudgetPolicy,
    ledger: ledger_actor.ResourceLedger,
    gateway: syscall_actor.SyscallGateway,
    rate: rate_limiter.RateLimiter,
    audit: audit_actor.AuditLog,
    instance_budget: instance_budget.InstanceBudget,
    alerts: alerts_actor.GroupAlerts,
    clock: fn() -> Int,
    send_alert: fn(String, String) -> Nil,
  )
}

/// The published state of the closed group, as whoever needs it reads it:
/// one function per reading, so each reading still happens when it is
/// needed (PRD Hexagonal, E4-01; RFC, principle 3). The shell builds it
/// (`casca/closed_group_global.ambiente`) and hands it down; the core, the
/// channels and the adapters receive it and never read the registry.
pub type Ambiente {
  Ambiente(
    /// The configuration published at boot, if any.
    config: fn() -> Option(config.Config),
    /// The runtime, when every handle is published.
    runtime: fn() -> Option(Runtime),
    ledger: fn() -> Option(ledger_actor.ResourceLedger),
    audit: fn() -> Option(audit_actor.AuditLog),
    /// Whether the runtime is production-enforced: missing handles deny.
    enforced: fn() -> Bool,
    /// Current clock in milliseconds; zero when no clock is published.
    now: fn() -> Int,
    /// Whether a group chat/server is authorized; `Error` when the access
    /// actor cannot answer.
    chat_authorized_result: fn(String) -> Result(Bool, Nil),
    /// The Best-of-3, when the boot turned it on (PRD-best-of-3, D6).
    best_of: fn() -> Option(best_of_types.Settings),
  )
}

/// Authenticated principal plus role for the current turn.
pub type PrincipalContext {
  PrincipalContext(principal_id: String, role: String)
}

/// Result of the pre-LLM gate.
pub type GateResult {
  Allowed(context: PrincipalContext)
  Reply(content: String)
  Ignored(reason: String)
}

/// One authenticated request to execute a tool.
pub type ToolGateway {
  ToolGateway(
    gateway: syscall_actor.SyscallGateway,
    principal_id: String,
    role: String,
  )
}
