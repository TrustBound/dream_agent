import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type AssignmentRule, type GroupStop, type RequiredGroup, type Workflow,
  stop_failed_agents,
}
import dream_errors.{type Error}

pub fn stop_checks(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  policy: AssignmentRule,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  stop_failed_agents(
    flow,
    key: "checks",
    agents:,
    input: draft,
    require: policy,
    stop:,
  )
}
