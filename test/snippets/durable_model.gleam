import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
  type RequestSettings, run_model_step,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn durable_model(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_model_step(state, load, scope:, settings:)
}
