import dream_agent/embedder.{type Embedder, type Embedding}
import dream_agent/embedding_batch.{
  type Accounting, type Batch, type BatchFailure, run_batches,
}
import dream_agent/gate.{type Gate}

pub fn embed_batches(
  batches: List(Batch),
  adapter: Embedder(services),
  gate: Gate,
  accounting: Accounting(services, budget),
  organization: String,
  now: fn() -> Int,
) -> Result(List(Embedding), BatchFailure) {
  run_batches(
    batches,
    adapter:,
    gate:,
    accounting:,
    organization:,
    observed_milliseconds: now,
  )
}
