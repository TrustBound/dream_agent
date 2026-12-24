import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_agent/workflow.{type Workflow, run_stage}
import dream_errors.{type Error}

pub fn advance_stage(
  state: State(services, output),
  flow: Workflow(services),
) -> Result(State(services, output), Error(AgentError)) {
  run_stage(state, flow)
}
