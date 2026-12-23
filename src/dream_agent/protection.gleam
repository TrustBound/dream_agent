//// Protect complete text fields before storage, export or delivery.
//// The harness supplies the values and controls access separately.

/// A local collection of compiled literal matchers. Never persist this value.
pub opaque type Secrets {
  /// The matchers hold no reusable output or application authority.
  Secrets(patterns: List(Pattern))
}

type Pattern

/// Begin a standalone collection. Managed runs use the validated registry.
///
/// ### Protect an assembled field before JSON encoding <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_field.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{add_text, create_secrets, remove_secrets}
/// import dream_agent/provider.{type Provider, add_header_secrets}
/// import gleam/json.{type Json, string}
/// import gleam/string.{concat}
///
/// pub fn protected_field(
///   chunks: List(String),
///   provider: Provider,
///   token token: String,
/// ) -> Json {
///   let secrets =
///     create_secrets() |> add_text(token) |> add_header_secrets(provider)
///   concat(chunks) |> remove_secrets(secrets) |> string
/// }
/// ```
pub fn create_secrets() -> Secrets {
  Secrets([])
}

/// Register an exact value. An empty string contains no secret text.
///
/// ### Protect an assembled field before JSON encoding <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_field.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{add_text, create_secrets, remove_secrets}
/// import dream_agent/provider.{type Provider, add_header_secrets}
/// import gleam/json.{type Json, string}
/// import gleam/string.{concat}
///
/// pub fn protected_field(
///   chunks: List(String),
///   provider: Provider,
///   token token: String,
/// ) -> Json {
///   let secrets =
///     create_secrets() |> add_text(token) |> add_header_secrets(provider)
///   concat(chunks) |> remove_secrets(secrets) |> string
/// }
/// ```
pub fn add_text(secrets: Secrets, value: String) -> Secrets {
  case value {
    "" -> secrets
    _ -> Secrets([build_pattern(value), ..secrets.patterns])
  }
}

/// Replace every occurrence in a complete field. Overlapping occurrences
/// are covered together. Assemble chunks first and encode the result last.
///
/// ### Protect an assembled field before JSON encoding <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_field.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{add_text, create_secrets, remove_secrets}
/// import dream_agent/provider.{type Provider, add_header_secrets}
/// import gleam/json.{type Json, string}
/// import gleam/string.{concat}
///
/// pub fn protected_field(
///   chunks: List(String),
///   provider: Provider,
///   token token: String,
/// ) -> Json {
///   let secrets =
///     create_secrets() |> add_text(token) |> add_header_secrets(provider)
///   concat(chunks) |> remove_secrets(secrets) |> string
/// }
/// ```
pub fn remove_secrets(text: String, secrets: Secrets) -> String {
  apply_patterns(text, secrets.patterns)
}

@external(erlang, "binary", "compile_pattern")
fn build_pattern(value: String) -> Pattern

@external(erlang, "dream_agent_protection_ffi", "apply_patterns")
fn apply_patterns(text: String, patterns: List(Pattern)) -> String
