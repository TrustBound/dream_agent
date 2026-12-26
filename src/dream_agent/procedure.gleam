//// Resolve the effective policy and append a verdict on one locked version.
//// Neither a stored item nor a publication receipt grants permission to read it.

import dream_access.{type AudienceAccess, type AuditRecord, Allow}
import dream_agent/access.{
  type Operation, type ProcedureRef, type ProcedureVersion, PublishProcedure,
}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, ManagedStore, run_authorized,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Sourced, Sourced, require_organization}
import dream_agent/identity.{type DecisionId}
import dream_agent/memory.{get_memory_sources}
import dream_agent/provider.{type InstructionBlock}
import dream_errors.{type Error}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A reference to exactly one immutable stored procedure version.
pub type Version {
  /// Both identifiers come from the trusted registry.
  Version(procedure: ProcedureRef, version: ProcedureVersion)
}

/// The application may resolve a policy with its own revision identifier.
pub type Policy {
  /// Record the identity of the rules evaluated for this decision.
  Policy(name: String, revision: String)
}

/// Lock or validate this policy and the exact source chain at commit.
pub type Resolution {
  /// No fallback policy is selected here.
  Resolution(authority: ManagedAuthority, policy: Option(Policy))
}

/// Persist this decision with the transaction timestamp and actor path.
pub type Decision {
  /// The audit operation contains both the procedure and its version.
  Decision(
    id: DecisionId,
    policy: Option(Policy),
    audit: AuditRecord(Operation),
  )
}

/// Bind both callbacks to the same transaction and authenticated caller.
pub type Publisher {
  /// Resolve the exact version and its sources before recording any verdict.
  Publisher(
    resolve: fn(Version) -> Result(Resolution, Error(AgentError)),
    record: fn(Decision) -> Result(Nil, Error(AgentError)),
  )
}

/// Current policy and source checks must share a consistent snapshot.
pub type Library {
  /// Resolve only currently eligible decisions. Read the exact immutable
  /// content for that decision after checking every reader and source.
  /// Return None for an unavailable publication or removed content.
  Library(
    resolve: fn(Version, AudienceAccess) ->
      Result(Option(Decision), Error(AgentError)),
    read: fn(Version, DecisionId, AudienceAccess) ->
      Result(Option(Sourced(String)), Error(AgentError)),
  )
}

/// Append a publication decision. Only an allowed verdict may mark the
/// exact version as published. Recheck read access and sources before use.
///
/// ### Authorize a specific version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_version.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DecisionId}
/// import dream_agent/procedure.{
///   type Publisher, type Version, save_publication_decision,
/// }
/// import dream_errors.{type Error}
///
/// pub fn publish_version(
///   version: Version,
///   decision: DecisionId,
///   publisher: Publisher,
/// ) -> Result(ManagedResult(DecisionId), Error(AgentError)) {
///   save_publication_decision(version, decision:, using: publisher)
/// }
/// ```
pub fn save_publication_decision(
  target: Version,
  decision id: DecisionId,
  using publisher: Publisher,
) -> Result(ManagedResult(DecisionId), Error(AgentError)) {
  use resolution <- try(publisher.resolve(target))
  let operation = PublishProcedure(target.procedure, target.version)
  let store =
    ManagedStore(
      resolution,
      load_authority,
      fn(active, audit) { record_decision(publisher, id, active, audit) },
      fn(_, _) { Ok(id) },
    )
  run_authorized(operation, store, by: Nil)
}

/// Load an exact published version for this audience. Preserve the origin
/// when constructing instructions. The block constructor belongs to the caller.
///
/// ### Read published instructions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_procedure.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Sourced}
/// import dream_agent/procedure.{type Library, type Version, load_procedure}
/// import dream_agent/provider.{type InstructionBlock, CurrentInstructions}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn read_procedure(
///   target: Version,
///   readers: AudienceAccess,
///   library: Library,
/// ) -> Result(Option(Sourced(InstructionBlock)), Error(AgentError)) {
///   load_procedure(
///     target,
///     for: readers,
///     using: library,
///     as_block: CurrentInstructions,
///   )
/// }
/// ```
pub fn load_procedure(
  target: Version,
  for readers: AudienceAccess,
  using library: Library,
  as_block build: fn(String) -> InstructionBlock,
) -> Result(Option(Sourced(InstructionBlock)), Error(AgentError)) {
  use organization <- try(require_organization(readers))
  use publication <- try(library.resolve(target, readers))
  case publication {
    None -> Ok(None)
    Some(record) ->
      load_version(target, readers, library, build, organization, record)
  }
}

fn load_authority(active: Resolution, _, _) {
  Ok(active.authority)
}

fn record_decision(publisher: Publisher, id, active: Resolution, audit) {
  publisher.record(Decision(id, active.policy, audit))
}

fn load_version(
  target: Version,
  readers,
  library: Library,
  build,
  organization,
  record: Decision,
) {
  let expected = PublishProcedure(target.procedure, target.version)
  case is_eligible(record, expected, organization) {
    False -> Ok(None)
    True ->
      load_body(library.read(target, record.id, readers), organization, build)
  }
}

fn is_eligible(
  record: Decision,
  expected: Operation,
  organization: String,
) -> Bool {
  let audit = record.audit
  case audit.verdict {
    Allow ->
      #(audit.action.operation, audit.action.organization)
      == #(expected, organization)
    _ -> False
  }
}

fn load_body(result, organization, build) {
  use body <- try(result)
  case body {
    None -> Ok(None)
    Some(item) -> build_instruction(item, organization, build)
  }
}

fn build_instruction(item: Sourced(String), organization, build) {
  use _ <- try(get_memory_sources(item.origin, organization))
  Ok(Some(Sourced(item.origin, build(item.value))))
}
