import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type Request, serialize_request, set_prompt_cache_options,
}

pub fn response_cache(request: Request) -> Result(String, ProviderFailure) {
  request |> set_prompt_cache_options |> serialize_request
}
