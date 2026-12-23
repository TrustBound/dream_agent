import dream_agent/error.{type AgentError}
import dream_agent/question.{
  type Answer, type Question, FormAnswer, validate_answer,
}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn check_response(
  question: Question,
  values: Json,
) -> Result(Answer, Error(AgentError)) {
  validate_answer(question, FormAnswer(values))
}
