import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/workflow.{type ScriptHelper, create_script_helper}
import gleam/int.{to_string}

pub fn count_helper(
  agent: AgentBinding(services, String, Int),
  definition: Definition(String, Int),
) -> ScriptHelper(services) {
  create_script_helper(agent, definition:, present: to_string)
}
