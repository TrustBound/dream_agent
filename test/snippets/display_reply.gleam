import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError, handle_tripwire}
import dream_agent/event.{type Update, RunFinished, create_checked_text}
import dream_agent/outcome.{outcome_to_summary}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn display_reply(
  agent: Agent(services, input, output),
  text: String,
) -> Result(Update, Error(AgentError)) {
  case create_checked_text(agent, text) {
    Ok(update) -> Ok(update)
    Error(problem) -> {
      use outcome <- try(handle_tripwire(problem))
      Ok(RunFinished(outcome_to_summary(outcome)))
    }
  }
}
