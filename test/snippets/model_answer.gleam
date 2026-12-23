import dream_agent/provider.{type ModelResponse}
import dream_agent/turn.{
  type ModelWork, type Reply, type StepRequest, create_reply,
}

pub fn model_answer(
  request: StepRequest(ModelWork, ModelResponse),
  answer: ModelResponse,
) -> Reply {
  create_reply(request, result: Ok(answer))
}
