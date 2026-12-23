import dream_agent/provider.{type ModelResponse}
import dream_agent/turn.{type ModelWork, type StepRequest, get_request_input}

pub fn inspect_work(
  request: StepRequest(ModelWork, ModelResponse),
) -> ModelWork {
  get_request_input(request)
}
