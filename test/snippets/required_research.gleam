import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type RequiredGroup, type Workflow, load_required_group,
}
import dream_errors.{type Error}

pub fn required_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  load_required_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
