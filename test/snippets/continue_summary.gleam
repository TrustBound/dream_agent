import dream_agent/anthropic.{type Continuation, serialize_continuation}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn continue_summary(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
) -> Result(Continuation, ProviderFailure) {
  serialize_continuation(history, prepare)
}
