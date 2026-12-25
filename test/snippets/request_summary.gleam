import dream_agent/anthropic.{
  type CompactionRequest, type SummaryDelivery, type SummarySchema,
  serialize_compaction,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn request_summary(
  view: History,
  prepare: fn(List(Message)) -> ModelRequest,
  delivery: SummaryDelivery,
  schema: SummarySchema,
) -> Result(CompactionRequest, ProviderFailure) {
  serialize_compaction(view, prepare, delivery:, schema:)
}
