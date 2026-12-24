import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/question.{type Answer, type Question}
import dream_agent/workflow.{
  type Step, type StepJournal, type StepResult, ask_step, current_time_step,
  random_step, run_step, wait_step,
}
import dream_errors.{type Error}
import gleam/time/duration.{type Duration}
import gleam/time/timestamp.{type Timestamp}

pub fn follow_up(delay: Duration) -> Step(Nil) {
  wait_step(key: "follow-up", for: delay)
}

pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
  ask_step(key: "owner", question:, answered_by: reviewer)
}

pub fn observed_at(
  journal: StepJournal,
) -> Result(StepResult(Timestamp), Error(AgentError)) {
  current_time_step(key: "observed") |> run_step(journal)
}

pub fn sample(
  journal: StepJournal,
) -> Result(StepResult(BitArray), Error(AgentError)) {
  random_step(key: "sample") |> run_step(journal)
}
