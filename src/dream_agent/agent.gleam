//// A pure agent definition can be created without a caller or runtime.

/// An agent carries the service, input and output types used by its harness.
pub opaque type Agent(services, input, output) {
  /// Its name identifies the definition within a harness.
  Agent(name: String)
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
