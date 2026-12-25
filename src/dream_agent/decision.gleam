//// Load the authorized decision as it appeared to a reviewer.
//// The store checks current authority before exposing details. The returned
//// version is evidence of that view and grants no permission to act.

import dream_access.{type Principal, Deny}
import dream_agent/access.{type ToolRef}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/authorization.{type ToolDecision}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/hook.{type ToolRequest}
import dream_agent/identity.{type DecisionId}
import dream_agent/outcome.{DecisionChanged}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/json.{type Json}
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

/// Extent of an explicitly requested standing approval.
pub type StandingRuleScope {
  /// Only the originating run.
  ThisRun
  /// Runs in the originating session.
  ThisSession
  /// Runs in the originating organization.
  WholeOrganization
}

/// A reference to the immutable grant event.
pub type StandingRuleId {
  /// Resolve inside the authenticated tenant.
  StandingRuleId(Uuid)
}

/// A versioned reference to the exact predicate authorized at grant time.
pub type ArgumentPattern {
  /// Never infer a wildcard when the predicate is unavailable.
  ArgumentPattern(Uuid)
}

/// A reviewed proposal without its private body.
pub opaque type Approval {
  Approval(snapshot: Decision(Nil), scope: Option(StandingRuleScope))
}

/// The authenticated submission, including the originally displayed version.
pub type ApprovalRequest {
  /// Derive actor identity from authentication, never from reviewer input.
  ApprovalRequest(
    snapshot: Decision(Nil),
    actor: String,
    scope: Option(StandingRuleScope),
  )
}

/// A durable approval and any resulting standing grant.
pub type ApprovalReceipt {
  /// Return the committed event and the scope actually authorized.
  ApprovalReceipt(
    request: ApprovalRequest,
    event: Uuid,
    granted: Option(StandingRuleScope),
  )
}

/// Bind the writer to a trusted connection. Lock the decision and verify the
/// displayed action, assignment and live reviewer authority. For a standing
/// request also verify grant authority and derive tool and pattern from the
/// reviewed revision. Commit refusal history before returning a typed error.
pub type ApprovalWriter(connection) {
  /// Read back the record and any grant in the same transaction.
  ApprovalWriter(
    connection: connection,
    save: fn(connection, Principal, ApprovalRequest) ->
      Result(ApprovalReceipt, Error(AgentError)),
  )
}

/// A candidate held under lock for this transaction.
pub type StandingRule {
  /// Scope and active status must be verified against the current run.
  StandingRule(
    id: StandingRuleId,
    tool: ToolRef,
    grantor: String,
    pattern: ArgumentPattern,
  )
}

/// Trusted checks made under the dispatch transaction. Load only live grants
/// within the actor's organization and run scope. Recheck the grantor's
/// current authority for this request and resolve the exact pattern version.
pub type StandingCheck(transaction) {
  /// Keep the live marker locked through the protected operation.
  StandingCheck(
    transaction: transaction,
    load: fn(transaction, StandingRuleId, ToolRequest) ->
      Result(Option(StandingRule), Error(AgentError)),
    authorized: fn(transaction, StandingRule, ToolRequest) ->
      Result(Bool, Error(AgentError)),
    matches: fn(transaction, ArgumentPattern, Json) ->
      Result(Bool, Error(AgentError)),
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

/// Prepare a one-time approval without retaining the private details.
///
/// ### Save a one-time or standing approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/approval.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
///   save_approval, set_standing_rule_scope,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn approve_run(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed)
///   |> set_standing_rule_scope(ThisRun)
///   |> save_approval(runtime, by: lead)
/// }
///
/// pub fn approve_once(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed) |> save_approval(runtime, by: lead)
/// }
/// ```
pub fn approval(reviewed: Decision(details)) -> Approval {
  Approval(
    Decision(
      reviewed.id,
      reviewed.version,
      reviewed.organization,
      reviewed.assigned_to,
      reviewed.action,
      Nil,
    ),
    None,
  )
}

/// Request a standing rule. Selecting scope alone grants no permission.
///
/// ### Save a one-time or standing approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/approval.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
///   save_approval, set_standing_rule_scope,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn approve_run(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed)
///   |> set_standing_rule_scope(ThisRun)
///   |> save_approval(runtime, by: lead)
/// }
///
/// pub fn approve_once(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed) |> save_approval(runtime, by: lead)
/// }
/// ```
pub fn set_standing_rule_scope(
  proposed: Approval,
  scope: StandingRuleScope,
) -> Approval {
  Approval(..proposed, scope: Some(scope))
}

/// Save the exact approval. Reconcile uncertain results against history.
///
/// ### Save a one-time or standing approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/approval.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/decision.{
///   type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
///   save_approval, set_standing_rule_scope,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn approve_run(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed)
///   |> set_standing_rule_scope(ThisRun)
///   |> save_approval(runtime, by: lead)
/// }
///
/// pub fn approve_once(
///   reviewed: Decision(details),
///   runtime: ApprovalWriter(connection),
///   lead: Principal,
/// ) -> Result(ApprovalReceipt, Error(AgentError)) {
///   approval(reviewed) |> save_approval(runtime, by: lead)
/// }
/// ```
pub fn save_approval(
  proposed: Approval,
  writer: ApprovalWriter(connection),
  by actor: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  let view = proposed.snapshot
  use _ <- try(validate_view(view, view.id, actor))
  use _ <- try(validate_scope(view.action, proposed.scope))
  let request = ApprovalRequest(view, actor.id, proposed.scope)
  use receipt <- try(writer.save(writer.connection, actor, request))
  case #(receipt.request, receipt.granted) == #(request, request.scope) {
    True -> Ok(receipt)
    False ->
      Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
  }
}

/// Test only this grant against the effective tool request. A match cannot
/// override a denial, discharge other requirements or authorize dispatch.
///
/// ### Check a standing grant against current arguments <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standing_match.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ToolDecision}
/// import dream_agent/decision.{
///   type StandingCheck, type StandingRuleId, match_standing_rule,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn check_grant(
///   current: ToolDecision,
///   id: StandingRuleId,
///   check: StandingCheck(transaction),
/// ) -> Result(Bool, Error(AgentError)) {
///   match_standing_rule(current, id, check)
/// }
/// ```
pub fn match_standing_rule(
  current: ToolDecision,
  id: StandingRuleId,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  use verdict <- try(current.result)
  case verdict {
    Deny(_) -> Ok(False)
    _ -> match_candidate(current.request, id, check)
  }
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

fn validate_scope(
  action: Option(ReviewedAction),
  scope: Option(StandingRuleScope),
) -> Result(Nil, Error(AgentError)) {
  case action, scope {
    None, Some(_) ->
      Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
    _, _ -> Ok(Nil)
  }
}

fn match_candidate(
  request: ToolRequest,
  id: StandingRuleId,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  use candidate <- try(check.load(check.transaction, id, request))
  match_identity(candidate, request, id, check)
}

fn match_identity(
  candidate: Option(StandingRule),
  request: ToolRequest,
  id: StandingRuleId,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  case candidate {
    Some(rule) if rule.id == id && rule.tool == request.tool ->
      match_arguments(request, rule, check)
    _ -> Ok(False)
  }
}

fn match_arguments(
  request: ToolRequest,
  rule: StandingRule,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  use allowed <- try(check.authorized(check.transaction, rule, request))
  case allowed {
    False -> Ok(False)
    True -> check.matches(check.transaction, rule.pattern, request.arguments)
  }
}
