//// Optional helper invocation. The harness owns execution and authorization.
//// Store operations must lock the tree and commit before returning success.

import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/config.{
  type Definition, type Pin, type Registry, type StoredInput, Pin,
  find_active_pin, require_definition, serialize_input,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type Run, Run, get_output}
import dream_agent/identity.{type RunId, type RunVersion}
import dream_agent/limit.{type ResolvedControls}
import dream_agent/outcome.{
  type RunStatus, Automatic, Finished, Manual, Ready, RunChanged, RunFinished,
  Running, Waiting, WaitingForAgent,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{contains, map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// Current ownership of the lead and all its descendants.
pub type TreeClaim {
  /// Refresh the claim after takeover even if the owner ID is unchanged.
  TreeClaim(root: RunId, owner: Uuid, generation: Int)
}

/// Caller state from an authorized read of the parent.
pub type Parent {
  /// Keep the entire inherited budget chain on a nested call.
  Parent(run: Run, claim: TreeClaim, controls: ResolvedControls(Uuid))
}

/// A child with its own run, session and version under the parent.
pub type Child {
  /// Validate the relationship and budget in the acceptance transaction.
  Child(parent: RunId, root: RunId, run: Run, controls: ResolvedControls(Uuid))
}

/// An authorized child and its exact producing definition.
pub opaque type Helper(services, output) {
  /// The identity outlives a claim. The store retains the durable facts.
  Helper(
    child: Child,
    binding: AgentBinding(services, String, output),
    definition: Definition(String, output),
  )
}

/// The start returns only after admission commits. The report operation
/// must check current access to the result, the parent, the child version
/// and the owner under lock before recording the parent step.
pub type HelperStore(store, services) {
  /// A snapshot can never authorize a write on its own.
  HelperStore(
    store: store,
    registry: Registry(services),
    start: fn(store, Parent, StoredInput) -> Result(Child, Error(AgentError)),
    read: fn(store, RunId) -> Result(Child, Error(AgentError)),
    report: fn(store, TreeClaim, Child) -> Result(Nil, Error(AgentError)),
  )
}

/// A wake-up identity allocated when the background helper is accepted.
pub type ReportTrigger {
  /// Keep the identity distinct from the run and the ownership claim.
  ReportTrigger(Uuid)
}

/// The store decides under lock whether the parent still needs to park.
pub type Parking {
  /// A report already arrived or there are no pending children.
  KeepRunning
  /// The committed wait has at least one pending child in spawn order.
  Parked(version: RunVersion, first: RunId, others: List(RunId))
}

/// Durable report identity and the resulting version of the parent.
pub type ReportReceipt {
  /// Use the parent session and this step to retrieve authorized content.
  ReportReceipt(child: RunId, sequence: Int, version: RunVersion)
}

/// A consumed wake-up. The referenced report is untrusted tool data.
pub type Delivery {
  /// The caller sees the updated run only after the transaction commits.
  Delivery(parent: Parent, child: RunId, sequence: Int)
}

/// The adapter checks eligibility, access, version and current claim under
/// lock. The stored session order governs which trigger can be taken.
pub type BackgroundStore(store) {
  /// Return None when the report was consumed or cannot be claimed.
  BackgroundStore(
    store: store,
    park: fn(store, Parent) -> Result(Parking, Error(AgentError)),
    consume: fn(store, Parent, ReportTrigger) ->
      Result(Option(ReportReceipt), Error(AgentError)),
  )
}

/// Start a registered text-input agent with a separate journal. The
/// harness supplies the authenticated parent and checks admission in start.
///
/// ### Start a helper and recover its report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/subagent.{
///   type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
///   load_helper, save_report, start_helper,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn ask_helper(
///   parent: Parent,
///   commands: HelperStore(store, services),
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
///   question: String,
/// ) -> Result(RunId, Error(AgentError)) {
///   use helper <- try(start_helper(
///     parent,
///     commands,
///     agent:,
///     definition:,
///     input: question,
///   ))
///   Ok(get_child(helper).run.id)
/// }
///
/// pub fn recover(
///   id: RunId,
///   commands: HelperStore(store, services),
///   parent: Parent,
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
/// ) -> Result(Helper(services, output), Error(AgentError)) {
///   load_helper(id, commands, parent:, agent:, definition:)
/// }
///
/// pub fn deliver(
///   helper: Helper(services, output),
///   commands: HelperStore(store, services),
///   claim: TreeClaim,
/// ) -> Result(output, Error(AgentError)) {
///   save_report(helper, commands, claim:)
/// }
/// ```
pub fn start_helper(
  parent: Parent,
  commands: HelperStore(store, services),
  agent binding: AgentBinding(services, String, output),
  definition definition: Definition(String, output),
  input input: String,
) -> Result(Helper(services, output), Error(AgentError)) {
  use Nil <- try(validate_parent(parent.run))
  use pin <- try(find_active_pin(get_agent_ref(binding), commands.registry))
  use Nil <- try(require_definition(
    pin,
    commands.registry,
    of: binding,
    definition:,
  ))
  let request = serialize_input(input, binding, definition:)
  use child <- try(commands.start(commands.store, parent, request))
  use Nil <- try(validate_child(child, parent, pin))
  Ok(Helper(child, binding, definition))
}

/// Recover a helper under its original registration after a restart.
/// The store must authorize the read and return the committed ancestry.
///
/// ### Start a helper and recover its report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/subagent.{
///   type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
///   load_helper, save_report, start_helper,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn ask_helper(
///   parent: Parent,
///   commands: HelperStore(store, services),
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
///   question: String,
/// ) -> Result(RunId, Error(AgentError)) {
///   use helper <- try(start_helper(
///     parent,
///     commands,
///     agent:,
///     definition:,
///     input: question,
///   ))
///   Ok(get_child(helper).run.id)
/// }
///
/// pub fn recover(
///   id: RunId,
///   commands: HelperStore(store, services),
///   parent: Parent,
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
/// ) -> Result(Helper(services, output), Error(AgentError)) {
///   load_helper(id, commands, parent:, agent:, definition:)
/// }
///
/// pub fn deliver(
///   helper: Helper(services, output),
///   commands: HelperStore(store, services),
///   claim: TreeClaim,
/// ) -> Result(output, Error(AgentError)) {
///   save_report(helper, commands, claim:)
/// }
/// ```
pub fn load_helper(
  id: RunId,
  commands: HelperStore(store, services),
  parent parent: Parent,
  agent binding: AgentBinding(services, String, output),
  definition definition: Definition(String, output),
) -> Result(Helper(services, output), Error(AgentError)) {
  use child <- try(load_child(id, commands))
  use Nil <- try(validate_child(
    child,
    parent,
    Pin(get_agent_ref(binding), definition.version),
  ))
  use Nil <- try(require_definition(
    child.run.pin,
    commands.registry,
    of: binding,
    definition:,
  ))
  Ok(Helper(child, binding, definition))
}

/// Use the accepted identity to observe the child with the harness's reader.
///
/// ### Start a helper and recover its report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/subagent.{
///   type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
///   load_helper, save_report, start_helper,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn ask_helper(
///   parent: Parent,
///   commands: HelperStore(store, services),
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
///   question: String,
/// ) -> Result(RunId, Error(AgentError)) {
///   use helper <- try(start_helper(
///     parent,
///     commands,
///     agent:,
///     definition:,
///     input: question,
///   ))
///   Ok(get_child(helper).run.id)
/// }
///
/// pub fn recover(
///   id: RunId,
///   commands: HelperStore(store, services),
///   parent: Parent,
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
/// ) -> Result(Helper(services, output), Error(AgentError)) {
///   load_helper(id, commands, parent:, agent:, definition:)
/// }
///
/// pub fn deliver(
///   helper: Helper(services, output),
///   commands: HelperStore(store, services),
///   claim: TreeClaim,
/// ) -> Result(output, Error(AgentError)) {
///   save_report(helper, commands, claim:)
/// }
/// ```
pub fn get_child(helper: Helper(services, output)) -> Child {
  helper.child
}

/// Return only the checked typed output after recording its delivery.
/// Read the child again under current authority. Pass the current tree claim.
///
/// ### Start a helper and recover its report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/subagent.{
///   type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
///   load_helper, save_report, start_helper,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn ask_helper(
///   parent: Parent,
///   commands: HelperStore(store, services),
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
///   question: String,
/// ) -> Result(RunId, Error(AgentError)) {
///   use helper <- try(start_helper(
///     parent,
///     commands,
///     agent:,
///     definition:,
///     input: question,
///   ))
///   Ok(get_child(helper).run.id)
/// }
///
/// pub fn recover(
///   id: RunId,
///   commands: HelperStore(store, services),
///   parent: Parent,
///   agent: AgentBinding(services, String, output),
///   definition: Definition(String, output),
/// ) -> Result(Helper(services, output), Error(AgentError)) {
///   load_helper(id, commands, parent:, agent:, definition:)
/// }
///
/// pub fn deliver(
///   helper: Helper(services, output),
///   commands: HelperStore(store, services),
///   claim: TreeClaim,
/// ) -> Result(output, Error(AgentError)) {
///   save_report(helper, commands, claim:)
/// }
/// ```
pub fn save_report(
  helper: Helper(services, output),
  commands: HelperStore(store, services),
  claim claim: TreeClaim,
) -> Result(output, Error(AgentError)) {
  let child = helper.child
  use current <- try(load_child(child.run.id, commands))
  use Nil <- try(validate_result(child, current, claim))
  let completed = current.run
  use output <- try(get_output(
    completed,
    commands.registry,
    of: helper.binding,
    definition: helper.definition,
  ))
  use Nil <- try(commands.report(commands.store, claim, current))
  Ok(output)
}

/// Commit a wait only after checking for reports that arrived during parking.
/// Call when the parent has no other work to do.
///
/// ### Park an idle parent and apply a report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/background_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{
///   type BackgroundStore, type Delivery, type Parent, type ReportTrigger,
///   apply_report, save_helper_wait,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn park_if_idle(
///   parent: Parent,
///   commands: BackgroundStore(store),
/// ) -> Result(Parent, Error(AgentError)) {
///   save_helper_wait(parent, commands)
/// }
///
/// pub fn take_report(
///   parent: Parent,
///   commands: BackgroundStore(store),
///   trigger: ReportTrigger,
/// ) -> Result(Option(Delivery), Error(AgentError)) {
///   apply_report(parent, commands, trigger:)
/// }
/// ```
pub fn save_helper_wait(
  parent: Parent,
  commands: BackgroundStore(store),
) -> Result(Parent, Error(AgentError)) {
  use Nil <- try(validate_parent(parent.run))
  use parking <- try(commands.park(commands.store, parent))
  case parking {
    KeepRunning -> Ok(parent)
    Parked(version, first, others) -> {
      let children = [first, ..others]
      use Nil <- try(validate_senders(parent, children))
      let waits = map(children, WaitingForAgent)
      apply_transition(parent, version, Waiting(waits))
    }
  }
}

/// Apply a committed report transition. A notification alone cannot advance
/// the parent. Manual runs still require the harness to request a step.
///
/// ### Park an idle parent and apply a report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/background_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{
///   type BackgroundStore, type Delivery, type Parent, type ReportTrigger,
///   apply_report, save_helper_wait,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn park_if_idle(
///   parent: Parent,
///   commands: BackgroundStore(store),
/// ) -> Result(Parent, Error(AgentError)) {
///   save_helper_wait(parent, commands)
/// }
///
/// pub fn take_report(
///   parent: Parent,
///   commands: BackgroundStore(store),
///   trigger: ReportTrigger,
/// ) -> Result(Option(Delivery), Error(AgentError)) {
///   apply_report(parent, commands, trigger:)
/// }
/// ```
pub fn apply_report(
  parent: Parent,
  commands: BackgroundStore(store),
  trigger trigger: ReportTrigger,
) -> Result(Option(Delivery), Error(AgentError)) {
  use Nil <- try(require_open(parent.run))
  use receipt <- try(commands.consume(commands.store, parent, trigger))
  case receipt {
    None -> Ok(None)
    Some(accepted) -> build_delivery(parent, accepted)
  }
}

fn load_child(
  id: RunId,
  commands: HelperStore(store, services),
) -> Result(Child, Error(AgentError)) {
  use child <- try(commands.read(commands.store, id))
  case child.run.id == id {
    True -> Ok(child)
    False -> Error(create_mismatch(id))
  }
}

fn validate_parent(parent: Run) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(require_open(parent))
  case parent.status {
    Running -> Ok(Nil)
    _ -> Error(create_mismatch(parent.id))
  }
}

fn validate_child(
  child: Child,
  parent: Parent,
  pin: Pin,
) -> Result(Nil, Error(AgentError)) {
  let actual = #(
    child.parent,
    child.root,
    child.run.organization,
    child.run.pin,
    child.controls,
    child.run.driver,
    child.run.audience,
  )
  let expected = #(
    parent.run.id,
    parent.claim.root,
    parent.run.organization,
    pin,
    parent.controls,
    parent.run.driver,
    parent.run.audience,
  )
  case
    actual == expected,
    child.run.id == child.root,
    child.run.id == child.parent,
    child.run.session_id == parent.run.session_id
  {
    True, False, False, False -> Ok(Nil)
    _, _, _, _ -> Error(create_mismatch(parent.run.id))
  }
}

fn validate_result(
  child: Child,
  observed: Child,
  claim: TreeClaim,
) -> Result(Nil, Error(AgentError)) {
  let saved = child.run
  let completed = observed.run
  let expected = #(
    saved.id,
    saved.session_id,
    saved.pin,
    saved.organization,
    saved.order,
    saved.driver,
    saved.audience,
  )
  let current = #(
    completed.id,
    completed.session_id,
    completed.pin,
    completed.organization,
    completed.order,
    completed.driver,
    completed.audience,
  )
  case
    current == expected,
    observed == Child(..child, run: completed),
    claim.root == child.root
  {
    True, True, True -> Ok(Nil)
    _, _, _ -> Error(create_mismatch(saved.id))
  }
}

fn create_mismatch(run: RunId) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(run), None, RunChanged))
}

fn require_open(run: Run) -> Result(Nil, Error(AgentError)) {
  case run.status {
    Finished(outcome) ->
      Error(
        agent_error_to_dream_error(AgentError(
          Some(run.id),
          None,
          RunFinished(outcome),
        )),
      )
    Ready | Waiting(_) | Running -> Ok(Nil)
  }
}

fn build_delivery(
  parent: Parent,
  receipt: ReportReceipt,
) -> Result(Option(Delivery), Error(AgentError)) {
  use Nil <- try(validate_senders(parent, [receipt.child]))
  let status = get_delivery_status(parent.run)
  use updated <- try(apply_transition(parent, receipt.version, status))
  Ok(Some(Delivery(updated, receipt.child, receipt.sequence)))
}

fn validate_senders(
  parent: Parent,
  children: List(RunId),
) -> Result(Nil, Error(AgentError)) {
  case
    contains(children, parent.run.id),
    contains(children, parent.claim.root)
  {
    False, False -> Ok(Nil)
    _, _ -> Error(create_mismatch(parent.run.id))
  }
}

fn get_delivery_status(run: Run) -> RunStatus {
  case run.status, run.driver {
    Waiting(_), Manual -> Ready
    Waiting(_), Automatic -> Running
    status, _ -> status
  }
}

fn apply_transition(
  parent: Parent,
  version: RunVersion,
  status: RunStatus,
) -> Result(Parent, Error(AgentError)) {
  case version == parent.run.version {
    True -> Error(create_mismatch(parent.run.id))
    False -> Ok(Parent(..parent, run: Run(..parent.run, version:, status:)))
  }
}
