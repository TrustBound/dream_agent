//// Load the authorized decision as it appeared to a reviewer.
//// The store checks current authority before exposing details. The returned
//// version is evidence of that view and grants no permission to act.

import dream_access.{type Principal}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type DecisionId}
import dream_agent/outcome.{DecisionChanged}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A review version distinct from the action revision and the run version.
pub type DecisionVersion {
  /// Keep this value from the view actually shown.
  DecisionVersion(Uuid)
}

/// An assignment target in the decision's organization.
pub type Person {
  /// A person identifier, independent of roles and display names.
  Person(id: String)
}

/// The exact action proposed in this version of the decision.
pub type ReviewedAction {
  /// Compare both parts before applying any answer.
  ReviewedAction(reference: ActionRef, revision: ActionRevision)
}

/// A scoped view. Use the details type for the content visible to this reader.
pub type Decision(details) {
  /// Keep an action and revision together or omit the entire pair.
  Decision(
    id: DecisionId,
    version: DecisionVersion,
    organization: String,
    assigned_to: Option(Person),
    action: Option(ReviewedAction),
    details: details,
  )
}

/// A trusted reader that can project an authorized view in one transaction.
pub type DecisionStore(connection, details) {
  /// Check current membership, audience and the requested organization in
  /// the query. The callback owns the projection and availability of bodies.
  DecisionStore(
    connection: connection,
    read: fn(connection, DecisionId, Principal) ->
      Result(Option(Decision(details)), Error(AgentError)),
  )
}

/// Identifies the exact transfer without the decision body or private reason.
pub type Reassignment {
  /// The actor and organization come from the authenticated principal.
  Reassignment(
    organization: String,
    decision: DecisionId,
    reviewed: DecisionVersion,
    action: Option(ReviewedAction),
    previous: Option(Person),
    actor: String,
    recipient: Person,
  )
}

/// Evidence returned by the trusted adapter after a successful commit.
pub type AssignmentReceipt {
  /// Read the transfer and effective version from the committed record.
  AssignmentReceipt(transfer: Reassignment, effective: DecisionVersion)
}

/// A trusted transaction boundary. Recheck authority for both parties
/// under lock, retain the private reason separately and commit refusal
/// records before returning a typed error. Never echo the request as proof.
pub type AssignmentWriter(connection) {
  /// Bind the principal to the authenticated connection and resolve live
  /// roles there. A role from the displayed view cannot authorize a write.
  AssignmentWriter(
    connection: connection,
    save: fn(connection, Principal, Reassignment, String) ->
      Result(AssignmentReceipt, Error(AgentError)),
  )
}

/// Identify an assignment target. This value conveys no authority.
///
/// ### Keep a reviewed decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reviewed_decision.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type Decision, type DecisionStore, type Person, load_decision, to_person,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DecisionId}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn review(
///   id: DecisionId,
///   store: DecisionStore(connection, details),
///   reviewer: Principal,
/// ) -> Result(Option(Decision(details)), Error(AgentError)) {
///   load_decision(id, store, by: reviewer)
/// }
///
/// pub fn recipient(id: String) -> Person {
///   to_person(id)
/// }
/// ```
pub fn to_person(id: String) -> Person {
  Person(id)
}

/// Load the requested decision under the current caller. A missing row
/// yields None. Reject an adapter result for a different decision or tenant.
///
/// ### Keep a reviewed decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reviewed_decision.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type Decision, type DecisionStore, type Person, load_decision, to_person,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DecisionId}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn review(
///   id: DecisionId,
///   store: DecisionStore(connection, details),
///   reviewer: Principal,
/// ) -> Result(Option(Decision(details)), Error(AgentError)) {
///   load_decision(id, store, by: reviewer)
/// }
///
/// pub fn recipient(id: String) -> Person {
///   to_person(id)
/// }
/// ```
pub fn load_decision(
  id: DecisionId,
  store: DecisionStore(connection, details),
  by person: Principal,
) -> Result(Option(Decision(details)), Error(AgentError)) {
  use found <- try(store.read(store.connection, id, person))
  case found {
    None -> Ok(None)
    Some(view) -> validate_view(view, id, person)
  }
}

/// Transfer an open decision under current authority. Return the new
/// version without disclosing content to a potentially former reviewer.
/// Reconcile uncertain writes against the journal before another submission.
///
/// ### Transfer a pending decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reassignment.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type AssignmentWriter, type Decision, type DecisionVersion, type Person,
///   save_reassignment,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn transfer(
///   reviewed: Decision(details),
///   writer: AssignmentWriter(connection),
///   lead: Principal,
///   recipient: Person,
///   reason: String,
/// ) -> Result(DecisionVersion, Error(AgentError)) {
///   save_reassignment(reviewed, writer, by: lead, to: recipient, reason:)
/// }
/// ```
pub fn save_reassignment(
  reviewed: Decision(details),
  writer: AssignmentWriter(connection),
  by actor: Principal,
  to recipient: Person,
  reason reason: String,
) -> Result(DecisionVersion, Error(AgentError)) {
  use _view <- try(validate_view(reviewed, reviewed.id, actor))
  let request =
    Reassignment(
      actor.organization,
      reviewed.id,
      reviewed.version,
      reviewed.action,
      reviewed.assigned_to,
      actor.id,
      recipient,
    )
  use receipt <- try(writer.save(writer.connection, actor, request, reason))
  validate_receipt(receipt, request)
}

fn validate_receipt(
  receipt: AssignmentReceipt,
  request: Reassignment,
) -> Result(DecisionVersion, Error(AgentError)) {
  case receipt.transfer, receipt.effective {
    transfer, version if transfer == request && version != request.reviewed ->
      Ok(version)
    _, _ ->
      Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
  }
}

fn validate_view(
  view: Decision(details),
  id: DecisionId,
  person: Principal,
) -> Result(Option(Decision(details)), Error(AgentError)) {
  case #(view.id, view.organization) == #(id, person.organization) {
    True -> Ok(Some(view))
    False ->
      Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
  }
}
