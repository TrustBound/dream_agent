import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/turn.{type ParallelWork, type State}
import dream_agent/workflow.{
  type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
  get_parallel_stage, run_parallel_stage, stop_failed_stage,
}
import dream_errors.{type Error}

pub fn parallel_checks(
  checks: List(
    #(AgentBinding(services, String, String), Definition(String, String)),
  ),
  rule: AssignmentRule,
) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
  agent(name: "checks") |> add_parallel_stage(checks, rule:)
}

pub fn inspect_checks(
  work: ParallelWork,
) -> #(String, AssignmentRule, List(StoredInput)) {
  get_parallel_stage(work)
}

pub fn advance_checks(
  state: State(services, output),
  flow: Workflow(services),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(State(services, output), Error(AgentError)) {
  run_parallel_stage(state, flow, stop:)
}

pub fn close_checks(
  state: State(services, output),
  flow: Workflow(services),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(Nil, Error(AgentError)) {
  stop_failed_stage(state, flow, stop:)
}
