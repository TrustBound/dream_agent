//// Typed operation keys for Dream Access. Resolve every key from trusted
//// registrations in the current organization. A key alone grants no authority.

import dream_access.{
  type Actor, type AgentRef, type AudienceAccess, type ReaderAccess, AllRows,
  AsItself, ForPerson, NoAudience, OwnedRows, SharedAccess, StandingInFor,
}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/config.{type Pin}
import dream_agent/goal.{type EvidenceRef, type GoalRef}
import dream_agent/identity.{
  type DecisionId, type DefinitionVersion, type RunId, type SessionId,
}
import dream_agent/tool.{type Tool}
import dream_agent/topic.{type Topic, Completion, Named, get_source}
import dream_uuid.{type Uuid}
import gleam/list.{filter, map}
import gleam/option.{type Option, None, Some}
import gleam/set.{type Set, contains}

/// Store parameters for a single currently authorized reader. Both forms
/// of access still require the reader to qualify for the item's audience.
pub type ReaderColumns {
  /// A missing person ID represents an agent acting as itself.
  ReaderColumns(
    organization: String,
    person_id: Option(String),
    roles: List(String),
    must_own: Bool,
  )
}

/// The complete row predicate for one authorized operation.
pub type StorePredicate {
  /// Return the denial without executing the query or mutation.
  NoRows(reason: String)
  /// Bind the accountable reader and every additional reader together.
  RequireAll(accountable: ReaderColumns, readers: List(ReaderColumns))
}

/// Stable tool identity assigned by the harness. Display names are mutable.
pub opaque type ToolRef {
  /// Recover this ID from the trusted tool registration.
  ToolRef(id: Uuid)
}

/// A managed tool and its local handler. Standalone tools need no registration.
pub opaque type ToolBinding(services) {
  /// Resolve the pair together before authorization and dispatch.
  ToolBinding(tool: Tool(services), reference: ToolRef)
}

/// A registered MCP server. Its identity is independent of a tool's identity.
pub type ServerRef {
  /// The application verifies the registration before use.
  ServerRef(Uuid)
}

/// A scoped memory collection.
pub type MemoryRef {
  /// The application resolves the collection and its audience.
  MemoryRef(Uuid)
}

/// A particular procedure stored by the harness.
pub type ProcedureRef {
  /// A stable identity across publication revisions.
  ProcedureRef(Uuid)
}

/// The reviewed version of instructions, distinct from an agent definition.
pub type ProcedureVersion {
  /// A new version requires its own publication permission.
  ProcedureVersion(String)
}

/// The operation parameter of dream_access.Action and dream_access.Rules.
/// Match exact operations. Resolve ownership and current authority separately.
pub type Operation {
  /// Submit new work to a managed agent.
  Start(AgentRef)
  /// Read authorized journal entries for an agent.
  ReadRuns(AgentRef)
  /// Read the conversation in a session.
  ReadConversation(SessionId)
  /// Inspect diagnostics, including replay of a developer feed.
  ReadDiagnostics(AgentRef)
  /// Cancel a run.
  CancelRun(RunId)
  /// Resume a paused run.
  ResumeRun(RunId)
  /// Reconstruct a run under current permissions.
  ReplayRun(RunId)
  /// Move a run to a selected target and definition version.
  Handoff(RunId, Pin)
  /// Deliberately change the pinned workflow definition.
  MigrateRun(RunId, Pin)
  /// Use a particular registered tool.
  CallTool(ToolRef)
  /// Use the explicitly resolved MCP server permission.
  CallServer(ServerRef)
  /// Authorize the final dispatch of the exact intended revision.
  Dispatch(ActionRef, ActionRevision)
  /// Answer a pending decision.
  AnswerDecision(DecisionId)
  /// Review the proposed revision. A verdict alone cannot dispatch it.
  ApproveAction(ActionRef, ActionRevision)
  /// Search or read a collection subject to item visibility.
  ReadMemory(MemoryRef)
  /// Save ordinary memory.
  WriteMemory(MemoryRef)
  /// Publish one reviewed version as trusted future instructions.
  PublishProcedure(ProcedureRef, ProcedureVersion)
  /// Publish a message on a particular named topic contract.
  PublishMessage(name: String, version: DefinitionVersion)
  /// Publish a result from its verified producer.
  PublishCompletion(AgentRef)
  /// Resolve an evidence source under its current visibility.
  ReadEvidence(EvidenceRef)
  /// Record an assessment of a goal.
  AssessGoal(GoalRef)
  /// Operate the managed runtime.
  Operate
  /// Modify rules or grants in the organization.
  ChangeRules
  /// Modify the organization's schedule settings.
  ChangeSchedule
}

/// Recover a tool identity from the ID assigned by the trusted harness.
///
/// ### Bind a tool to its durable identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{
///   type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
///   get_tool_ref,
/// }
/// import dream_agent/tool.{type Tool, type ToolContract, get_contract}
/// import dream_uuid.{type Uuid}
///
/// pub fn register_tool(
///   operation: Tool(services),
///   stored_id: Uuid,
/// ) -> ToolBinding(services) {
///   create_tool_binding(operation, reference: create_tool_ref(stored_id))
/// }
///
/// pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
///   #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
/// }
/// ```
pub fn create_tool_ref(id: Uuid) -> ToolRef {
  ToolRef(id)
}

/// Read the ID for durable audit and recovery.
///
/// ### Bind a tool to its durable identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{
///   type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
///   get_tool_ref,
/// }
/// import dream_agent/tool.{type Tool, type ToolContract, get_contract}
/// import dream_uuid.{type Uuid}
///
/// pub fn register_tool(
///   operation: Tool(services),
///   stored_id: Uuid,
/// ) -> ToolBinding(services) {
///   create_tool_binding(operation, reference: create_tool_ref(stored_id))
/// }
///
/// pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
///   #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
/// }
/// ```
pub fn get_tool_id(reference: ToolRef) -> Uuid {
  reference.id
}

/// Bind a local tool to the identity verified for this registration.
///
/// ### Bind a tool to its durable identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{
///   type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
///   get_tool_ref,
/// }
/// import dream_agent/tool.{type Tool, type ToolContract, get_contract}
/// import dream_uuid.{type Uuid}
///
/// pub fn register_tool(
///   operation: Tool(services),
///   stored_id: Uuid,
/// ) -> ToolBinding(services) {
///   create_tool_binding(operation, reference: create_tool_ref(stored_id))
/// }
///
/// pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
///   #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
/// }
/// ```
pub fn create_tool_binding(
  tool: Tool(services),
  reference reference: ToolRef,
) -> ToolBinding(services) {
  ToolBinding(tool, reference)
}

/// Resolve the local handler of a trusted binding. Check access before use.
///
/// ### Bind a tool to its durable identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{
///   type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
///   get_tool_ref,
/// }
/// import dream_agent/tool.{type Tool, type ToolContract, get_contract}
/// import dream_uuid.{type Uuid}
///
/// pub fn register_tool(
///   operation: Tool(services),
///   stored_id: Uuid,
/// ) -> ToolBinding(services) {
///   create_tool_binding(operation, reference: create_tool_ref(stored_id))
/// }
///
/// pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
///   #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
/// }
/// ```
pub fn get_tool(binding: ToolBinding(services)) -> Tool(services) {
  binding.tool
}

/// Select the reference to use in rules and action evidence.
///
/// ### Check a managed tool with Dream Access <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_access.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{
///   type Actor, type Rules, type Verdict, Action, authorize_action,
/// }
/// import dream_agent/access.{
///   type Operation, type ToolBinding, CallTool, get_tool_ref,
/// }
/// import gleam/option.{None}
///
/// pub fn tool_access(
///   binding: ToolBinding(services),
///   rules: Rules(Operation),
///   actor: Actor,
///   organization: String,
/// ) -> Verdict {
///   let operation = CallTool(get_tool_ref(binding))
///   authorize_action(rules, actor, Action(operation, organization, None))
/// }
/// ```
pub fn get_tool_ref(binding: ToolBinding(services)) -> ToolRef {
  binding.reference
}

/// Identify the publication target without matching codec functions.
///
/// ### Name a publication permission from the typed source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publication_access.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Permission, permission}
/// import dream_agent/access.{type Operation, create_publish_action}
/// import dream_agent/topic.{type Topic}
///
/// pub fn publication_access(topic: Topic(value)) -> Permission(Operation) {
///   permission(create_publish_action(topic))
/// }
/// ```
pub fn create_publish_action(topic: Topic(value)) -> Operation {
  case get_source(topic) {
    Named(codec) -> PublishMessage(codec.name, codec.version)
    Completion(producer) -> PublishCompletion(producer)
  }
}

/// Project a fresh Dream Access result to the store's row parameters.
/// Keep the original actor paths and grants for audit. These parameters
/// express row constraints only. They cannot authorize another operation.
///
/// ### Bind the complete audience <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_predicate.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor, type Rules, authorize_audience}
/// import dream_agent/access.{
///   type MemoryRef, type Operation, type StorePredicate, ReadMemory,
///   audience_to_predicate,
/// }
/// import gleam/option.{type Option}
///
/// pub fn memory_predicate(
///   collection: MemoryRef,
///   policy: Rules(Operation),
///   by actor: Actor,
///   readers readers: List(Option(Actor)),
/// ) -> StorePredicate {
///   authorize_audience(policy, ReadMemory(collection), by: actor, readers:)
///   |> audience_to_predicate
/// }
/// ```
pub fn audience_to_predicate(audience: AudienceAccess) -> StorePredicate {
  case audience {
    NoAudience(reason) -> NoRows(reason)
    SharedAccess(accountable, readers) ->
      RequireAll(
        reader_to_columns(accountable),
        map(readers, reader_to_columns),
      )
  }
}

/// Resolve skill declarations to stable references through the trusted registry. Keep only the original offered bindings in their existing order. An empty set selects nothing. A selection grants no authority. Recheck the current actor and action at dispatch.
///
/// ### Narrow the tools offered to a skill <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/access.{type ToolBinding, type ToolRef, get_skill_tools}
/// import gleam/set.{from_list}
///
/// pub fn skill_tools(
///   offered: List(ToolBinding(services)),
///   resolved: List(ToolRef),
/// ) -> List(ToolBinding(services)) {
///   get_skill_tools(offered, allowed: from_list(resolved))
/// }
/// ```
pub fn get_skill_tools(
  offered: List(ToolBinding(services)),
  allowed allowed: Set(ToolRef),
) -> List(ToolBinding(services)) {
  filter(offered, is_selected(_, allowed))
}

fn reader_to_columns(reader: ReaderAccess) -> ReaderColumns {
  case reader {
    AllRows(actor) -> build_columns(actor, must_own: False)
    OwnedRows(actor) -> build_columns(actor, must_own: True)
  }
}

fn build_columns(actor: Actor, must_own must_own: Bool) -> ReaderColumns {
  case actor.authority {
    ForPerson(person) | StandingInFor(person, _) ->
      ReaderColumns(
        person.organization,
        Some(person.id),
        person.roles,
        must_own,
      )
    AsItself(_, organization, _) ->
      ReaderColumns(organization, None, [], must_own)
  }
}

fn is_selected(binding: ToolBinding(services), allowed: Set(ToolRef)) -> Bool {
  contains(allowed, get_tool_ref(binding))
}
