//// Budget transitions for run trees and shared organization accounts. The host serializes each transition
//// against the latest committed state. Commit it with the matching journal
//// operation before dispatch. Shared budgets also need a shared transaction.

import dream_access.{type Actor}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type RunId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/limit.{
  type Budget, type BudgetScope, type Cap, type InheritedBudget, type Limit,
  type ResolvedControls, type SpendMode, type TokenKind, CacheReadTokens,
  CacheWriteTokens, ConvertedCostCap, ConvertedCostLimit, CostCap, CostLimit,
  HelperBudget, HelperScope, InputTokens, MessageCap, MessageLimit,
  OrganizationBudget, OrganizationScope, OutputTokens, ReportedSpend, RequestCap,
  RequestLimit, Reservation, ResolvedControls, TokenCap, TokenLimit, ToolUseCap,
  ToolUseLimit, TotalTokens, TreeScope, get_caps,
}
import dream_agent/money.{
  type Conversion, type Microdollars, add_cost, apply_conversion,
  microdollars_to_int,
}
import dream_agent/outcome.{
  type Reason, AttemptConflict, AttemptNotFound, BudgetChanged, BudgetReached,
  BudgetScopeMismatch, ExposureUnbounded, InvalidUsage, ModelStepMismatch,
  PriceNotSet as NoPrice, ReceiptConflict,
}
import dream_agent/provider.{
  type BudgetEntry, type ModelAttempt, type ModelReceipt, BudgetEntry,
}
import dream_agent/usage.{
  type Cost, type Price, type Prices, type Usage, PriceNotSet, Priced, Usage,
  has_nonnegative_rates, usage_to_cost,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/list.{
  all, append, contains, fold, index_map, map, reverse, try_fold, unique,
}
import gleam/option.{
  type Option, None, Some, from_result, map as map_option, then,
}
import gleam/result.{try, unwrap}

/// Proven ceilings for disjoint token categories on the exact request.
/// None means the integration has no reliable evidence for this category.
/// Some(0) means the integration knows there is no such charge.
pub type TokenBounds {
  /// Count cache reads and writes separately from ordinary input.
  TokenBounds(
    input: Option(Int),
    output: Option(Int),
    cache_write: Option(Int),
    cache_read: Option(Int),
  )
}

type Sources {
  Sources(
    tokens: fn(ModelAttempt) -> TokenBounds,
    charges: fn(ModelAttempt, Prices) -> Option(List(Microdollars)),
    is_nondecreasing: fn(Conversion) -> Bool,
  )
}

/// Supply trustworthy upper bounds in each covered unit for this exact
/// model request. Unknown coverage is explicit. No estimate is a fallback.
pub type Bounds {
  /// Include provider charges, conversion and rounding as applicable.
  Bounds(
    cost: fn(ModelAttempt, Prices) -> Option(Microdollars),
    converted: fn(ModelAttempt, Prices, Conversion) -> Option(Int),
    tokens: fn(ModelAttempt, TokenKind) -> Option(Int),
  )
}

/// The slot identifies a declaration even when two caps look alike.
pub type Meter {
  /// The declared position belongs to the pinned budget.
  Meter(scope: BudgetScope, position: Int, limit: Limit)
}

/// Totals in the units of one constraint.
pub type Balance {
  /// Unknown counts outstanding reports with no reservation.
  Balance(meter: Meter, charged: Int, reserved: Int, unknown: Int)
}

/// One covered or unresolved quantity at a particular start.
pub type Exposure {
  /// Record the original amount held for this meter.
  Covered(meter: Meter, amount: Int)
  /// Reported accounting waits for the observed quantity.
  Unreported(meter: Meter)
}

/// Reconcile the actual charge even when a trusted bound failed.
pub type Breach {
  /// Both amounts are expressed in the meter's unit.
  Breach(meter: Meter, bound: Int, actual: Int)
}

/// Choose how an invalid usage report reaches the harness.
pub type Correction {
  /// Return a typed error. The original admission stays outstanding.
  ReturnInvalid
  /// Ask the trusted integration for verified counts for this exact report.
  /// Never send the model request again from this callback.
  VerifyUsage(
    check: fn(AttemptId, ModelReceipt) -> Result(Usage, Error(AgentError)),
  )
}

/// Usage facts retained independently from removable text.
pub type Record {
  /// An authorized tool dispatch consumed its slot at commit.
  ToolStarted
  /// The provider may have received the call. Keep every open exposure.
  AwaitingReceipt(exposures: List(Exposure))
  /// Keep the reported usage, priced evidence, initial exposure and faults.
  Reconciled(
    message_id: String,
    reported: Usage,
    cost: Cost,
    exposures: List(Exposure),
    breaches: List(Breach),
  )
}

/// The current organization policy returned by the trusted integration.
/// Each ID names a specific budget, including its accounting period.
pub type OrganizationLimits {
  /// Keep all applicable budgets. The integration selects their lifetimes.
  OrganizationLimits(organization: String, budgets: List(#(Uuid, Budget)))
}

/// Resolve the actor's current organization in the admission transaction.
pub type OrganizationPolicy(services) {
  /// A failed lookup must remain an error.
  OrganizationPolicy(
    services: services,
    load: fn(String, services) -> Result(OrganizationLimits, Error(AgentError)),
  )
}

/// Validated inputs for this admission. Reload on each new admission.
/// A successful lookup is separate from authorization to dispatch.
pub opaque type OrganizationControls {
  OrganizationControls(
    organization: String,
    root: RunId,
    controls: ResolvedControls(Uuid),
  )
}

/// Counters shared by roots in one organization. Replace this value only
/// when its accompanying journal write commits. Reload under the same lock.
pub opaque type OrganizationLedger {
  OrganizationLedger(
    organization: String,
    shared: Counters,
    trees: Dict(RunId, Ledger),
    attempts: Dict(AttemptId, RunId),
  )
}

type Counters {
  Counters(terms: Dict(BudgetScope, Budget), balances: Dict(Meter, Balance))
}

/// Keep the original budget terms and provider identity inside the tree.
pub opaque type Ledger {
  /// The ledger is immutable. Concurrent writers need an atomic store.
  Ledger(
    root: RunId,
    local: Counters,
    shared: Counters,
    attempts: Dict(AttemptId, Entry),
    receipts: Dict(#(String, String), AttemptId),
  )
}

type Entry {
  ToolEntry
  ModelEntry(key: Key, status: Status)
}

type Key {
  Key(reference: String, provider: String, model: String)
}

type Status {
  Pending(prices: Prices, charges: List(Charge))
  Paid(
    message_id: String,
    usage: Usage,
    cost: Cost,
    exposures: List(Exposure),
    breaches: List(Breach),
  )
}

type Charge {
  Charge(measure: Measure, exposure: Exposure)
}

type Measure {
  Dollars
  Converted(rate: Conversion)
  Tokens(kind: TokenKind)
}

type Pricing {
  Pricing(attempt: ModelAttempt, prices: Prices, bounds: Bounds)
}

type Work {
  ToolWork
  ModelWork(Pricing)
}

type Plan {
  Plan(ledger: Ledger, charges: List(Charge))
}

type Bill {
  Bill(usage: Usage, cost: Cost)
}

type Settlement {
  Settlement(ledger: Ledger, breaches: List(Breach))
}

type ResultFor(value) =
  Result(value, Error(AgentError))

/// Build reservation callbacks for an exact, effective provider request.
/// Supply pure evidence functions. Include every additional charge at its
/// rounded upper amount. Some([]) certifies there are no additional fees.
/// Confirm the exact conversion is nonnegative and nondecreasing across
/// the covered amounts before using it on an upper bound.
///
/// This computes admission evidence only. Retain reservations for any
/// additional fees until the integration has verified the full bill.
///
/// ### Compute upper bounds for the effective attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_attempt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{type Bounds, type TokenBounds, build_bounds}
/// import dream_agent/money.{type Conversion, type Microdollars}
/// import dream_agent/provider.{type ModelAttempt}
/// import dream_agent/usage.{type Prices}
/// import gleam/option.{type Option}
///
/// pub fn bound_attempt(
///   measure: fn(ModelAttempt) -> TokenBounds,
///   fees: fn(ModelAttempt, Prices) -> Option(List(Microdollars)),
///   verified: fn(Conversion) -> Bool,
/// ) -> Bounds {
///   build_bounds(tokens: measure, charges: fees, is_nondecreasing: verified)
/// }
/// ```
pub fn build_bounds(
  tokens tokens: fn(ModelAttempt) -> TokenBounds,
  charges charges: fn(ModelAttempt, Prices) -> Option(List(Microdollars)),
  is_nondecreasing is_nondecreasing: fn(Conversion) -> Bool,
) -> Bounds {
  let sources = Sources(tokens, charges, is_nondecreasing)
  // The ledger stores these callbacks to evaluate each applicable meter
  // against the actual attempt, price table and pinned conversion.
  Bounds(
    cost: fn(attempt, prices) { build_cost_bound(attempt, prices, sources) },
    converted: fn(attempt, prices, rate) {
      build_converted_bound(attempt, prices, rate, sources)
    },
    tokens: fn(attempt, kind) { get_token_bound(attempt, kind, sources) },
  )
}

/// Create an empty ledger for a new tree. Resume with the existing state.
///
/// ### Prepare the first model dispatch in a new tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tree_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Bounds, type Ledger, type Meter, create_ledger, start_model,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/limit.{type ResolvedControls}
/// import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
/// import dream_agent/usage.{type Prices}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
///
/// pub fn tree_budget(
///   root: RunId,
///   attempt: ModelAttempt,
///   controls: ResolvedControls(Uuid),
///   prices: Prices,
///   bounds: Bounds,
/// ) -> Result(#(Ledger, List(BudgetEntry(Meter))), Error(AgentError)) {
///   create_ledger(root)
///   |> start_model(attempt, controls, prices, bounds)
/// }
/// ```
pub fn create_ledger(root: RunId) -> Ledger {
  Ledger(root, create_counters(), create_counters(), new(), new())
}

/// Prepare one model start, with the budget entries for provider admission.
/// Return the entries only after committing the updated ledger and start
/// together. A refused admission changes no counter in any scope.
///
/// ### Prepare the first model dispatch in a new tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tree_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Bounds, type Ledger, type Meter, create_ledger, start_model,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/limit.{type ResolvedControls}
/// import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
/// import dream_agent/usage.{type Prices}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
///
/// pub fn tree_budget(
///   root: RunId,
///   attempt: ModelAttempt,
///   controls: ResolvedControls(Uuid),
///   prices: Prices,
///   bounds: Bounds,
/// ) -> Result(#(Ledger, List(BudgetEntry(Meter))), Error(AgentError)) {
///   create_ledger(root)
///   |> start_model(attempt, controls, prices, bounds)
/// }
/// ```
pub fn start_model(
  ledger: Ledger,
  attempt: ModelAttempt,
  controls: ResolvedControls(Uuid),
  prices: Prices,
  bounds: Bounds,
) -> Result(#(Ledger, List(BudgetEntry(Meter))), Error(AgentError)) {
  let work = ModelWork(Pricing(attempt, prices, bounds))
  use plan <- try(build_plan(ledger, attempt.id, controls, work))
  let request = attempt.request
  let key = Key(request.reference, request.model.provider, request.model.id)
  let charges = reverse(plan.charges)
  let entry = ModelEntry(key, Pending(prices, charges))
  Ok(#(add_entry(plan.ledger, attempt.id, entry), map(charges, create_entry)))
}

/// Apply only to an authorized tool start. A denied proposal never enters
/// this transition. Commit once per attempt even if the reply is lost.
///
/// ### Count a committed tool start <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{type Ledger, start_tool}
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{type ResolvedControls}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
///
/// pub fn tool_dispatch(
///   ledger: Ledger,
///   attempt: AttemptId,
///   controls: ResolvedControls(Uuid),
/// ) -> Result(Ledger, Error(AgentError)) {
///   start_tool(ledger, attempt, controls)
/// }
/// ```
pub fn start_tool(
  ledger: Ledger,
  attempt: AttemptId,
  controls: ResolvedControls(Uuid),
) -> Result(Ledger, Error(AgentError)) {
  use plan <- try(build_plan(ledger, attempt, controls, ToolWork))
  Ok(add_entry(plan.ledger, attempt, ToolEntry))
}

/// Apply confirmed evidence to the original start even after interruption.
/// A duplicate report is harmless. Never free exposure on a missing receipt.
///
/// ### Reconcile the original attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reconcile_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Correction, type Ledger, type Record, apply_receipt, get_record,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type ModelReceipt}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
/// import gleam/result.{try}
///
/// pub fn reconcile_usage(
///   ledger: Ledger,
///   receipt: ModelReceipt,
///   attempt id: AttemptId,
///   on_invalid policy: Correction,
/// ) -> Result(#(Ledger, Option(Record)), Error(AgentError)) {
///   use updated <- try(apply_receipt(
///     ledger,
///     receipt,
///     attempt: id,
///     on_invalid: policy,
///   ))
///   Ok(#(updated, get_record(updated, id)))
/// }
/// ```
pub fn apply_receipt(
  ledger: Ledger,
  receipt: ModelReceipt,
  attempt id: AttemptId,
  on_invalid policy: Correction,
) -> Result(Ledger, Error(AgentError)) {
  case get(ledger.attempts, id) {
    Ok(ModelEntry(key, status)) ->
      apply_report(ledger, id, key, status, receipt, policy)
    Ok(ToolEntry) | Error(Nil) -> Error(create_problem(ledger, AttemptNotFound))
  }
}

/// Read the declaration order for a scope. An unseen scope has no balances.
///
/// ### Read the balance of every cap in one scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{type Balance, type Ledger, get_balances}
/// import dream_agent/limit.{type BudgetScope}
///
/// pub fn check_usage(ledger: Ledger, scope: BudgetScope) -> List(Balance) {
///   get_balances(ledger, scope)
/// }
/// ```
pub fn get_balances(ledger: Ledger, scope: BudgetScope) -> List(Balance) {
  get_scope_balances(get_counters(ledger, scope), scope)
}

/// Look up evidence by billable attempt, independently of action identity.
///
/// ### Reconcile the original attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reconcile_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Correction, type Ledger, type Record, apply_receipt, get_record,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type ModelReceipt}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
/// import gleam/result.{try}
///
/// pub fn reconcile_usage(
///   ledger: Ledger,
///   receipt: ModelReceipt,
///   attempt id: AttemptId,
///   on_invalid policy: Correction,
/// ) -> Result(#(Ledger, Option(Record)), Error(AgentError)) {
///   use updated <- try(apply_receipt(
///     ledger,
///     receipt,
///     attempt: id,
///     on_invalid: policy,
///   ))
///   Ok(#(updated, get_record(updated, id)))
/// }
/// ```
pub fn get_record(ledger: Ledger, attempt: AttemptId) -> Option(Record) {
  case get(ledger.attempts, attempt) {
    Error(Nil) -> None
    Ok(ToolEntry) -> Some(ToolStarted)
    Ok(ModelEntry(_, Pending(_, charges))) ->
      Some(AwaitingReceipt(map(charges, get_exposure)))
    Ok(ModelEntry(_, Paid(message, raw, cost, exposures, faults))) ->
      Some(Reconciled(message, raw, cost, exposures, faults))
  }
}

/// Resolve current policy for the actor at run or dispatch admission.
/// Load inside the admission transaction. A failed lookup refuses work.
///
/// ### Check the current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_open.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/accounting.{
///   type OrganizationControls, type OrganizationLedger, type OrganizationPolicy,
///   create_organization_ledger, load_organization_controls,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/limit.{type ResolvedControls}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
///
/// pub fn new_account(actor: Actor) -> OrganizationLedger {
///   create_organization_ledger(by: actor)
/// }
///
/// pub fn check_scope(
///   root: RunId,
///   policy: OrganizationPolicy(services),
///   controls: ResolvedControls(Uuid),
///   actor: Actor,
/// ) -> Result(OrganizationControls, Error(AgentError)) {
///   load_organization_controls(root, policy, using: controls, by: actor)
/// }
/// ```
pub fn load_organization_controls(
  root: RunId,
  policy: OrganizationPolicy(services),
  using controls: ResolvedControls(Uuid),
  by actor: Actor,
) -> Result(OrganizationControls, Error(AgentError)) {
  let organization = get_organization(actor)
  use limits <- try(policy.load(organization, policy.services))
  use Nil <- try(require_organization(organization, limits.organization, root))
  let budgets = map(limits.budgets, create_inherited_budget)
  use validated <- try(try_fold(
    budgets,
    create_ledger(root),
    require_declared_budget,
  ))
  use Nil <- try(require_current_budgets(controls.inherited, validated))
  let effective =
    ResolvedControls(
      ..controls,
      inherited: unique(append(controls.inherited, budgets)),
    )
  Ok(OrganizationControls(organization, root, effective))
}

/// Start accounting for a new organization. Resume with its stored state.
///
/// ### Check the current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_open.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/accounting.{
///   type OrganizationControls, type OrganizationLedger, type OrganizationPolicy,
///   create_organization_ledger, load_organization_controls,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/limit.{type ResolvedControls}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
///
/// pub fn new_account(actor: Actor) -> OrganizationLedger {
///   create_organization_ledger(by: actor)
/// }
///
/// pub fn check_scope(
///   root: RunId,
///   policy: OrganizationPolicy(services),
///   controls: ResolvedControls(Uuid),
///   actor: Actor,
/// ) -> Result(OrganizationControls, Error(AgentError)) {
///   load_organization_controls(root, policy, using: controls, by: actor)
/// }
/// ```
pub fn create_organization_ledger(by actor: Actor) -> OrganizationLedger {
  OrganizationLedger(get_organization(actor), create_counters(), new(), new())
}

/// Check all affected budgets and return the provider's admission evidence.
/// Commit the new organization state and authorized dispatch atomically.
///
/// ### Admit one organization dispatch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Bounds, type Meter, type OrganizationControls, type OrganizationLedger,
///   start_organization_model, start_organization_tool,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
/// import dream_agent/usage.{type Prices}
/// import dream_errors.{type Error}
///
/// pub fn admit_request(
///   account: OrganizationLedger,
///   attempt: ModelAttempt,
///   controls: OrganizationControls,
///   prices: Prices,
///   bounds: Bounds,
/// ) -> Result(#(OrganizationLedger, List(BudgetEntry(Meter))), Error(AgentError)) {
///   start_organization_model(account, attempt, controls, prices, bounds)
/// }
///
/// pub fn admit_tool(
///   account: OrganizationLedger,
///   attempt: AttemptId,
///   controls: OrganizationControls,
/// ) -> Result(OrganizationLedger, Error(AgentError)) {
///   start_organization_tool(account, attempt, controls)
/// }
/// ```
pub fn start_organization_model(
  account: OrganizationLedger,
  attempt: ModelAttempt,
  admission: OrganizationControls,
  prices: Prices,
  bounds: Bounds,
) -> Result(#(OrganizationLedger, List(BudgetEntry(Meter))), Error(AgentError)) {
  use ledger <- try(require_tree(account, admission, attempt.id))
  use #(next, entries) <- try(start_model(
    ledger,
    attempt,
    admission.controls,
    prices,
    bounds,
  ))
  Ok(#(set_tree(account, next, attempt.id), entries))
}

/// Count a committed tool start in the tree and its organization together.
///
/// ### Admit one organization dispatch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/accounting.{
///   type Bounds, type Meter, type OrganizationControls, type OrganizationLedger,
///   start_organization_model, start_organization_tool,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
/// import dream_agent/usage.{type Prices}
/// import dream_errors.{type Error}
///
/// pub fn admit_request(
///   account: OrganizationLedger,
///   attempt: ModelAttempt,
///   controls: OrganizationControls,
///   prices: Prices,
///   bounds: Bounds,
/// ) -> Result(#(OrganizationLedger, List(BudgetEntry(Meter))), Error(AgentError)) {
///   start_organization_model(account, attempt, controls, prices, bounds)
/// }
///
/// pub fn admit_tool(
///   account: OrganizationLedger,
///   attempt: AttemptId,
///   controls: OrganizationControls,
/// ) -> Result(OrganizationLedger, Error(AgentError)) {
///   start_organization_tool(account, attempt, controls)
/// }
/// ```
pub fn start_organization_tool(
  account: OrganizationLedger,
  attempt: AttemptId,
  admission: OrganizationControls,
) -> Result(OrganizationLedger, Error(AgentError)) {
  use ledger <- try(require_tree(account, admission, attempt))
  use next <- try(start_tool(ledger, attempt, admission.controls))
  Ok(set_tree(account, next, attempt))
}

/// Route late usage to the original tree and budget identities. Verify the
/// receipt against its organization and attempt before calling this function.
///
/// ### Inspect and reconcile organization usage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/accounting.{
///   type Balance, type Correction, type OrganizationLedger, type Record,
///   apply_organization_receipt, get_organization_balances, get_organization_record,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/provider.{type ModelReceipt}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
/// import gleam/option.{type Option}
///
/// pub fn settle_usage(
///   account: OrganizationLedger,
///   receipt: ModelReceipt,
///   id: AttemptId,
///   policy: Correction,
///   actor: Actor,
/// ) -> Result(OrganizationLedger, Error(AgentError)) {
///   apply_organization_receipt(
///     account,
///     receipt,
///     attempt: id,
///     on_invalid: policy,
///     by: actor,
///   )
/// }
///
/// pub fn shared_balances(
///   account: OrganizationLedger,
///   budget: Uuid,
/// ) -> List(Balance) {
///   get_organization_balances(account, budget)
/// }
///
/// pub fn original_record(
///   account: OrganizationLedger,
///   attempt: AttemptId,
/// ) -> Option(#(RunId, Record)) {
///   get_organization_record(account, attempt)
/// }
/// ```
pub fn apply_organization_receipt(
  account: OrganizationLedger,
  receipt: ModelReceipt,
  attempt id: AttemptId,
  on_invalid policy: Correction,
  by actor: Actor,
) -> Result(OrganizationLedger, Error(AgentError)) {
  use Nil <- try(require_account(account, actor))
  use root <- try(find_root(account, id))
  let ledger = get_tree(account, root)
  use next <- try(apply_receipt(
    ledger,
    receipt,
    attempt: id,
    on_invalid: policy,
  ))
  Ok(set_tree(account, next, id))
}

/// Inspect posted, reserved and unresolved quantities for one shared budget.
///
/// ### Inspect and reconcile organization usage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/accounting.{
///   type Balance, type Correction, type OrganizationLedger, type Record,
///   apply_organization_receipt, get_organization_balances, get_organization_record,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/provider.{type ModelReceipt}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
/// import gleam/option.{type Option}
///
/// pub fn settle_usage(
///   account: OrganizationLedger,
///   receipt: ModelReceipt,
///   id: AttemptId,
///   policy: Correction,
///   actor: Actor,
/// ) -> Result(OrganizationLedger, Error(AgentError)) {
///   apply_organization_receipt(
///     account,
///     receipt,
///     attempt: id,
///     on_invalid: policy,
///     by: actor,
///   )
/// }
///
/// pub fn shared_balances(
///   account: OrganizationLedger,
///   budget: Uuid,
/// ) -> List(Balance) {
///   get_organization_balances(account, budget)
/// }
///
/// pub fn original_record(
///   account: OrganizationLedger,
///   attempt: AttemptId,
/// ) -> Option(#(RunId, Record)) {
///   get_organization_record(account, attempt)
/// }
/// ```
pub fn get_organization_balances(
  account: OrganizationLedger,
  budget: Uuid,
) -> List(Balance) {
  get_scope_balances(account.shared, OrganizationScope(budget))
}

/// Resolve the original root and typed attempt evidence without another dispatch.
///
/// ### Inspect and reconcile organization usage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/accounting.{
///   type Balance, type Correction, type OrganizationLedger, type Record,
///   apply_organization_receipt, get_organization_balances, get_organization_record,
/// }
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/provider.{type ModelReceipt}
/// import dream_errors.{type Error}
/// import dream_uuid.{type Uuid}
/// import gleam/option.{type Option}
///
/// pub fn settle_usage(
///   account: OrganizationLedger,
///   receipt: ModelReceipt,
///   id: AttemptId,
///   policy: Correction,
///   actor: Actor,
/// ) -> Result(OrganizationLedger, Error(AgentError)) {
///   apply_organization_receipt(
///     account,
///     receipt,
///     attempt: id,
///     on_invalid: policy,
///     by: actor,
///   )
/// }
///
/// pub fn shared_balances(
///   account: OrganizationLedger,
///   budget: Uuid,
/// ) -> List(Balance) {
///   get_organization_balances(account, budget)
/// }
///
/// pub fn original_record(
///   account: OrganizationLedger,
///   attempt: AttemptId,
/// ) -> Option(#(RunId, Record)) {
///   get_organization_record(account, attempt)
/// }
/// ```
pub fn get_organization_record(
  account: OrganizationLedger,
  attempt: AttemptId,
) -> Option(#(RunId, Record)) {
  use root <- then(from_result(get(account.attempts, attempt)))
  use record <- then(get_record(get_tree(account, root), attempt))
  Some(#(root, record))
}

fn create_counters() -> Counters {
  Counters(new(), new())
}

fn get_counters(ledger: Ledger, scope: BudgetScope) -> Counters {
  case scope {
    OrganizationScope(_) -> ledger.shared
    TreeScope(_) | HelperScope(_) -> ledger.local
  }
}

fn set_counters(
  ledger: Ledger,
  scope: BudgetScope,
  counters: Counters,
) -> Ledger {
  case scope {
    OrganizationScope(_) -> Ledger(..ledger, shared: counters)
    TreeScope(_) | HelperScope(_) -> Ledger(..ledger, local: counters)
  }
}

fn create_inherited_budget(pair: #(Uuid, Budget)) -> InheritedBudget(Uuid) {
  OrganizationBudget(pair.0, pair.1)
}

fn require_organization(
  expected: String,
  actual: String,
  root: RunId,
) -> ResultFor(Nil) {
  case expected == actual {
    True -> Ok(Nil)
    False -> Error(create_budget_problem(root, BudgetScopeMismatch))
  }
}

fn require_account(
  account: OrganizationLedger,
  actor: Actor,
) -> ResultFor(Nil) {
  case get_organization(actor) == account.organization {
    True -> Ok(Nil)
    False -> Error(create_error(BudgetScopeMismatch))
  }
}

fn require_declared_budget(
  ledger: Ledger,
  declared: InheritedBudget(Uuid),
) -> ResultFor(Ledger) {
  let #(scope, terms) = create_scope(declared)
  require_terms(ledger, scope, terms)
}

fn require_current_budgets(
  inherited: List(InheritedBudget(Uuid)),
  validated: Ledger,
) -> ResultFor(Nil) {
  // all supplies one inherited declaration at a time.
  case all(inherited, fn(item) { is_current_budget(item, validated.shared) }) {
    True -> Ok(Nil)
    False -> Error(create_problem(validated, BudgetScopeMismatch))
  }
}

fn is_current_budget(item: InheritedBudget(Uuid), counters: Counters) -> Bool {
  case item {
    HelperBudget(..) -> True
    OrganizationBudget(id, terms) ->
      get(counters.terms, OrganizationScope(id)) == Ok(terms)
  }
}

fn find_root(account: OrganizationLedger, id: AttemptId) -> ResultFor(RunId) {
  case get(account.attempts, id) {
    Error(Nil) -> Error(create_error(AttemptNotFound))
    Ok(root) -> Ok(root)
  }
}

fn get_tree(account: OrganizationLedger, root: RunId) -> Ledger {
  let tree = unwrap(get(account.trees, root), create_ledger(root))
  Ledger(..tree, shared: account.shared)
}

fn require_tree(
  account: OrganizationLedger,
  admission: OrganizationControls,
  id: AttemptId,
) -> ResultFor(Ledger) {
  use Nil <- try(require_organization(
    account.organization,
    admission.organization,
    admission.root,
  ))
  let ledger = get_tree(account, admission.root)
  case has_key(account.attempts, id) {
    True -> Error(create_problem(ledger, AttemptConflict))
    False -> Ok(ledger)
  }
}

fn set_tree(
  account: OrganizationLedger,
  ledger: Ledger,
  id: AttemptId,
) -> OrganizationLedger {
  // Only the account owns the current shared counters. Keeping a stale copy
  // with every tree would retain old snapshots after a later settlement.
  let local = Ledger(..ledger, shared: create_counters())
  OrganizationLedger(
    ..account,
    shared: ledger.shared,
    trees: insert(account.trees, ledger.root, local),
    attempts: insert(account.attempts, id, ledger.root),
  )
}

fn get_scope_balances(counters: Counters, scope: BudgetScope) -> List(Balance) {
  case get(counters.terms, scope) {
    Error(Nil) -> []
    // index_map supplies a cap and its declaration position.
    Ok(terms) ->
      index_map(get_caps(terms), fn(cap, position) {
        get_position(counters, scope, cap, position)
      })
  }
}

fn get_current_balance(counters: Counters, meter: Meter) -> Balance {
  unwrap(get(counters.balances, meter), Balance(meter, 0, 0, 0))
}

fn get_token_bound(
  attempt: ModelAttempt,
  kind: TokenKind,
  sources: Sources,
) -> Option(Int) {
  get_token_amount(sources.tokens(attempt), kind)
}

fn get_token_amount(bounds: TokenBounds, kind: TokenKind) -> Option(Int) {
  case kind {
    InputTokens -> get_count(bounds.input)
    OutputTokens -> get_count(bounds.output)
    CacheReadTokens -> get_count(bounds.cache_read)
    CacheWriteTokens -> get_count(bounds.cache_write)
    TotalTokens -> map_option(build_usage_bound(bounds), count_tokens(_, kind))
  }
}

fn get_count(count: Option(Int)) -> Option(Int) {
  case count {
    Some(value) if value >= 0 -> count
    _ -> None
  }
}

fn build_usage_bound(bounds: TokenBounds) -> Option(Usage) {
  use input <- then(get_count(bounds.input))
  use output <- then(get_count(bounds.output))
  use write <- then(get_count(bounds.cache_write))
  use read <- then(get_count(bounds.cache_read))
  Some(Usage(input, output, write, read, 0, 0))
}

fn build_cost_bound(
  attempt: ModelAttempt,
  prices: Prices,
  sources: Sources,
) -> Option(Microdollars) {
  use usage <- then(build_usage_bound(sources.tokens(attempt)))
  let model = attempt.request.model
  let cost =
    usage_to_cost(usage, prices, provider: model.provider, model: model.id)
  use amount <- then(get_priced_bound(cost))
  use fees <- then(sources.charges(attempt, prices))
  case all(fees, is_nonnegative) {
    True -> Some(fold(fees, amount, add_cost))
    False -> None
  }
}

fn get_priced_bound(cost: Cost) -> Option(Microdollars) {
  case cost {
    PriceNotSet(..) -> None
    Priced(price: price, amount: amount, ..) -> get_rate_bound(price, amount)
  }
}

fn get_rate_bound(price: Price, amount: Microdollars) -> Option(Microdollars) {
  case has_nonnegative_rates(price) {
    True -> Some(amount)
    False -> None
  }
}

fn is_nonnegative(amount: Microdollars) -> Bool {
  is_count(microdollars_to_int(amount))
}

fn build_converted_bound(
  attempt: ModelAttempt,
  prices: Prices,
  rate: Conversion,
  sources: Sources,
) -> Option(Int) {
  case sources.is_nondecreasing(rate) {
    False -> None
    True ->
      get_count(
        map_option(build_cost_bound(attempt, prices, sources), count_units(
          _,
          rate,
        )),
      )
  }
}

fn create_entry(charge: Charge) -> BudgetEntry(Meter) {
  case charge.exposure {
    Covered(meter, _) -> BudgetEntry(meter, Reservation)
    Unreported(meter) -> BudgetEntry(meter, ReportedSpend)
  }
}

fn add_entry(ledger: Ledger, id: AttemptId, entry: Entry) -> Ledger {
  Ledger(..ledger, attempts: insert(ledger.attempts, id, entry))
}

fn build_plan(
  ledger: Ledger,
  id: AttemptId,
  controls: ResolvedControls(Uuid),
  work: Work,
) -> ResultFor(Plan) {
  use Nil <- try(validate_attempt(ledger, id))
  let tree = #(TreeScope(ledger.root), controls.tree)
  let scopes = unique(map(controls.inherited, create_scope))
  // try_fold supplies only the accumulated plan and the next scope.
  try_fold([tree, ..scopes], Plan(ledger, []), fn(plan, scope) {
    apply_scope(plan, scope, work)
  })
}

fn validate_attempt(ledger: Ledger, id: AttemptId) -> ResultFor(Nil) {
  case has_key(ledger.attempts, id) {
    True -> Error(create_problem(ledger, AttemptConflict))
    False -> Ok(Nil)
  }
}

fn create_scope(inherited: InheritedBudget(Uuid)) -> #(BudgetScope, Budget) {
  case inherited {
    HelperBudget(id, terms) -> #(HelperScope(id), terms)
    OrganizationBudget(id, terms) -> #(OrganizationScope(id), terms)
  }
}

fn apply_scope(
  plan: Plan,
  pair: #(BudgetScope, Budget),
  work: Work,
) -> ResultFor(Plan) {
  let #(scope, terms) = pair
  use ledger <- try(require_terms(plan.ledger, scope, terms))
  // index_map supplies only the cap and its position.
  let caps =
    index_map(get_caps(terms), fn(cap, position) {
      create_line(scope, cap, position)
    })
  // try_fold supplies only the plan and the current cap.
  try_fold(caps, Plan(..plan, ledger:), fn(current, line) {
    apply_cap(current, line, work)
  })
}

fn require_terms(
  ledger: Ledger,
  scope: BudgetScope,
  budget: Budget,
) -> ResultFor(Ledger) {
  match_terms(ledger, scope, budget, get_counters(ledger, scope))
}

fn match_terms(
  ledger: Ledger,
  scope: BudgetScope,
  budget: Budget,
  counters: Counters,
) -> ResultFor(Ledger) {
  case get(counters.terms, scope) {
    Error(Nil) ->
      Ok(set_counters(
        ledger,
        scope,
        Counters(..counters, terms: insert(counters.terms, scope, budget)),
      ))
    Ok(previous) if previous == budget -> Ok(ledger)
    Ok(_) -> Error(create_problem(ledger, BudgetChanged(scope)))
  }
}

fn create_line(scope: BudgetScope, cap: Cap, position: Int) -> #(Meter, Cap) {
  #(Meter(scope, position, cap_to_limit(cap)), cap)
}

fn cap_to_limit(cap: Cap) -> Limit {
  case cap {
    CostCap(mode, amount) -> CostLimit(amount, mode)
    ConvertedCostCap(mode, amount, rate) ->
      ConvertedCostLimit(amount, rate.unit, mode)
    TokenCap(mode, kind, count) -> TokenLimit(kind, count, mode)
    RequestCap(count) -> RequestLimit(count)
    ToolUseCap(count) -> ToolUseLimit(count)
    MessageCap(policy) -> MessageLimit(policy)
  }
}

fn get_position(
  counters: Counters,
  scope: BudgetScope,
  cap: Cap,
  position: Int,
) -> Balance {
  get_current_balance(counters, Meter(scope, position, cap_to_limit(cap)))
}

fn get_balance(ledger: Ledger, meter: Meter) -> Balance {
  get_current_balance(get_counters(ledger, meter.scope), meter)
}

fn set_balance(ledger: Ledger, balance: Balance) -> Ledger {
  let scope = balance.meter.scope
  let counters = get_counters(ledger, scope)
  set_counters(
    ledger,
    scope,
    Counters(
      ..counters,
      balances: insert(counters.balances, balance.meter, balance),
    ),
  )
}

fn apply_cap(plan: Plan, line: #(Meter, Cap), work: Work) -> ResultFor(Plan) {
  case work, line.1 {
    ToolWork, ToolUseCap(count) -> apply_dispatch(plan, line.0, count)
    ToolWork, _ -> Ok(plan)
    ModelWork(..), ToolUseCap(_) | ModelWork(..), MessageCap(_) -> Ok(plan)
    ModelWork(..), RequestCap(count) -> apply_dispatch(plan, line.0, count)
    ModelWork(basis), CostCap(mode, amount) ->
      apply_cost(
        plan,
        line.0,
        Dollars,
        basis,
        mode,
        microdollars_to_int(amount),
      )
    ModelWork(basis), ConvertedCostCap(mode, amount, rate) ->
      apply_cost(plan, line.0, Converted(rate), basis, mode, amount)
    ModelWork(basis), TokenCap(mode, kind, count) ->
      apply_mode(plan, line.0, Tokens(kind), basis, mode, count)
  }
}

fn apply_dispatch(plan: Plan, meter: Meter, count: Int) -> ResultFor(Plan) {
  let balance = get_balance(plan.ledger, meter)
  use Nil <- try(require_room(plan.ledger, meter, balance.charged < count))
  let next = Balance(..balance, charged: balance.charged + 1)
  Ok(Plan(..plan, ledger: set_balance(plan.ledger, next)))
}

fn apply_cost(
  plan: Plan,
  meter: Meter,
  measure: Measure,
  basis: Pricing,
  mode: SpendMode,
  amount: Int,
) -> ResultFor(Plan) {
  let model = basis.attempt.request.model
  let cost =
    usage_to_cost(
      Usage(0, 0, 0, 0, 0, 0),
      basis.prices,
      provider: model.provider,
      model: model.id,
    )
  use _ <- try(require_amount(plan.ledger, cost))
  apply_mode(plan, meter, measure, basis, mode, amount)
}

fn require_amount(ledger: Ledger, cost: Cost) -> ResultFor(Microdollars) {
  case cost {
    PriceNotSet(provider, model, _, _) ->
      Error(create_problem(ledger, NoPrice(provider, model)))
    Priced(amount: value, ..) -> Ok(value)
  }
}

fn apply_mode(
  plan: Plan,
  meter: Meter,
  measure: Measure,
  basis: Pricing,
  mode: SpendMode,
  amount: Int,
) -> ResultFor(Plan) {
  let balance = get_balance(plan.ledger, meter)
  case mode {
    ReportedSpend -> apply_reported(plan, balance, measure, amount)
    Reservation ->
      apply_bound(plan, balance, measure, amount, build_bound(basis, measure))
  }
}

fn apply_reported(
  plan: Plan,
  balance: Balance,
  measure: Measure,
  amount: Int,
) -> ResultFor(Plan) {
  use Nil <- try(require_room(
    plan.ledger,
    balance.meter,
    balance.charged < amount,
  ))
  let next = Balance(..balance, unknown: balance.unknown + 1)
  Ok(add_charge(plan, next, Charge(measure, Unreported(balance.meter))))
}

fn apply_bound(
  plan: Plan,
  balance: Balance,
  measure: Measure,
  amount: Int,
  bound: Option(Int),
) -> ResultFor(Plan) {
  use held <- try(require_bound(plan.ledger, bound))
  let total = balance.charged + balance.reserved + held
  use Nil <- try(require_room(plan.ledger, balance.meter, total <= amount))
  let next = Balance(..balance, reserved: balance.reserved + held)
  Ok(add_charge(plan, next, Charge(measure, Covered(balance.meter, held))))
}

fn add_charge(plan: Plan, balance: Balance, charge: Charge) -> Plan {
  Plan(set_balance(plan.ledger, balance), [charge, ..plan.charges])
}

fn require_bound(ledger: Ledger, bound: Option(Int)) -> ResultFor(Int) {
  case get_count(bound) {
    Some(value) -> Ok(value)
    None -> Error(create_problem(ledger, ExposureUnbounded))
  }
}

fn require_room(ledger: Ledger, meter: Meter, fits: Bool) -> ResultFor(Nil) {
  case fits {
    True -> Ok(Nil)
    False ->
      Error(create_problem(ledger, BudgetReached(meter.scope, meter.limit)))
  }
}

fn build_bound(basis: Pricing, measure: Measure) -> Option(Int) {
  case measure {
    Dollars ->
      map_option(
        basis.bounds.cost(basis.attempt, basis.prices),
        microdollars_to_int,
      )
    Converted(rate) -> basis.bounds.converted(basis.attempt, basis.prices, rate)
    Tokens(kind) -> basis.bounds.tokens(basis.attempt, kind)
  }
}

fn get_exposure(charge: Charge) -> Exposure {
  charge.exposure
}

fn apply_report(
  ledger: Ledger,
  id: AttemptId,
  key: Key,
  status: Status,
  receipt: ModelReceipt,
  policy: Correction,
) -> ResultFor(Ledger) {
  let reported = Key(receipt.reference, receipt.provider, receipt.model_id)
  case reported == key {
    False -> Error(create_problem(ledger, ModelStepMismatch))
    True -> apply_status(ledger, id, key, status, receipt, policy)
  }
}

fn apply_status(
  ledger: Ledger,
  id: AttemptId,
  key: Key,
  status: Status,
  receipt: ModelReceipt,
  policy: Correction,
) -> ResultFor(Ledger) {
  case status {
    Paid(message, raw, cost, _, _) ->
      match_report(ledger, message, raw, cost, receipt)
    Pending(prices, charges) ->
      apply_pending(ledger, id, key, receipt, prices, charges, policy)
  }
}

fn match_report(
  ledger: Ledger,
  message: String,
  raw: Usage,
  cost: Cost,
  receipt: ModelReceipt,
) -> ResultFor(Ledger) {
  let reported = receipt.response.usage
  case
    message == receipt.response.message_id,
    contains([raw, cost.usage], reported)
  {
    True, True -> Ok(ledger)
    _, _ -> Error(create_problem(ledger, ReceiptConflict))
  }
}

fn apply_pending(
  ledger: Ledger,
  id: AttemptId,
  key: Key,
  receipt: ModelReceipt,
  prices: Prices,
  charges: List(Charge),
  policy: Correction,
) -> ResultFor(Ledger) {
  let message = receipt.response.message_id
  use claimed <- try(add_receipt(ledger, id, key.provider, message))
  use usage <- try(require_usage(ledger, id, receipt, policy))
  let cost =
    usage_to_cost(usage, prices, provider: key.provider, model: key.model)
  let bill = Bill(usage, cost)
  // try_fold supplies only the accumulated settlement and its next charge.
  use result <- try(
    try_fold(charges, Settlement(claimed, []), fn(current, charge) {
      apply_charge(current, charge, bill)
    }),
  )
  let status =
    Paid(
      message,
      receipt.response.usage,
      cost,
      map(charges, get_exposure),
      reverse(result.breaches),
    )
  Ok(add_entry(result.ledger, id, ModelEntry(key, status)))
}

fn require_usage(
  ledger: Ledger,
  id: AttemptId,
  receipt: ModelReceipt,
  policy: Correction,
) -> ResultFor(Usage) {
  case is_valid(receipt.response.usage), policy {
    True, _ -> Ok(receipt.response.usage)
    False, ReturnInvalid -> Error(create_problem(ledger, InvalidUsage))
    False, VerifyUsage(check) -> validate_correction(ledger, check(id, receipt))
  }
}

fn validate_correction(
  ledger: Ledger,
  correction: ResultFor(Usage),
) -> ResultFor(Usage) {
  use usage <- try(correction)
  case is_valid(usage) {
    True -> Ok(usage)
    False -> Error(create_problem(ledger, InvalidUsage))
  }
}

fn is_valid(usage: Usage) -> Bool {
  all(
    [
      usage.input_tokens,
      usage.output_tokens,
      usage.cache_read_tokens,
      usage.cache_write_tokens,
      usage.requests,
      usage.tool_uses,
    ],
    is_count,
  )
}

fn is_count(value: Int) -> Bool {
  value >= 0
}

fn add_receipt(
  ledger: Ledger,
  id: AttemptId,
  provider: String,
  message: String,
) -> ResultFor(Ledger) {
  case message {
    "" -> Ok(ledger)
    _ -> add_identity(ledger, id, #(provider, message))
  }
}

fn add_identity(
  ledger: Ledger,
  id: AttemptId,
  key: #(String, String),
) -> ResultFor(Ledger) {
  case has_key(ledger.receipts, key) {
    True -> Error(create_problem(ledger, ReceiptConflict))
    False -> Ok(Ledger(..ledger, receipts: insert(ledger.receipts, key, id)))
  }
}

fn apply_charge(
  result: Settlement,
  charge: Charge,
  bill: Bill,
) -> ResultFor(Settlement) {
  use amount <- try(get_amount(result.ledger, charge.measure, bill))
  let balance = get_balance(result.ledger, charge.exposure.meter)
  let posted = Balance(..balance, charged: balance.charged + amount)
  case charge.exposure {
    Covered(_, bound) -> Ok(apply_covered(result, posted, amount, bound))
    Unreported(_) ->
      Ok(
        Settlement(
          ..result,
          ledger: set_balance(
            result.ledger,
            Balance(..posted, unknown: posted.unknown - 1),
          ),
        ),
      )
  }
}

fn get_amount(ledger: Ledger, measure: Measure, bill: Bill) -> ResultFor(Int) {
  case measure {
    Tokens(kind) -> Ok(count_tokens(bill.usage, kind))
    Dollars ->
      result.map(require_amount(ledger, bill.cost), microdollars_to_int)
    Converted(rate) ->
      result.map(require_amount(ledger, bill.cost), count_units(_, rate))
  }
}

fn count_units(amount: Microdollars, rate: Conversion) -> Int {
  apply_conversion(amount, rate).amount
}

fn count_tokens(usage: Usage, kind: TokenKind) -> Int {
  case kind {
    InputTokens -> usage.input_tokens
    OutputTokens -> usage.output_tokens
    CacheReadTokens -> usage.cache_read_tokens
    CacheWriteTokens -> usage.cache_write_tokens
    TotalTokens ->
      usage.input_tokens
      + usage.output_tokens
      + usage.cache_write_tokens
      + usage.cache_read_tokens
  }
}

fn apply_covered(
  result: Settlement,
  posted: Balance,
  amount: Int,
  bound: Int,
) -> Settlement {
  let balance = Balance(..posted, reserved: posted.reserved - bound)
  let ledger = set_balance(result.ledger, balance)
  case amount > bound {
    True ->
      Settlement(ledger, [
        Breach(posted.meter, bound, amount),
        ..result.breaches
      ])
    False -> Settlement(ledger, result.breaches)
  }
}

fn create_problem(ledger: Ledger, reason: Reason) -> Error(AgentError) {
  create_budget_problem(ledger.root, reason)
}

fn create_budget_problem(root: RunId, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(root), None, reason))
}
