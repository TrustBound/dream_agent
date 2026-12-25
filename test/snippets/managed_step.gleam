import dream_agent/driver.{
  type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
  type RequestSettings, run_managed_step,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type Shape}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn managed_step(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  scope: ModelScope,
  settings: RequestSettings,
  shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_managed_step(state, load, scope:, settings:, shape:)
}
