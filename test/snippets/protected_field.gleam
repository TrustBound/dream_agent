import dream_agent/protection.{add_text, create_secrets, remove_secrets}
import dream_agent/provider.{type Provider, add_header_secrets}
import gleam/json.{type Json, string}
import gleam/string.{concat}

pub fn protected_field(
  chunks: List(String),
  provider: Provider,
  token token: String,
) -> Json {
  let secrets =
    create_secrets() |> add_text(token) |> add_header_secrets(provider)
  concat(chunks) |> remove_secrets(secrets) |> string
}
