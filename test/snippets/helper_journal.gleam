import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/subagent.{
  type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
  load_helper, save_report, start_helper,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn ask_helper(
  parent: Parent,
  commands: HelperStore(store, services),
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
  question: String,
) -> Result(RunId, Error(AgentError)) {
  use helper <- try(start_helper(
    parent,
    commands,
    agent:,
    definition:,
    input: question,
  ))
  Ok(get_child(helper).run.id)
}

pub fn recover(
  id: RunId,
  commands: HelperStore(store, services),
  parent: Parent,
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
) -> Result(Helper(services, output), Error(AgentError)) {
  load_helper(id, commands, parent:, agent:, definition:)
}

pub fn deliver(
  helper: Helper(services, output),
  commands: HelperStore(store, services),
  claim: TreeClaim,
) -> Result(output, Error(AgentError)) {
  save_report(helper, commands, claim:)
}
