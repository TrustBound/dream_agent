//// Keep AI attribution with outward stand-in content. Presentation and
//// audience checks belong to the application. Attribution grants no authority.

import dream_access.{
  type Actor, type AgentRef, type Principal, Actor, StandingInFor,
}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type PublicationWriter, type WindowMode, PublicationWriter,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{StandInChanged}
import dream_agent/topic.{type MessageId, type Publication}
import dream_errors.{type Error}
import gleam/result.{try}

/// A mandatory AI mark with the responsible agent and scoped owner identity.
/// Role lists, grant IDs and helper paths remain private.
pub type Attribution {
  /// Resolve names for the authorized audience when rendering.
  AiOnBehalfOf(agent: AgentRef, organization: String, person: String)
}

/// A transport-neutral projection for checked HTTP and agent replies.
pub type Attributed(value) {
  /// Keep the mark even if the body is later removed.
  Attributed(attribution: Attribution, content: value)
}

/// Trusted connection and authenticated delegation for one publication.
pub type DelegatedWriter(connection) {
  /// Recheck the live grant and permissions before committing the attribution,
  /// message, deliveries and wake-ups in the same transaction.
  DelegatedWriter(
    connection: connection,
    actor: Actor,
    proposed: MessageId,
    save: fn(connection, Actor, Attributed(Publication), WindowMode, Int) ->
      Result(MessageId, Error(AgentError)),
  )
}

/// Project checked output without exposing the private delegation evidence.
///
/// ### Attribute outward stand-in replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/attributed_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/disclosure.{
///   type Attributed, type DelegatedWriter, create_attributed_output,
///   create_delegated_writer,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type PublicationWriter}
/// import dream_errors.{type Error}
///
/// pub fn project_reply(
///   checked: value,
///   actor: Actor,
/// ) -> Result(Attributed(value), Error(AgentError)) {
///   create_attributed_output(checked, by: actor)
/// }
///
/// pub fn attributed_writer(
///   store: DelegatedWriter(connection),
/// ) -> PublicationWriter(DelegatedWriter(connection)) {
///   create_delegated_writer(store)
/// }
/// ```
pub fn create_attributed_output(
  content: value,
  by actor: Actor,
) -> Result(Attributed(value), Error(AgentError)) {
  case actor {
    Actor(StandingInFor(person, _), [agent, ..]) ->
      Ok(Attributed(
        AiOnBehalfOf(agent, person.organization, person.id),
        content,
      ))
    _ -> Error(create_error(StandInChanged))
  }
}

/// Use the standard publisher with the original authorized delegation.
/// Preserve the stored mark when returning an existing duplicate.
///
/// ### Attribute outward stand-in replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/attributed_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/disclosure.{
///   type Attributed, type DelegatedWriter, create_attributed_output,
///   create_delegated_writer,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type PublicationWriter}
/// import dream_errors.{type Error}
///
/// pub fn project_reply(
///   checked: value,
///   actor: Actor,
/// ) -> Result(Attributed(value), Error(AgentError)) {
///   create_attributed_output(checked, by: actor)
/// }
///
/// pub fn attributed_writer(
///   store: DelegatedWriter(connection),
/// ) -> PublicationWriter(DelegatedWriter(connection)) {
///   create_delegated_writer(store)
/// }
/// ```
pub fn create_delegated_writer(
  writer: DelegatedWriter(connection),
) -> PublicationWriter(DelegatedWriter(connection)) {
  PublicationWriter(writer, writer.proposed, save_attributed_message)
}

fn save_attributed_message(
  writer: DelegatedWriter(connection),
  person: Principal,
  publication: Publication,
  mode: WindowMode,
  nanoseconds: Int,
) -> Result(MessageId, Error(AgentError)) {
  use output <- try(create_attributed_output(publication, by: writer.actor))
  let AiOnBehalfOf(_, organization, owner) = output.attribution
  case #(organization, owner) == #(person.organization, person.id) {
    False -> Error(create_error(StandInChanged))
    True ->
      writer.save(writer.connection, writer.actor, output, mode, nanoseconds)
  }
}
