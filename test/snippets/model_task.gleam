import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
  type ModelTask, type RequestSettings, run_model_task, stop_model_task,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn drive_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_model_task(state, load, started, scope:, settings:)
}

pub fn interrupt_task(task: ModelTask) -> Nil {
  stop_model_task(task)
}
