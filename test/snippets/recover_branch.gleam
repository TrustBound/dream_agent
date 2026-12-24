import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type ForkHistory, type ForkRecovery, restore_fork}
import dream_errors.{type Error}

pub fn recover_branch(
  history: ForkHistory(value),
  registry: Registry(services),
  agent: AgentBinding(services, input, output),
  definition: Definition(input, output),
  person: Principal,
) -> Result(ForkRecovery(input, output, value), Error(AgentError)) {
  restore_fork(history, registry, agent:, definition:, by: person)
}
