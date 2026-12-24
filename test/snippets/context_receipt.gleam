import dream_agent/anthropic.{
  type CompactionReceipt, type ContextEdit, parse_compaction,
  parse_context_edits,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History, type Source}

pub fn read_summary(
  body: String,
  original: History,
  source: Source,
) -> Result(CompactionReceipt, ProviderFailure) {
  parse_compaction(body, from: original, at: source)
}

pub fn read_edits(
  context: String,
) -> Result(List(ContextEdit), ProviderFailure) {
  parse_context_edits(context)
}
