import dream_agent/error.{type AgentError}
import dream_agent/question.{type Question, choice_schema}
import dream_agent/schema.{parse_input}
import dream_errors.{type Error}

pub fn choice_input(raw: String) -> Result(Question, Error(AgentError)) {
  parse_input(raw, using: choice_schema())
}
