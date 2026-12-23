import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
import dream_agent/provider.{
  type ServerEvent, type StreamStep, Reading, ResponseReady, apply_chunk,
  create_event_stream, get_stream_result,
}
import gleam/list.{reverse, try_fold}
import gleam/result.{try}

pub fn receive_events(
  chunks: List(BitArray),
) -> Result(List(ServerEvent), ProviderFailure) {
  let reader = create_event_stream([], handle: handle_event)
  use final <- try(try_fold(chunks, reader, apply_chunk))
  get_stream_result(final)
}

fn handle_event(
  previous: List(ServerEvent),
  event: ServerEvent,
) -> Result(StreamStep(List(ServerEvent), List(ServerEvent)), ProviderFailure) {
  case event.name, event.data {
    "finish", "done" -> Ok(ResponseReady(reverse(previous)))
    "fault", _ -> Error(ResponseUnreadable("Invalid example response"))
    _, _ -> Ok(Reading([event, ..previous]))
  }
}
