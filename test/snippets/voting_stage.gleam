import dream_agent/agent.{type Agent, agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_agent/workflow.{
  type VoteOrder, type Voters, type Workflow, add_vote_stage, load_vote_stage,
  run_vote_stage,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn elect(
  panel: Voters(services, input, choice, reason),
  veto: List(choice),
  tie: choice,
) -> Agent(services, input, choice) {
  agent(name: "panel") |> add_vote_stage(panel, veto:, tie:)
}

pub fn inspect_vote(
  state: State(services, output),
  flow: Workflow(services),
  order: VoteOrder,
) -> Result(Option(State(services, output)), Error(AgentError)) {
  load_vote_stage(state, flow, load_order: order)
}

pub fn advance_vote(
  state: State(services, output),
  flow: Workflow(services),
  order: VoteOrder,
) -> Result(State(services, output), Error(AgentError)) {
  run_vote_stage(state, flow, load_order: order)
}
