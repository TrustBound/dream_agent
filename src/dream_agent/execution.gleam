//// Typed inputs to managed execution. Constructing a command grants no
//// authority. The runtime must resolve the current binding and check the principal before dispatch.

import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}

/// A request to start an agent with the authenticated principal of the harness.
/// A pure agent definition has no organization or caller.
pub type StartCommand(services, input, output) {
  /// The input must match the agent. Supply current membership in by.
  StartCommand(
    agent: AgentBinding(services, input, output),
    input: input,
    by: Principal,
  )
}
