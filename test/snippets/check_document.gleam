import dream_agent/application.{type Application, type Journal}
import dream_agent/check.{type CheckResult, type Refusal, run_check}
import dream_agent/error.{type AgentError}
import dream_agent/worker.{type WorkerPolicy}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/option.{None}

pub fn check_document(
  rule: Application(String, Result(String, Refusal)),
  text: String,
  key: StepKey,
  journal: Journal,
  policy: WorkerPolicy,
  next: fn(String) -> Result(value, Error(AgentError)),
) -> Result(CheckResult(value), Error(AgentError)) {
  run_check(rule, input: text, key:, journal:, policy:, override: None, next:)
}
