import dream_agent/bedrock.{
  type Request, type Transport, create_credentials, run_signed_request,
  set_session_token,
}
import dream_agent/failure.{type ProviderFailure}
import gleam/option.{Some}
import gleam/time/timestamp.{type Timestamp}

pub fn sign_request(
  request: Request,
  at: Timestamp,
  access: String,
  secret: String,
  token: String,
  send: Transport(response),
) -> Result(response, ProviderFailure) {
  let identity =
    create_credentials(access_key_id: access, secret_access_key: secret)
    |> set_session_token(token)
  run_signed_request(request, at:, credentials: fn() { Some(identity) }, send:)
}
