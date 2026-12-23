import dream_agent/protection.{type Secrets}
import dream_agent/provider.{type ModelRequest}
import dream_agent/recorder.{
  type Answer, type Mode, type RecordingFault, run_recorded, start_recorder,
  stop_recorder,
}
import gleam/result.{try}

pub fn recorded_call(
  request: ModelRequest,
  live: fn(ModelRequest) -> Answer,
  file path: String,
  mode selected: Mode,
  secrets secrets: Secrets,
) -> Result(Answer, RecordingFault) {
  use active <- try(start_recorder(file: path, mode: selected, secrets:))
  let outcome = run_recorded(request, active, live:)
  use Nil <- try(stop_recorder(active))
  outcome
}
