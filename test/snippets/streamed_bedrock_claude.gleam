import dream_agent/bedrock.{
  apply_claude_chunk, create_claude_stream, get_claude_response,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn streamed_bedrock_claude(
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let stream = create_claude_stream(events:)
  use final <- try(try_fold(chunks, stream, apply_claude_chunk))
  get_claude_response(final)
}
