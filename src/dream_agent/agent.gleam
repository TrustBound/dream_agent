//// A pure agent definition can be created without a caller or runtime.

import dream_access.{type AgentRef}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/outcome.{AmbiguousAgent, UnknownAgent}
import dream_errors.{type Error}
import gleam/list.{filter}
import gleam/option.{None}

/// An agent carries the service, input and output types used by its harness.
pub opaque type Agent(services, input, output) {
  /// Its name is a display label. It conveys no authority.
  Agent(name: String)
}

/// A definition associated with the identity supplied by its trusted harness.
/// The same identity can span display names and definition versions.
pub opaque type AgentBinding(services, input, output) {
  /// Keep identity and definition together when building a managed command.
  AgentBinding(definition: Agent(services, input, output), reference: AgentRef)
}

/// Begin a definition with matching input and output types.
///
/// ### Name a standalone agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standalone.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, get_name}
///
/// pub fn standalone() -> String {
///   let helper: Agent(Nil, String, String) = agent(name: "helper")
///   get_name(helper)
/// }
/// ```
pub fn agent(name name: String) -> Agent(services, input, input) {
  Agent(name)
}

/// Read the agent name without starting execution.
///
/// ### Name a standalone agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standalone.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, get_name}
///
/// pub fn standalone() -> String {
///   let helper: Agent(Nil, String, String) = agent(name: "helper")
///   get_name(helper)
/// }
/// ```
pub fn get_name(agent: Agent(services, input, output)) -> String {
  agent.name
}

/// Bind a definition to a stable reference from trusted registration data.
/// Creating a binding neither registers an agent nor grants permission.
///
/// ### Use the same identity for a delegation rule and its actor <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registration.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{
///   type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
///   create_agent_ref, through,
/// }
/// import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
/// import dream_uuid.{type Uuid}
///
/// pub fn registration(
///   stored_id: Uuid,
///   by person: Principal,
/// ) -> #(Matcher, Actor) {
///   let definition: Agent(Nil, String, String) = agent(name: "Support")
///   let support =
///     create_binding(definition, reference: create_agent_ref(stored_id))
///   let key = get_agent_ref(support)
///   #(through(anyone(), key), Actor(ForPerson(person), [key]))
/// }
/// ```
pub fn create_binding(
  definition: Agent(services, input, output),
  reference reference: AgentRef,
) -> AgentBinding(services, input, output) {
  AgentBinding(definition, reference)
}

/// Read the identity used in rules, actor paths and audit records.
///
/// ### Use the same identity for a delegation rule and its actor <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registration.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{
///   type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
///   create_agent_ref, through,
/// }
/// import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
/// import dream_uuid.{type Uuid}
///
/// pub fn registration(
///   stored_id: Uuid,
///   by person: Principal,
/// ) -> #(Matcher, Actor) {
///   let definition: Agent(Nil, String, String) = agent(name: "Support")
///   let support =
///     create_binding(definition, reference: create_agent_ref(stored_id))
///   let key = get_agent_ref(support)
///   #(through(anyone(), key), Actor(ForPerson(person), [key]))
/// }
/// ```
pub fn get_agent_ref(
  binding: AgentBinding(services, input, output),
) -> AgentRef {
  binding.reference
}

/// Read the standalone definition associated with a binding.
///
/// ### Look up a definition in the current registry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/resolve_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn resolve_agent(
///   reference: AgentRef,
///   in bindings: List(AgentBinding(services, input, output)),
/// ) -> Result(String, Error(AgentError)) {
///   use binding <- try(find_binding(reference, in: bindings))
///   Ok(get_name(get_agent(binding)))
/// }
/// ```
pub fn get_agent(
  binding: AgentBinding(services, input, output),
) -> Agent(services, input, output) {
  binding.definition
}

/// Resolve the reference in the harness's current scope and selected version.
/// Reject stale or ambiguous identities without choosing by label or list order.
/// The caller still checks current permissions before dispatch.
///
/// ### Look up a definition in the current registry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/resolve_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn resolve_agent(
///   reference: AgentRef,
///   in bindings: List(AgentBinding(services, input, output)),
/// ) -> Result(String, Error(AgentError)) {
///   use binding <- try(find_binding(reference, in: bindings))
///   Ok(get_name(get_agent(binding)))
/// }
/// ```
pub fn find_binding(
  reference: AgentRef,
  in bindings: List(AgentBinding(services, input, output)),
) -> Result(AgentBinding(services, input, output), Error(AgentError)) {
  case filter(bindings, match_reference(_, reference)) {
    [binding] -> Ok(binding)
    [] ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          UnknownAgent(reference),
        )),
      )
    _ ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          AmbiguousAgent(reference),
        )),
      )
  }
}

fn match_reference(
  binding: AgentBinding(services, input, output),
  reference: AgentRef,
) -> Bool {
  binding.reference == reference
}
