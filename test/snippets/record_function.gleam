import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent, type AgentBinding}
import dream_agent/application.{
  type Application, type Journal, type Progress, apply, create_application,
  create_application_binding, run_application_step,
}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/worker.{type WorkerPolicy}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/int.{to_string}
import gleam/option.{type Option, None}
import gleam/string.{length}

pub fn register_count(
  definition: Definition(String, Int),
) -> Option(Application(String, Int)) {
  create_application(length, definition:, describe: to_string)
}

pub fn count(
  application: Application(String, Int),
  key: StepKey,
  text: String,
  journal: Journal,
  policy: WorkerPolicy,
) -> Result(Progress(Int), Error(AgentError)) {
  run_application_step(
    application,
    key:,
    input: text,
    journal:,
    policy:,
    override: None,
  )
}

pub fn bind_count(
  operation: Application(String, Int),
  reference: AgentRef,
) -> AgentBinding(services, String, Int) {
  create_application_binding(operation, reference:)
}

pub fn add_count(
  agent: Agent(services, input, String),
  operation: Application(String, Int),
  reference: AgentRef,
) -> Agent(services, input, Int) {
  agent |> apply(with: operation, reference:)
}
