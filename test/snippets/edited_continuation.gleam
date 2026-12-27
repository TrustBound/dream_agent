import dream_agent/anthropic.{
  type Continuation, type ToolClearing, serialize_edited_continuation,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn edited_continuation(
  view: History,
  prepare: fn(List(Message)) -> ModelRequest,
  policy: ToolClearing,
) -> Result(Continuation, ProviderFailure) {
  serialize_edited_continuation(view, prepare, policy)
}
