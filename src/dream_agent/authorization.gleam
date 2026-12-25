//// Check live authority on managed operations. A proposal check grants
//// no dispatch rights. Run the final check in the protected transaction.

import dream_access.{
  type Actor, type AgentRef, type Approval, type AuditRecord, type GrantId,
  type Rules, type Verdict, Action, Actor, Allow, Ask, AuditRecord, Deny,
  ForPerson, InvalidScope, Outstanding, StandingInFor, Unmatched,
  authorize_with_audit,
}
import dream_agent/access.{
  type Operation, type ToolBinding, CallTool, ReadConversation, get_tool,
  get_tool_ref,
}
import dream_agent/action.{type ActionRevision}
import dream_agent/error.{type AgentError}
import dream_agent/hook.{
  type BeforeTool, type ToolRequest, AllowCall, DenyCall, RequireApproval,
  RewriteCall, ToolRequest,
}
import dream_agent/permission.{
  type Mode, DenyInsteadOfAsking, ModelReviewed, PlanOnly,
}
import dream_agent/provider.{type Model}
import dream_agent/tool.{
  type ToolCall, type ToolPurpose, Effectful, PlanPresentation, ToolCall,
  build_call, get_purpose,
}
import dream_errors.{type Error}
import gleam/dynamic.{type Dynamic}
import gleam/json.{type Json, to_string}
import gleam/list.{append, reverse}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map, try}
import gleam/set.{type Set, contains, insert, new}

/// Current authority resolved for the exact target. Refresh the actor's
/// membership, path, sponsorship and grant at this transaction boundary.
pub type ManagedAuthority {
  /// The caller and delegation remain valid. Apply the current rules.
  Current(
    actor: Actor,
    organization: String,
    owner: Option(String),
    rules: Rules(Operation),
  )
  /// The authenticated actor has lost authority, for example through grant
  /// revocation. Preserve its path for audit without evaluating stale rights.
  Inactive(
    actor: Actor,
    organization: String,
    owner: Option(String),
    reason: String,
  )
}

/// Exact identity of a delegation in the protected transaction.
pub type StandInKey {
  /// Use the first agent in the authenticated path, including for helper work.
  StandInKey(
    organization: String,
    grant: GrantId,
    owner: String,
    agent: AgentRef,
  )
}

/// A trusted adapter for one protected transaction. Keep the authority
/// source and target locked or validate their versions at commit.
pub type ManagedStore(transaction, caller, value) {
  /// Load current facts, record the verdict and apply only the checked action.
  /// A read must still enforce its audience. A dispatch must verify current
  /// ownership, the approved revision and any other required permissions.
  ManagedStore(
    transaction: transaction,
    load: fn(transaction, Operation, caller) ->
      Result(ManagedAuthority, Error(AgentError)),
    record: fn(transaction, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
    apply: fn(transaction, AuditRecord(Operation)) ->
      Result(value, Error(AgentError)),
  )
}

/// Commit the audit fact for each outcome. Only an allowed operation
/// invokes the protected callback. No outcome is a transferable grant.
pub type ManagedResult(value) {
  /// The callback finished. Observe its result only after commit.
  Applied(value)
  /// The harness must resolve this requirement before acting.
  ReviewRequired(approval: Approval)
  /// The operation did not run. Preserve the refusal in the audit store.
  AccessDenied(reason: String)
}

/// Trusted target and policy for this check. Resolve rules against the
/// supplied arguments each time. Supply only the matching hooks, in order.
/// The harness assigns revisions centrally. Its revise function receives
/// the previous request and the validated new input for that same action.
pub type ToolPolicy(context) {
  /// Load current rules for this exact actor, target and proposed revision.
  ToolPolicy(
    organization: String,
    owner: Option(String),
    load: fn(ToolRequest, context) ->
      Result(Rules(Operation), Error(AgentError)),
    revise: fn(ToolRequest, Json, context) ->
      Result(ActionRevision, Error(AgentError)),
    before: List(fn(ToolRequest, context) -> BeforeTool),
  )
}

/// Private evidence for the harness. Protect the input, errors and hook
/// diagnostics separately from the enduring audit record.
pub type ToolDecision {
  /// An error never authorizes work. Even Allow requires a current check
  /// against the exact revision at the dispatch transaction.
  ToolDecision(
    request: ToolRequest,
    purpose: ToolPurpose,
    checks: List(ToolCheck),
    result: Result(Verdict, Error(AgentError)),
  )
}

/// Ordered observations for the same action. The rule record contains the
/// actor, stable tool, target, verdict and basis from one evaluation.
pub type ToolCheck {
  /// Check the original, rewritten or final proposal.
  RulesChecked(revision: ActionRevision, record: AuditRecord(Operation))
  /// The hook continued without releasing a requirement.
  HookAllowed
  /// The hook required this review.
  HookRequested(approval: Approval)
  /// The hook stopped the call.
  HookDenied
  /// The next check refers to this revised proposal.
  ArgumentsRevised(revision: ActionRevision)
  /// The harness supplied a revision already used during this check.
  RevisionReused(revision: ActionRevision)
  /// Private diagnostics. Never put the raw cause in a public event.
  HookFailed(cause: Dynamic)
  /// The selected mode was evaluated against this exact proposal.
  ModeApplied(mode: Mode)
  /// The classifier supplied this result. The harness selects any reviewer.
  Classified(classification: Classification)
}

/// The classifier can request more scrutiny. It cannot authorize dispatch.
pub type Classification {
  /// Keep the rule allowance and proceed to the ordinary dispatch checks.
  Cleared
  /// Open a review using the approval requirement supplied by the harness.
  Refer(approval: Approval)
}

/// A pending classifier call bound to the effective arguments and revision.
pub opaque type ModelReview {
  /// Only an allowance can enter this state.
  ModelReview(model: Model, decision: ToolDecision)
}

/// The next step after applying the selected mode. No branch runs a tool.
pub type ModeResult {
  /// Continue with this outcome, including any earlier refusal or error.
  Evaluated(decision: ToolDecision)
  /// A trusted driver must resolve this review before continuing.
  ReviewWithModel(review: ModelReview)
}

type Context(services, context) {
  Context(
    binding: ToolBinding(services),
    policy: ToolPolicy(context),
    services: context,
  )
}

type Review {
  Review(
    request: ToolRequest,
    purpose: ToolPurpose,
    checks: List(ToolCheck),
    revisions: Set(ActionRevision),
    required: Option(Approval),
    rules: Set(Approval),
  )
}

/// Check the original proposal, each rewrite and the final input. A denial
/// stops the chain. Recheck authority at dispatch and use only the returned
/// proposal. Keep the ordered checks with this action and run.
///
/// ### Check a proposed tool input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorize_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{type ToolBinding}
/// import dream_agent/authorization.{
///   type ToolDecision, type ToolPolicy, authorize_tool,
/// }
/// import dream_agent/tool.{type ToolCall}
/// import gleam/json.{type Json}
///
/// pub fn authorize_input(
///   binding: ToolBinding(services),
///   policy: ToolPolicy(context),
///   context: context,
///   call: ToolCall,
///   arguments: Json,
/// ) -> ToolDecision {
///   authorize_tool(binding, policy, context, call:, arguments:)
/// }
/// ```
pub fn authorize_tool(
  binding: ToolBinding(services),
  policy: ToolPolicy(context),
  services: context,
  call call: ToolCall,
  arguments arguments: Json,
) -> ToolDecision {
  let request = ToolRequest(get_tool_ref(binding), call, arguments)
  let purpose = get_purpose(get_tool(binding))
  let review =
    Review(request, purpose, [], insert(new(), call.revision), None, new())
  let context = Context(binding, policy, services)
  validate_proposal(review, context, policy.before, None)
}

/// Apply the selected mode after rules and hooks. Preserve all evidence.
/// An outstanding review never goes to a classifier for clearance.
/// Plan presentation can only produce a pending plan. It cannot execute it.
///
/// ### Apply the selected permission mode <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ModeResult, type ToolDecision, apply_mode}
/// import dream_agent/permission.{type Mode}
///
/// pub fn check_mode(proposal: ToolDecision, mode: Mode) -> ModeResult {
///   apply_mode(proposal, mode:)
/// }
/// ```
pub fn apply_mode(proposal: ToolDecision, mode mode: Mode) -> ModeResult {
  let decision =
    ToolDecision(
      ..proposal,
      checks: append(proposal.checks, [ModeApplied(mode)]),
    )
  route_mode(decision, mode)
}

/// Check one managed operation inside the harness transaction. A previous
/// check never substitutes for this one. A failure to resolve authority or
/// save evidence stops the operation. Commit a refusal as an audited outcome.
/// Do not perform external effects from the transaction callback.
///
/// A direct owner may reopen a conversation without a matching rule. Audit
/// this as Allow with Unmatched and the resolved owner. An applicable denial
/// or review still applies. Return only items this person sent or was shown,
/// subject to current source access. Check ReadRuns separately for journals.
///
/// ### Check access at dispatch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{Dispatch}
/// import dream_agent/action.{type ActionRef, type ActionRevision}
/// import dream_agent/authorization.{
///   type ManagedResult, type ManagedStore, run_authorized,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn save_dispatch(
///   action: ActionRef,
///   store: ManagedStore(transaction, caller, receipt),
///   revision revision: ActionRevision,
///   by caller: caller,
/// ) -> Result(ManagedResult(receipt), Error(AgentError)) {
///   run_authorized(Dispatch(action, revision), store, by: caller)
/// }
/// ```
pub fn run_authorized(
  operation: Operation,
  store: ManagedStore(transaction, caller, value),
  by caller: caller,
) -> Result(ManagedResult(value), Error(AgentError)) {
  use authority <- try(store.load(store.transaction, operation, caller))
  apply_authority(operation, store, authority)
}

/// Require live owner consent in the same transaction as the operation.
/// Load current identity and policy through the store. The lock callback
/// must return the exact live row key, or None for unavailable consent.
/// Keep the row locked through commit. Consent grants no additional rights.
///
/// ### Verify consent before acting for an owner <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{type Operation}
/// import dream_agent/authorization.{
///   type ManagedResult, type ManagedStore, type StandInKey, run_stand_in,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn act_for_owner(
///   operation: Operation,
///   store: ManagedStore(transaction, caller, value),
///   caller: caller,
///   lock: fn(transaction, StandInKey) ->
///     Result(Option(StandInKey), Error(AgentError)),
/// ) -> Result(ManagedResult(value), Error(AgentError)) {
///   run_stand_in(operation, store, by: caller, lock:)
/// }
/// ```
pub fn run_stand_in(
  operation: Operation,
  store: ManagedStore(transaction, caller, value),
  by caller: caller,
  lock lock: fn(transaction, StandInKey) ->
    Result(Option(StandInKey), Error(AgentError)),
) -> Result(ManagedResult(value), Error(AgentError)) {
  use authority <- try(store.load(store.transaction, operation, caller))
  use checked <- try(load_consent(authority, store.transaction, lock))
  apply_authority(operation, store, checked)
}

/// Ask the trusted classifier adapter about the original bound request.
/// Charge and audit the call using the normal model path. A provider error
/// remains an error. Recheck the exact action under current authority at
/// dispatch even after clearance.
///
/// ### Review an allowed tool proposal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/classify_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{
///   type Classification, type ModelReview, type ToolDecision, run_model_review,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/hook.{type ToolRequest}
/// import dream_agent/provider.{type Model}
/// import dream_errors.{type Error}
///
/// pub fn classify_tool(
///   review: ModelReview,
///   service: context,
///   classify: fn(Model, ToolRequest, context) ->
///     Result(Classification, Error(AgentError)),
/// ) -> ToolDecision {
///   run_model_review(review, service, using: classify)
/// }
/// ```
pub fn run_model_review(
  review: ModelReview,
  service: context,
  using classify: fn(Model, ToolRequest, context) ->
    Result(Classification, Error(AgentError)),
) -> ToolDecision {
  let decision = review.decision
  case classify(review.model, decision.request, service) {
    Error(reason) -> ToolDecision(..decision, result: Error(reason))
    Ok(classification) ->
      ToolDecision(
        ..decision,
        checks: append(decision.checks, [Classified(classification)]),
        result: Ok(get_verdict_for_classification(classification)),
      )
  }
}

fn load_consent(
  authority: ManagedAuthority,
  transaction: transaction,
  lock: fn(transaction, StandInKey) ->
    Result(Option(StandInKey), Error(AgentError)),
) -> Result(ManagedAuthority, Error(AgentError)) {
  case authority {
    Inactive(..) -> Ok(authority)
    Current(
      Actor(StandingInFor(person, grant), [agent, ..]),
      organization,
      _,
      _,
    )
      if person.organization == organization
    ->
      load_grant(
        authority,
        transaction,
        lock,
        StandInKey(organization, grant, person.id, agent),
      )
    _ -> Ok(create_inactive_authority(authority))
  }
}

fn load_grant(
  authority: ManagedAuthority,
  transaction: transaction,
  lock: fn(transaction, StandInKey) ->
    Result(Option(StandInKey), Error(AgentError)),
  key: StandInKey,
) -> Result(ManagedAuthority, Error(AgentError)) {
  use found <- try(lock(transaction, key))
  Ok(validate_consent(authority, key, found))
}

fn validate_consent(
  authority: ManagedAuthority,
  key: StandInKey,
  found: Option(StandInKey),
) -> ManagedAuthority {
  case found == Some(key) {
    True -> authority
    False -> create_inactive_authority(authority)
  }
}

fn create_inactive_authority(authority: ManagedAuthority) -> ManagedAuthority {
  Inactive(
    authority.actor,
    authority.organization,
    authority.owner,
    "Stand-in unavailable",
  )
}

fn apply_authority(
  operation: Operation,
  store: ManagedStore(transaction, caller, value),
  authority: ManagedAuthority,
) -> Result(ManagedResult(value), Error(AgentError)) {
  let record = authorize_operation(operation, authority)
  use Nil <- try(store.record(store.transaction, record))
  handle_authority(record, store)
}

fn authorize_operation(
  operation: Operation,
  authority: ManagedAuthority,
) -> AuditRecord(Operation) {
  let action = Action(operation, authority.organization, authority.owner)
  case authority {
    Current(actor, _, _, rules) ->
      authorize_with_audit(rules, actor, action) |> apply_ownership
    Inactive(actor, _, _, reason) ->
      AuditRecord(actor, action, Deny(reason), InvalidScope)
  }
}

// The only implicit read is the signed-in person's own conversation.
// Unmatched preserves the absence of a rule in the recorded snapshot.
// Invalid scope, delegated actors and explicit refusals cannot qualify.
fn apply_ownership(record: AuditRecord(Operation)) -> AuditRecord(Operation) {
  case
    record.action.operation,
    record.actor,
    record.basis,
    record.action.owner
  {
    ReadConversation(_),
      Actor(ForPerson(person), []),
      Unmatched([]),
      Some(owner)
      if person.id == owner && person.organization == record.action.organization
    -> AuditRecord(..record, verdict: Allow)
    _, _, _, _ -> record
  }
}

fn handle_authority(
  record: AuditRecord(Operation),
  store: ManagedStore(transaction, caller, value),
) -> Result(ManagedResult(value), Error(AgentError)) {
  case record.verdict {
    Allow -> map(store.apply(store.transaction, record), Applied)
    Ask(approval) -> Ok(ReviewRequired(approval))
    Deny(reason) -> Ok(AccessDenied(reason))
  }
}

fn route_mode(decision: ToolDecision, mode: Mode) -> ModeResult {
  case decision.result, mode, decision.purpose {
    Ok(Ask(_)), DenyInsteadOfAsking, _
    | Ok(Allow), DenyInsteadOfAsking, PlanPresentation
    ->
      apply_refusal(
        decision,
        "This operation requires approval and asking is disabled.",
      )
    Ok(Allow), PlanOnly, Effectful | Ok(Ask(_)), PlanOnly, Effectful ->
      apply_refusal(decision, "Plan mode cannot run a write.")
    Ok(Allow), ModelReviewed(model), _ ->
      ReviewWithModel(ModelReview(model, decision))
    _, _, _ -> Evaluated(decision)
  }
}

fn get_verdict_for_classification(classification: Classification) -> Verdict {
  case classification {
    Cleared -> Allow
    Refer(approval) -> Ask(approval)
  }
}

fn apply_refusal(decision: ToolDecision, reason: String) -> ModeResult {
  Evaluated(ToolDecision(..decision, result: Ok(Deny(reason))))
}

fn validate_proposal(
  review: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
  replacement: Option(Json),
) -> ToolDecision {
  case
    build_call(
      get_tool(context.binding),
      arguments: to_string(unwrap(replacement, or: review.request.arguments)),
    ),
    replacement
  {
    Error(reason), _ -> build_decision(review, Error(reason))
    Ok(_), None -> authorize_proposal(review, context, hooks)
    Ok(_), Some(changed) -> handle_revision(review, context, hooks, changed)
  }
}

fn handle_revision(
  review: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
  arguments: Json,
) -> ToolDecision {
  case context.policy.revise(review.request, arguments, context.services) {
    Error(reason) -> build_decision(review, Error(reason))
    Ok(revision) -> apply_rewrite(review, context, hooks, arguments, revision)
  }
}

fn authorize_proposal(
  review: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
) -> ToolDecision {
  case context.policy.load(review.request, context.services) {
    Error(reason) -> build_decision(review, Error(reason))
    Ok(rules) -> apply_rules(review, context, hooks, rules)
  }
}

fn apply_rules(
  review: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
  rules: Rules(Operation),
) -> ToolDecision {
  let target =
    Action(
      CallTool(review.request.tool),
      context.policy.organization,
      context.policy.owner,
    )
  let call = review.request.call
  let record = authorize_with_audit(rules, call.actor, target)
  let checked = add_check(review, RulesChecked(call.revision, record))
  handle_verdict(checked, context, hooks, record.verdict)
}

fn handle_verdict(
  checked: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
  verdict: Verdict,
) -> ToolDecision {
  case verdict {
    Deny(_) -> build_decision(checked, Ok(verdict))
    Allow -> walk_hooks(checked, context, hooks)
    Ask(approval) ->
      walk_hooks(add_rule_review(checked, approval), context, hooks)
  }
}

fn add_rule_review(review: Review, approval: Approval) -> Review {
  case contains(review.rules, approval) {
    True -> review
    False ->
      Review(
        ..add_review(review, approval),
        rules: insert(review.rules, approval),
      )
  }
}

fn add_review(review: Review, approval: Approval) -> Review {
  case review.required {
    None -> Review(..review, required: Some(approval))
    Some(first) ->
      Review(..review, required: Some(Outstanding(first, approval)))
  }
}

fn walk_hooks(
  review: Review,
  context: Context(services, context),
  hooks: List(fn(ToolRequest, context) -> BeforeTool),
) -> ToolDecision {
  case hooks {
    [] -> build_decision(review, Ok(get_verdict(review.required)))
    [hook, ..rest] ->
      handle_hook(
        review,
        context,
        rest,
        run_hook(hook, review.request, context.services),
      )
  }
}

@external(erlang, "dream_agent_hook_ffi", "run")
fn run_hook(
  hook: fn(ToolRequest, context) -> BeforeTool,
  request: ToolRequest,
  services: context,
) -> Result(BeforeTool, Dynamic)

fn handle_hook(
  review: Review,
  context: Context(services, context),
  rest: List(fn(ToolRequest, context) -> BeforeTool),
  outcome: Result(BeforeTool, Dynamic),
) -> ToolDecision {
  case outcome {
    Error(reason) ->
      build_decision(
        add_check(review, HookFailed(reason)),
        Ok(Deny("Tool check failed.")),
      )
    Ok(DenyCall(message)) ->
      build_decision(add_check(review, HookDenied), Ok(Deny(message)))
    Ok(AllowCall) ->
      authorize_proposal(add_check(review, HookAllowed), context, rest)
    Ok(RequireApproval(approval)) ->
      authorize_proposal(
        add_review(add_check(review, HookRequested(approval)), approval),
        context,
        rest,
      )
    Ok(RewriteCall(arguments)) ->
      validate_proposal(review, context, rest, Some(arguments))
  }
}

fn apply_rewrite(
  review: Review,
  context: Context(services, context),
  rest: List(fn(ToolRequest, context) -> BeforeTool),
  arguments: Json,
  revision: ActionRevision,
) -> ToolDecision {
  case contains(review.revisions, revision) {
    True ->
      build_decision(
        add_check(review, RevisionReused(revision)),
        Ok(Deny("Tool rewrite reused an action revision.")),
      )
    False -> {
      let request = review.request
      let call = ToolCall(..request.call, revision:)
      let updated = ToolRequest(..request, call:, arguments:)
      let next =
        Review(
          ..review,
          request: updated,
          revisions: insert(review.revisions, revision),
        )
      authorize_proposal(
        add_check(next, ArgumentsRevised(revision)),
        context,
        rest,
      )
    }
  }
}

fn get_verdict(required: Option(Approval)) -> Verdict {
  case required {
    None -> Allow
    Some(approval) -> Ask(approval)
  }
}

fn add_check(review: Review, check: ToolCheck) -> Review {
  Review(..review, checks: [check, ..review.checks])
}

fn build_decision(
  review: Review,
  result: Result(Verdict, Error(AgentError)),
) -> ToolDecision {
  ToolDecision(review.request, review.purpose, reverse(review.checks), result)
}
