//// Read private decision history under current permissions.
//// Keep the original audit evidence independent of live policy and payloads.

import dream_access.{type AuditRecord as AccessRecord, type Principal}
import dream_agent/access.{
  type Operation, AnswerDecision, ApproveAction, Dispatch,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type DecisionId, type RunId}
import dream_agent/outcome.{type DecisionOutcome, HistoryDenied}
import dream_agent/replay.{type Content, type Effect, Effect}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{all}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/time/timestamp.{type Timestamp}

/// A historic authorization evaluation and the rule snapshot used for it.
pub type RuleCheck {
  /// Resolve the rule position in this snapshot, never in the live list.
  RuleCheck(snapshot: Uuid, record: AccessRecord(Operation))
}

/// Distinguish a refused submission from a reviewer denying the proposal.
pub type DecisionEvent {
  /// The initial proposal.
  Opened
  /// The configured reminder fired.
  Reminded
  /// The reviewer binding changed.
  Escalated
  /// The assigned person changed.
  Reassigned
  /// A submission was refused without closing the decision.
  /// Keep the submitted identity even when it differs from the effective one.
  Refused(submitted: Option(Effect))
  /// The decision reached its recorded outcome.
  Closed(outcome: DecisionOutcome)
}

/// A decision event with the authorization evidence that existed at the time.
pub type AuditRecord(detail) {
  /// Use None when the event has no detail and Some(Removed) for a deleted body.
  /// The effect is the one in force when the event was recorded.
  /// The actor label is for display. Rule checks retain the authenticated path.
  AuditRecord(
    organization: String,
    decision_id: DecisionId,
    run_id: RunId,
    event_id: Uuid,
    position: Int,
    at: Timestamp,
    actor: String,
    event: DecisionEvent,
    effect: Option(Effect),
    checks: List(RuleCheck),
    detail: Option(Content(detail)),
  )
}

/// A scoped reader supplied by the trusted harness.
pub type AuditStore(connection, detail) {
  /// Enforce current authority, organization and visibility in the read query.
  /// Preserve the original positions, checks and order. Reject a denied read.
  AuditStore(
    connection: connection,
    read: fn(connection, DecisionId, Principal) ->
      Result(List(AuditRecord(detail)), Error(AgentError)),
  )
}

/// Read one decision under current authority. A store error is preserved.
/// Reject a mixed result as a whole before exposing any private records.
///
/// ### Inspect a decision history <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/decision_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/audit.{type AuditRecord, type AuditStore, load_audit_records}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DecisionId}
/// import dream_errors.{type Error}
///
/// pub fn inspect_decision(
///   id: DecisionId,
///   store: AuditStore(connection, detail),
///   reader: Principal,
/// ) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
///   load_audit_records(id, store, by: reader)
/// }
/// ```
pub fn load_audit_records(
  matching: DecisionId,
  store: AuditStore(connection, detail),
  by person: Principal,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  use records <- try(store.read(store.connection, matching, person))
  case has_matching_scope(records, matching, person.organization) {
    True -> Ok(records)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          HistoryDenied("Decision audit scope mismatch"),
        )),
      )
  }
}

fn has_matching_scope(
  records: List(AuditRecord(detail)),
  decision: DecisionId,
  organization: String,
) -> Bool {
  case records {
    [] -> True
    [first, ..] ->
      all(records, is_matching(_, decision, organization, first.run_id))
  }
}

@internal
pub fn is_matching(
  event: AuditRecord(detail),
  decision: DecisionId,
  organization: String,
  run: RunId,
) -> Bool {
  #(event.organization, event.decision_id, event.run_id)
  == #(organization, decision, run)
  && all(event.checks, is_related(_, event))
}

fn is_related(check: RuleCheck, event: AuditRecord(detail)) -> Bool {
  let action = check.record.action
  action.organization == event.organization
  && is_applicable(action.operation, event)
}

fn is_applicable(operation: Operation, event: AuditRecord(detail)) -> Bool {
  case operation {
    AnswerDecision(id) -> event.decision_id == id
    ApproveAction(intent, revision) | Dispatch(intent, revision) ->
      get_checked_effect(event) == Some(Effect(intent, revision))
    _ -> True
  }
}

fn get_checked_effect(event: AuditRecord(detail)) -> Option(Effect) {
  case event.event {
    Refused(submitted) -> submitted
    _ -> event.effect
  }
}
