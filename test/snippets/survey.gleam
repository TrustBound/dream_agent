import dream_access.{type Matcher}
import dream_agent/question.{Declined, create_question_policy, set_answer_after}
import dream_agent/tool.{type Tool, create_question_tool}
import gleam/time/duration.{type Duration}

pub fn survey(respondent: Matcher, delay: Duration) -> Tool(services) {
  create_question_policy(answered_by: respondent)
  |> set_answer_after(after: delay, with: Declined)
  |> create_question_tool
}
