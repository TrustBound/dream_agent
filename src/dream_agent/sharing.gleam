//// Bind shared reads to the starter and all required recipients.
//// Acting, reviewing and reading use separate authorization checks.

import dream_access.{type AudienceAccess, type Principal}
import dream_agent/access.{
  type ReaderColumns, NoRows, RequireAll, audience_to_predicate,
}
import dream_agent/audit.{type AuditRecord, is_matching}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type ReaderId, type Run, ReaderId}
import dream_agent/history.{
  type History, type Selection, create_denial, load_history,
}
import dream_agent/identity.{type DecisionId}
import dream_errors.{type Error}
import gleam/list.{all, filter_map}
import gleam/option.{None, Some}
import gleam/result.{try}
import gleam/set.{from_list, is_subset}

/// The requesting person needs audit access independently of any right to
/// receive output. Bind the complete audience in the same store query.
pub type SharedAuditStore(connection, detail) {
  /// Verify the current run, decision and requester's access before returning
  /// any detail. Apply item restrictions to every recipient before selection.
  SharedAuditStore(
    connection: connection,
    read: fn(connection, Run, DecisionId, Principal, AudienceAccess) ->
      Result(List(AuditRecord(detail)), Error(AgentError)),
  )
}

/// Recheck identity coverage before loading any history for this run.
/// Supply current Dream Access predicates, including every additional
/// restriction from the harness. Enforce all of them in the store.
///
/// ### Read history for the full run audience <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/shared_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run}
/// import dream_agent/history.{type History, type Selection}
/// import dream_agent/sharing.{load_shared_history}
/// import dream_errors.{type Error}
///
/// pub fn shared_history(
///   run: Run,
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
/// ) -> Result(History, Error(AgentError)) {
///   load_shared_history(run, journal, read, for: audience)
/// }
/// ```
pub fn load_shared_history(
  run: Run,
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  for audience: AudienceAccess,
) -> Result(History, Error(AgentError)) {
  use Nil <- try(require_readers(run, audience))
  load_history(journal, read, for: audience)
}

/// Apply a fresh shared scope and the requester's separate audit permission.
/// A receipt reader obtains no audit, dispatch or review grant from this list.
///
/// ### Check audit access separately from receipt access <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/shared_audit.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess, type Principal}
/// import dream_agent/audit.{type AuditRecord}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run}
/// import dream_agent/identity.{type DecisionId}
/// import dream_agent/sharing.{type SharedAuditStore, load_shared_audit_records}
/// import dream_errors.{type Error}
///
/// pub fn shared_audit(
///   run: Run,
///   store: SharedAuditStore(connection, detail),
///   decision decision: DecisionId,
///   by person: Principal,
///   for audience: AudienceAccess,
/// ) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
///   load_shared_audit_records(run, store, decision:, by: person, for: audience)
/// }
/// ```
pub fn load_shared_audit_records(
  run: Run,
  store: SharedAuditStore(connection, detail),
  decision decision: DecisionId,
  by person: Principal,
  for audience: AudienceAccess,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  use Nil <- try(require_readers(run, audience))
  case person.organization == run.organization {
    True -> load_records(run, store, decision, person, audience)
    False ->
      Error(create_denial("Audit requester belongs to another organization"))
  }
}

fn load_records(
  run: Run,
  store: SharedAuditStore(connection, detail),
  decision: DecisionId,
  person: Principal,
  audience: AudienceAccess,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  use records <- try(store.read(
    store.connection,
    run,
    decision,
    person,
    audience,
  ))
  case all(records, is_matching(_, decision, run.organization, run.id)) {
    True -> Ok(records)
    False -> Error(create_denial("Decision audit scope mismatch"))
  }
}

@internal
pub fn require_readers(
  run: Run,
  audience: AudienceAccess,
) -> Result(Nil, Error(AgentError)) {
  case audience_to_predicate(audience) {
    NoRows(reason) -> Error(create_denial(reason))
    RequireAll(first, rest) -> validate_readers(run, [first, ..rest])
  }
}

fn validate_readers(
  run: Run,
  current: List(ReaderColumns),
) -> Result(Nil, Error(AgentError)) {
  case all(current, is_member(_, run.organization)) {
    False -> Error(create_denial("Readers belong to different organizations"))
    True -> validate_identities(run, current)
  }
}

fn validate_identities(
  run: Run,
  current: List(ReaderColumns),
) -> Result(Nil, Error(AgentError)) {
  let required = from_list([run.audience.starter, ..run.audience.readers])
  let resolved = from_list(filter_map(current, find_identity))
  case is_subset(required, of: resolved) {
    False -> Error(create_denial("Missing starter or required reader"))
    True -> Ok(Nil)
  }
}

fn is_member(reader: ReaderColumns, organization: String) -> Bool {
  reader.organization == organization
}

fn find_identity(reader: ReaderColumns) -> Result(ReaderId, Nil) {
  case reader.person_id {
    Some(id) -> Ok(ReaderId(reader.organization, id))
    None -> Error(Nil)
  }
}
