//// Move one active run within a session. Every callback belongs to a
//// trusted transaction. Commit audit outcomes and successful writes, roll
//// back errors and obtain fresh history again before any later model call.

import dream_access.{type AudienceAccess}
import dream_agent/access.{Handoff}
import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/authorization.{
  type ManagedResult, type ManagedStore, AccessDenied, Applied, ReviewRequired,
  run_authorized,
}
import dream_agent/config.{
  type Definition, type Pin, type Registry, find_active_pin, require_definition,
}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type InputSource, type Run, Run, create_run_error}
import dream_agent/history.{
  type History, type Selection, load_history, require_organization,
}
import dream_agent/identity.{type RunVersion}
import dream_agent/outcome.{Finished, OwnershipLost, RunChanged, RunFinished}
import dream_agent/sharing.{require_readers}
import dream_agent/subagent.{type TreeClaim}
import dream_errors.{type Error}
import gleam/result.{try}

/// The source snapshot, tree generation and distinct triggering input.
pub type HandoffRequest {
  /// An agent change does not imply a change of server or input order.
  HandoffRequest(run: Run, claim: TreeClaim, source: InputSource)
}

/// Read under the lock after authorization for the exact run and new pin.
pub type HandoffScope {
  /// Resolve the receiving audience and every reader from current grants.
  HandoffScope(current: Run, claim: TreeClaim, audience: AudienceAccess)
}

/// Bind a history read to the authorized session and next speaker.
pub type HandoffRead(transaction) {
  /// Scope the query to the recorded session in this transaction.
  HandoffRead(transaction: transaction, current: Run, destination: Pin)
}

/// Transactional operations over one session. Authority checks and records
/// the verdict. Its protected callback returns the current scope. Read
/// applies the whole receiving audience in one query before fetching bodies.
pub type HandoffStore(transaction, caller, services) {
  /// Save verifies the live lease, generation, source, caller, audience,
  /// pin and version under lock. Append the speaker transition, update the
  /// active pin and return a fresh version. Leave pending positions intact.
  HandoffStore(
    registry: Registry(services),
    authority: ManagedStore(transaction, caller, HandoffScope),
    read: fn(HandoffRead(transaction), AudienceAccess) ->
      Result(Selection, Error(AgentError)),
    save: fn(transaction, HandoffRequest, Pin) ->
      Result(RunVersion, Error(AgentError)),
  )
}

/// The next turn belongs to the destination. Retain original speaker IDs
/// on earlier entries and use only the newly authorized view.
pub type HandoffResult {
  /// The caller observes this result after the transaction commits.
  HandoffResult(run: Run, history: History)
}

/// The harness can select a bound agent directly. For a model proposal
/// also check the source agent's declared route with has_handoff first.
/// Pass the destination definition from trusted registration.
///
/// ### Transfer an active run to a registered agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/transfer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/handoff.{
///   type HandoffRequest, type HandoffResult, type HandoffStore, run_handoff,
/// }
/// import dream_errors.{type Error}
///
/// pub fn transfer(
///   request: HandoffRequest,
///   store: HandoffStore(transaction, caller, services),
///   by caller: caller,
///   to agent: AgentBinding(services, input, output),
///   definition definition: Definition(input, output),
/// ) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
///   run_handoff(request, store, by: caller, to: agent, definition:)
/// }
/// ```
pub fn run_handoff(
  request: HandoffRequest,
  store: HandoffStore(transaction, caller, services),
  by caller: caller,
  to agent: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  use pin <- try(find_active_pin(get_agent_ref(agent), store.registry))
  use Nil <- try(require_definition(pin, store.registry, of: agent, definition:))
  use checked <- try(run_authorized(
    Handoff(request.run.id, pin),
    store.authority,
    by: caller,
  ))
  handle_authority(checked, store, request, pin)
}

fn handle_authority(
  checked: ManagedResult(HandoffScope),
  store: HandoffStore(transaction, caller, services),
  request: HandoffRequest,
  pin: Pin,
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  case checked {
    AccessDenied(reason) -> Ok(AccessDenied(reason))
    ReviewRequired(approval) -> Ok(ReviewRequired(approval))
    Applied(scope) -> apply_handoff(request, store, scope, pin)
  }
}

fn apply_handoff(
  request: HandoffRequest,
  store: HandoffStore(transaction, caller, services),
  scope: HandoffScope,
  pin: Pin,
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  use Nil <- try(validate_scope(request, scope))
  let transaction = store.authority.transaction
  let query = HandoffRead(transaction, scope.current, pin)
  use history <- try(load_history(query, store.read, for: scope.audience))
  use version <- try(store.save(transaction, request, pin))
  case version == request.run.version {
    True -> Error(create_run_error(request.run.id, RunChanged))
    False ->
      Ok(Applied(HandoffResult(Run(..request.run, pin:, version:), history)))
  }
}

fn validate_scope(
  request: HandoffRequest,
  scope: HandoffScope,
) -> Result(Nil, Error(AgentError)) {
  case
    request.claim == scope.claim,
    request.run == scope.current,
    scope.current.status
  {
    False, _, _ -> Error(create_run_error(request.run.id, OwnershipLost))
    _, False, _ -> Error(create_run_error(request.run.id, RunChanged))
    _, _, Finished(outcome) ->
      Error(create_run_error(request.run.id, RunFinished(outcome)))
    True, True, _ -> validate_audience(request.run, scope.audience)
  }
}

fn validate_audience(
  run: Run,
  audience: AudienceAccess,
) -> Result(Nil, Error(AgentError)) {
  use organization <- try(require_organization(audience))
  case organization == run.organization {
    True -> require_readers(run, audience)
    False -> Error(create_run_error(run.id, RunChanged))
  }
}
