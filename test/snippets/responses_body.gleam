import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/openai.{
  Stateless, create_openai_model, create_request, serialize_request,
}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn responses_body(
  model_id: String,
  effort: Effort,
  tokens: Int,
) -> Result(String, ProviderFailure) {
  ModelRequest(
    reference: "translate",
    model: create_openai_model(model_id),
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
  |> create_request(Stateless)
  |> serialize_request
}
