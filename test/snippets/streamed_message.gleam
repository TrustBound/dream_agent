import dream_agent/anthropic.{
  apply_response_chunk, create_response_stream, get_response,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn streamed_message(
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let initial = create_response_stream(events:)
  use final <- try(try_fold(chunks, initial, apply_response_chunk))
  get_response(final)
}
