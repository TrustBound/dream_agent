//// Application-defined checks under a trusted authority snapshot.
//// Keep coordination, reviewer selection and delivery in the harness.

import dream_access.{
  type Actor, type Principal, type ReviewPolicyRef, AsItself, ForPerson,
  StandingInFor,
}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/error.{type AgentError}
import dream_agent/event.{type ContentRef}
import dream_agent/identity.{type DecisionId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{AnswerRefused, DecisionChanged, WrongOrganization}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{all}

/// A historical evidence reference, never an authority token.
pub type ReviewEvidenceRef {
  /// Check the evidence binding under the same lock as the decision.
  ReviewEvidenceRef(Uuid)
}

/// The authenticated authority snapshot used by the transaction.
pub type AuthorityVersion {
  /// The trusted writer rechecks the current version before commit.
  AuthorityVersion(Uuid)
}

/// A version from the stored decision history.
pub type ReviewVersion {
  /// Match the decision version independently of the action revision.
  ReviewVersion(Uuid)
}

/// The proposed details as of this exact decision version.
pub type ReviewSubject {
  /// No action is attached to this decision.
  Proposal(details: ContentRef)
  /// An approval for a particular intended operation.
  Operation(details: ContentRef, action: ActionRef, revision: ActionRevision)
}

/// The effective decision and authenticated parties presented to a pure check.
pub type ReviewContext {
  /// Resolve these values from trusted state with live authority locked.
  ReviewContext(
    policy: ReviewPolicyRef,
    caller: Principal,
    actor: Actor,
    decision: DecisionId,
    reviewed: ReviewVersion,
    effective: ReviewVersion,
    subject: ReviewSubject,
    authority: AuthorityVersion,
  )
}

/// A check cannot close a decision or dispatch an operation.
pub type ReviewCheck {
  /// Keep the original review pending.
  ReviewPending
  /// Correlate this evidence with the exact reviewed approval.
  ReviewSatisfied(evidence: ReviewEvidenceRef)
  /// Correlate this evidence with the exact reviewed refusal.
  ReviewDenied(evidence: ReviewEvidenceRef)
}

/// A named local implementation. Register each policy version separately.
pub opaque type ReviewPolicy(services) {
  ReviewPolicy(
    reference: ReviewPolicyRef,
    check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
  )
}

/// Register the callback as a pure check. A result supplies evidence only.
/// Use the same authoritative transaction at resolution and dispatch.
///
/// ### Register a policy and check its current version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type ReviewPolicyRef}
/// import dream_agent/config.{
///   type Config, type Registry, add_review_policy, run_review_policy,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/review.{
///   type AuthorityVersion, type ReviewCheck, type ReviewContext,
///   create_review_policy,
/// }
/// import dream_errors.{type Error}
///
/// pub fn register(
///   config: Config(services),
///   reference: ReviewPolicyRef,
///   check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
/// ) -> Config(services) {
///   config |> add_review_policy(create_review_policy(reference, check:))
/// }
///
/// pub fn evaluate(
///   registry: Registry(services),
///   requirement: ReviewPolicyRef,
///   context: ReviewContext,
///   current: AuthorityVersion,
///   services: services,
/// ) -> Result(ReviewCheck, Error(AgentError)) {
///   run_review_policy(
///     requirement,
///     context,
///     current:,
///     using: registry,
///     with: services,
///   )
/// }
/// ```
pub fn create_review_policy(
  reference: ReviewPolicyRef,
  check check: fn(ReviewContext, services) ->
    Result(ReviewCheck, Error(AgentError)),
) -> ReviewPolicy(services) {
  ReviewPolicy(reference, check)
}

@internal
pub fn get_reference(policy: ReviewPolicy(services)) -> ReviewPolicyRef {
  policy.reference
}

@internal
pub fn apply_policy(
  policy: ReviewPolicy(services),
  context: ReviewContext,
  current: AuthorityVersion,
  services: services,
) -> Result(ReviewCheck, Error(AgentError)) {
  case #(context.authority, context.policy) == #(current, policy.reference) {
    False -> Error(create_error(DecisionChanged))
    True -> apply_scoped_policy(policy, context, services)
  }
}

fn apply_scoped_policy(
  policy: ReviewPolicy(services),
  context: ReviewContext,
  services: services,
) -> Result(ReviewCheck, Error(AgentError)) {
  let organization = context.subject.details.organization
  case
    context.caller.organization == organization,
    has_scope(context.actor, organization)
  {
    True, True -> policy.check(context, services)
    _, _ -> Error(create_error(AnswerRefused(WrongOrganization)))
  }
}

fn has_scope(actor: Actor, organization: String) -> Bool {
  case actor.authority {
    ForPerson(person) | StandingInFor(person, _) ->
      person.organization == organization
    AsItself(_, scope, sponsors) ->
      scope == organization && all(sponsors, has_organization(_, organization))
  }
}

fn has_organization(person: Principal, organization: String) -> Bool {
  person.organization == organization
}
