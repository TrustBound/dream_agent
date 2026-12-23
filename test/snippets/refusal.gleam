import dream_agent/error.{AgentError, agent_error_to_dream_error, format_error}
import dream_agent/outcome.{AnswerRefused, WrongOrganization}
import dream_errors.{get_kind_name}
import gleam/option.{None}

pub fn refusal() -> #(String, String) {
  let cause = AgentError(None, None, AnswerRefused(WrongOrganization))
  let error = agent_error_to_dream_error(cause)
  #(get_kind_name(error), format_error(cause))
}
