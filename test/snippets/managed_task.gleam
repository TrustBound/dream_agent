import dream_agent/driver.{
  type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
  type ModelTask, type RequestSettings, run_managed_task,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type Shape}
import dream_agent/turn.{type State}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn managed_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope: ModelScope,
  settings: RequestSettings,
  shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_managed_task(state, load, started, scope:, settings:, shape:)
}
