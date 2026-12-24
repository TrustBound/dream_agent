//// Optional helper invocation. The harness owns execution and authorization.
//// Store operations must lock the tree and commit before returning success.

import dream_access.{type Principal}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/config.{
  type Definition, type Pin, type Registry, type StoredInput, Pin,
  find_active_pin, require_definition, serialize_input,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type ForkStore, type Run, Run, create_fork, create_run_error, fork_request,
  get_output,
}
import dream_agent/identity.{type RunId, type RunVersion, type SessionId, RunId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/limit.{type ResolvedControls}
import dream_agent/outcome.{
  type RunStatus, Automatic, Finished, InvalidHelperId, Manual, Ready,
  RunChanged, RunFinished, RunNotFound, Running, Waiting, WaitingForAgent,
}
import dream_agent/schema.{
  type Schema, build_schema, enum_schema, field, string_schema,
}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, IdempotentByKey,
  set_idempotency, text_output, tool,
}
import dream_errors.{type Error}
import dream_uuid.{type ParseError, type Uuid, from_string, to_string}
import gleam/list.{contains, map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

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

/// A model may propose a name or a persisted run ID. Neither grants access.
pub type HelperSelector {
  /// Resolve only inside authorized registrations of this parent.
  NamedHelper(name: String)
  /// A finished instance can address its own continued session.
  HelperId(id: RunId)
}

/// An address returned by the trusted registration lookup.
pub type HelperAddress {
  /// Preserve the original address when the current child is a continuation.
  HelperAddress(name: String, id: RunId, session: SessionId, pin: Pin)
}

/// The exact requested operation and its resolved background target.
pub type HelperMessage {
  /// The action and revision in the call identify the intended delivery.
  HelperMessage(
    call: ToolCall,
    address: HelperAddress,
    child: Child,
    text: String,
  )
}

/// The committed routing evidence for one message.
pub type MessageReceipt {
  /// Identify both steps without disclosing message content.
  MessageReceipt(
    action: ActionRef,
    revision: ActionRevision,
    address: HelperAddress,
    receiver: Child,
    source_sequence: Int,
    input_sequence: Int,
  )
}

/// A trusted transaction adapter for the managed agent messaging tool.
/// Resolve the authorized registration and current child in the same scope.
/// Deny ambiguous names. Check the exact actor and operation under lock.
/// Record the decision and verify authority and ownership again on save.
pub type MessageStore(transaction) {
  /// Persist the original message and accepted input once, even after losing
  /// an acknowledgement. Return only a checked, model-safe error via report.
  MessageStore(
    transaction: transaction,
    parent: Parent,
    resolve: fn(transaction, ToolCall, HelperSelector) ->
      Result(Option(#(HelperAddress, Child)), Error(AgentError)),
    authorize: fn(transaction, Parent, HelperMessage) ->
      Result(Nil, Error(AgentError)),
    save: fn(transaction, Parent, HelperMessage) ->
      Result(MessageReceipt, Error(AgentError)),
    report: fn(Error(AgentError)) -> ToolFailure,
  )
}

/// A trusted, authorized cut. Resolve the editor from the effective actor.
/// Bind the journal to the action, its revision and the parent's tree claim.
pub type ForkSource(journal) {
  /// Recheck current access to the entire prefix and the pinned definition
  /// when saving. Atomically return the same branch for a replayed action.
  ForkSource(editor: Principal, sequence: Int, journal: ForkStore(journal))
}

/// The harness decides whether to offer forking for the current run.
/// Authorize the actor and context before selecting a cut. Admit a distinct
/// child for the resulting session. Recheck tools, instructions, budget,
/// ownership and audience on admission and release only checked final text.
pub type ForkAdapter(transaction, journal) {
  /// Resolve the source from trusted state. Never accept it from model input.
  ForkAdapter(
    transaction: transaction,
    parent: Parent,
    authorize: fn(transaction, Parent, ToolCall) ->
      Result(ForkSource(journal), Error(AgentError)),
    admit: fn(transaction, Parent, ToolCall, SessionId) ->
      Result(Child, Error(AgentError)),
    run: fn(transaction, Parent, Child, ToolCall, String) ->
      Result(String, Error(AgentError)),
    report: fn(Error(AgentError)) -> ToolFailure,
  )
}

type AddressKind {
  Name
  Identifier
}

type ProposedMessage {
  ProposedMessage(kind: AddressKind, target: String, text: String)
}

/// Send a message to a registered background helper by name or run ID.
/// Supply the trusted store from application services. Keep registration,
/// authorization, the sender claim and message identity outside model input.
///
/// ### Send a message to an authorized helper <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/message_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/subagent.{type MessageStore, create_agent_message_tool}
/// import dream_agent/tool.{type Tool}
/// import gleam/function.{identity}
///
/// pub fn message_tool() -> Tool(MessageStore(transaction)) {
///   create_agent_message_tool(identity)
/// }
/// ```
pub fn create_agent_message_tool(
  store: fn(services) -> MessageStore(transaction),
) -> Tool(services) {
  // This stored tool handler gets the transaction adapter from the caller's services.
  tool(
    name: "send_agent_message",
    description: "Send a message to a background helper and return its receiving run ID.",
    input: build_message_schema(),
    run: fn(proposal, call, services) {
      run_message(proposal, call, services, store)
    },
  )
  |> set_idempotency(IdempotentByKey)
}

/// Offer the model a request on a permitted branch of its own session.
///
/// ### Run a task on a fork <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/branch_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/subagent.{type ForkAdapter, create_fork_tool}
/// import dream_agent/tool.{type Tool}
/// import gleam/function.{identity}
///
/// pub fn branch_tool() -> Tool(ForkAdapter(transaction, journal)) {
///   create_fork_tool(identity)
/// }
/// ```
pub fn create_fork_tool(
  adapter: fn(services) -> ForkAdapter(transaction, journal),
) -> Tool(services) {
  // This stored handler receives only the task from the model.
  tool(
    name: "fork",
    description: "Work on a separate branch of the current conversation and return its final answer.",
    input: build_fork_schema(),
    run: fn(task, call, services) { run_fork(adapter, services, call, task) },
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

fn build_message_schema() -> Schema(ProposedMessage) {
  use kind <- field(
    "by",
    enum_schema(#("name", Name), [#("id", Identifier)]),
    "How to identify the helper",
  )
  use target <- field(
    "target",
    string_schema(),
    "Registered helper name or run ID",
  )
  use text <- field("message", string_schema(), "Message to deliver")
  build_schema(ProposedMessage(kind, target, text))
}

fn run_message(
  proposal: ProposedMessage,
  call: ToolCall,
  services: services,
  load_store: fn(services) -> MessageStore(transaction),
) -> Result(ToolOutput, ToolFailure) {
  let store = load_store(services)
  use receipt <- try(
    save_message(proposal, call, store) |> map_error(store.report),
  )
  let RunId(id) = receipt.receiver.run.id
  Ok(text_output(to_string(id)))
}

fn save_message(
  proposal: ProposedMessage,
  call: ToolCall,
  store: MessageStore(transaction),
) -> Result(MessageReceipt, Error(AgentError)) {
  use Nil <- try(validate_sender(store.parent, call))
  use selector <- try(parse_selector(proposal, call.run_id))
  use selection <- try(store.resolve(store.transaction, call, selector))
  case selection {
    None -> Error(create_run_error(call.run_id, RunNotFound))
    Some(#(address, child)) ->
      handle_destination(
        store,
        selector,
        HelperMessage(call, address, child, proposal.text),
      )
  }
}

fn validate_sender(
  parent: Parent,
  call: ToolCall,
) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(validate_parent(parent.run))
  case
    #(parent.run.id, parent.run.organization)
    == #(call.run_id, get_organization(call.actor))
  {
    True -> Ok(Nil)
    False -> Error(create_mismatch(call.run_id))
  }
}

fn parse_selector(
  proposal: ProposedMessage,
  run: RunId,
) -> Result(HelperSelector, Error(AgentError)) {
  case proposal.kind {
    Name -> Ok(NamedHelper(proposal.target))
    Identifier -> parse_helper_id(from_string(proposal.target), run)
  }
}

fn parse_helper_id(
  result: Result(Uuid, ParseError),
  run: RunId,
) -> Result(HelperSelector, Error(AgentError)) {
  case result {
    Ok(id) -> Ok(HelperId(RunId(id)))
    Error(reason) -> Error(create_run_error(run, InvalidHelperId(reason)))
  }
}

fn handle_destination(
  store: MessageStore(transaction),
  selector: HelperSelector,
  message: HelperMessage,
) -> Result(MessageReceipt, Error(AgentError)) {
  use Nil <- try(validate_address(selector, message))
  use Nil <- try(validate_child(
    message.child,
    store.parent,
    message.address.pin,
  ))
  use Nil <- try(store.authorize(store.transaction, store.parent, message))
  use receipt <- try(store.save(store.transaction, store.parent, message))
  validate_receipt(receipt, store.parent, message)
}

fn validate_address(
  selector: HelperSelector,
  message: HelperMessage,
) -> Result(Nil, Error(AgentError)) {
  case
    is_matching(selector, message.address),
    message.address.session == message.child.run.session_id
  {
    True, True -> Ok(Nil)
    _, _ -> Error(create_mismatch(message.call.run_id))
  }
}

fn is_matching(selector: HelperSelector, address: HelperAddress) -> Bool {
  case selector {
    NamedHelper(name) -> name == address.name
    HelperId(id) -> id == address.id
  }
}

fn validate_receipt(
  receipt: MessageReceipt,
  parent: Parent,
  message: HelperMessage,
) -> Result(MessageReceipt, Error(AgentError)) {
  use Nil <- try(validate_child(receipt.receiver, parent, message.address.pin))
  let expected = #(
    message.call.action_ref,
    message.call.revision,
    message.address,
    message.address.session,
  )
  let actual = #(
    receipt.action,
    receipt.revision,
    receipt.address,
    receipt.receiver.run.session_id,
  )
  case actual == expected, is_receiver(message.child, receipt.receiver) {
    True, True -> Ok(receipt)
    _, _ -> Error(create_mismatch(parent.run.id))
  }
}

fn is_receiver(original: Child, receiver: Child) -> Bool {
  case original.run.status {
    Finished(_) -> receiver.run.id != original.run.id
    _ -> receiver.run.id == original.run.id
  }
}

fn build_fork_schema() -> Schema(String) {
  use task <- field("task", string_schema(), "Work for the separate branch")
  build_schema(task)
}

fn run_fork(
  load: fn(s) -> ForkAdapter(t, j),
  services: s,
  call: ToolCall,
  task: String,
) -> Result(ToolOutput, ToolFailure) {
  let adapter = load(services)
  use text <- try(start_fork(adapter, call, task) |> map_error(adapter.report))
  Ok(text_output(text))
}

fn start_fork(
  adapter: ForkAdapter(t, j),
  call: ToolCall,
  task: String,
) -> Result(String, Error(AgentError)) {
  let parent = adapter.parent
  use Nil <- try(validate_sender(parent, call))
  use source <- try(adapter.authorize(adapter.transaction, parent, call))
  use session <- try(save_branch(parent, source))
  use child <- try(adapter.admit(adapter.transaction, parent, call, session))
  use Nil <- try(validate_child(child, parent, parent.run.pin))
  use Nil <- try(validate_branch(child, parent, session))
  adapter.run(adapter.transaction, parent, child, call, task)
}

fn validate_branch(
  child: Child,
  parent: Parent,
  session: SessionId,
) -> Result(Nil, Error(AgentError)) {
  case
    #(child.run.session_id, child.run.order) == #(session, parent.run.order)
  {
    False -> Error(create_mismatch(parent.run.id))
    True -> Ok(Nil)
  }
}

fn save_branch(
  parent: Parent,
  source: ForkSource(j),
) -> Result(SessionId, Error(AgentError)) {
  use Nil <- try(validate_editor(parent, source.editor))
  let request =
    fork_request(session: parent.run.session_id, at: source.sequence)
  use session <- try(create_fork(request, source.journal, by: source.editor))
  case session == parent.run.session_id {
    True -> Error(create_mismatch(parent.run.id))
    False -> Ok(session)
  }
}

fn validate_editor(
  parent: Parent,
  editor: Principal,
) -> Result(Nil, Error(AgentError)) {
  case parent.run.organization == editor.organization {
    True -> Ok(Nil)
    False -> Error(create_mismatch(parent.run.id))
  }
}
