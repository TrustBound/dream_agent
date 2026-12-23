import dream_agent/bedrock_stream.{
  type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
import gleam/list.{reverse, try_fold}
import gleam/result.{try}

pub fn bedrock_frames(
  chunks: List(BitArray),
) -> Result(List(BitArray), ProviderFailure) {
  let stream = create_stream([], handle: handle_event)
  use final <- try(try_fold(chunks, stream, apply_chunk))
  get_stream_result(final)
}

// A scripted model uses a dedicated terminal payload. Real adapters
// must verify their own provider's terminal response.
fn handle_event(
  parts: List(BitArray),
  event: Event,
) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
  use payload <- try(parse_model_chunk(event))
  case payload {
    <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
    _ -> Ok(Reading([payload, ..parts]))
  }
}
