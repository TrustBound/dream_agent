import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, run_required_group,
}
import dream_errors.{type Error}

pub fn drive_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_required_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
    stop:,
  )
}
