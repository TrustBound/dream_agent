import dream_agent/bedrock.{type Runtime, create_bedrock_provider}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{
  type ModelEvent, type ModelReceipt, type ModelRequest, run_request,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn bedrock_provider(
  request: ModelRequest,
  runtime: Runtime,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  let provider = create_bedrock_provider(runtime)
  run_request(request, provider, events:)
}
