import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type ImageDetail, Stateless, create_request, serialize_request,
  set_image_detail,
}
import dream_agent/provider.{type ModelRequest}

pub fn responses_image(
  input: ModelRequest,
  detail: ImageDetail,
) -> Result(String, ProviderFailure) {
  input
  |> create_request(Stateless)
  |> set_image_detail(detail)
  |> serialize_request
}
