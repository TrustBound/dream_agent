import dream_agent/bedrock.{
  type Request, create_bedrock_model, create_claude_request,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn bedrock_claude(
  model_id: String,
  host: String,
  region: String,
  effort: Effort,
  tokens: Int,
) -> Result(Request, ProviderFailure) {
  ModelRequest(
    reference: "first",
    model: create_bedrock_model(model_id),
    instructions: [StableInstructions("Translate into Italian.")],
    tools: [],
    messages: [UserMessage([UserText("Good morning")])],
    output: None,
    effort:,
    max_output_tokens: tokens,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "example",
  )
  |> create_claude_request(host:, region:)
}
