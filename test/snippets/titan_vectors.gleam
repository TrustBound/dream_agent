import dream_agent/bedrock.{type EmbeddingService, create_bedrock_embedding}
import dream_agent/embedder.{type Embedder}
import gleam/option.{type Option}

pub fn vectors(
  size: Int,
  normalize: Bool,
) -> Option(Embedder(EmbeddingService)) {
  create_bedrock_embedding(
    "amazon.titan-embed-text-v2:0",
    dimensions: size,
    normalize:,
  )
}
