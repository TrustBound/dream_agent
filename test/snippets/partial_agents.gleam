import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type SuccessPolicy, type Workflow,
  run_partial_agents,
}
import dream_errors.{type Error}

pub fn partial_agents(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  policy: SuccessPolicy,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_partial_agents(
    flow,
    key: "checks",
    agents:,
    input: draft,
    require: policy,
    stop:,
  )
}
