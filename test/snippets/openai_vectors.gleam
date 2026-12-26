import dream_agent/embedder.{type Embedder}
import dream_agent/openai.{
  type EmbeddingService, RequestDimensions, create_openai_embedding,
}
import gleam/option.{type Option}

pub fn vectors(size: Int) -> Option(Embedder(EmbeddingService)) {
  create_openai_embedding(
    "text-embedding-3-small",
    dimensions: RequestDimensions(size),
  )
}
