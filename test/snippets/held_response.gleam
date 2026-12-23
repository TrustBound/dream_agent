import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type Request, apply_response_chunk, create_held_stream, get_response,
}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn held_response(
  request: Request,
  sources: List(String),
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  use initial <- try(create_held_stream(request, sources:, events:))
  use final <- try(try_fold(chunks, initial, apply_response_chunk))
  get_response(final)
}
