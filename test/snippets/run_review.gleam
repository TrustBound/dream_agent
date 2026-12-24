import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_agent_step}
import dream_errors.{type Error}

pub fn run_review(
  flow: Workflow(services),
  reviewer: AgentBinding(services, input, output),
  definition: Definition(input, output),
  draft: input,
) -> Result(output, Error(AgentError)) {
  run_agent_step(
    flow,
    key: "review",
    agent: reviewer,
    definition:,
    input: draft,
  )
}
