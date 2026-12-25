import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/topic.{type MessageId}
import dream_agent/turn.{type PublicationWork, type State}
import dream_agent/workflow.{type StepKey, type Workflow, run_publication_step}
import dream_errors.{type Error}

pub fn advance_publication(
  state: State(services, output),
  flow: Workflow(services),
  save: fn(Parent, StepKey, PublicationWork) ->
    Result(MessageId, Error(AgentError)),
) {
  run_publication_step(state, flow, save:)
}
