import dream_agent/error.{type AgentError}
import dream_agent/provider.{
  type ModelEvent, type ModelReceipt, type ModelRequest, type Provider,
  run_request,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn dispatch(
  request: ModelRequest,
  adapter: Provider,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  run_request(request, adapter, events: events)
}
