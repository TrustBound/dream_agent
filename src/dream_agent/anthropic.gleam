//// Prepare a private request for the Anthropic Messages API. Encoding
//// performs no network operation and grants no authority to invoke a tool.

import dream_agent/failure.{type ProviderFailure}
import dream_agent/internal/anthropic/request.{provider_name, serialize_body}
import dream_agent/provider.{type Model, type ModelRequest, Model, ModelOptions}

/// Select a Messages model by its provider ID. Choose a model that supports
/// the requested effort and input types.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> serialize_request
/// }
/// ```
pub fn create_anthropic_model(id: String) -> Model {
  Model(provider_name, id, ModelOptions([]))
}

/// Encode the streaming request body using the supplied output budget.
/// Pass only authorized history. This body contains private content.
/// Unsupported options and mismatched tool results fail locally.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> serialize_request
/// }
/// ```
pub fn serialize_request(
  request: ModelRequest,
) -> Result(String, ProviderFailure) {
  serialize_body(request)
}
