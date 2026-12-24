import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_parallel_steps}
import dream_errors.{type Error}

pub fn run_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(List(output), Error(AgentError)) {
  run_parallel_steps(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
