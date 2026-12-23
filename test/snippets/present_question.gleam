import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/question.{
  type Question, type QuestionRequest, build_question_request,
  create_question_policy,
}
import dream_errors.{type Error}

pub fn present_question(
  question: Question,
  respondent: Matcher,
) -> Result(QuestionRequest, Error(AgentError)) {
  build_question_request(
    question,
    create_question_policy(answered_by: respondent),
  )
}
