//// Encode a private, already authorized OpenAI Responses request.
//// This module makes no network calls and holds no credentials.

import dream_agent/failure.{type ProviderFailure}
import dream_agent/internal/openai/request.{
  type Context, First, Follow, Private, provider_name, serialize_body,
}
import dream_agent/provider.{type Model, type ModelRequest, Model, ModelOptions}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}

/// The harness decides whether this request uses provider-held history.
pub type Conversation {
  /// Rebuild from permitted journal items and disable storage.
  Stateless
  /// Explicitly opt in to storage for the first response.
  StartConversation
  /// Supply the original source sequence after fresh authorization and the
  /// unfulfilled calls from that exact response. Send just the new input.
  ContinueConversation(
    authorized_sources: List(String),
    pending: List(PendingCall),
  )
}

/// A previous provider call awaiting an observation.
pub type PendingCall {
  /// Use the provider's call ID and function name, never a business key.
  PendingCall(call_id: String, name: String)
}

/// Required by the provider for an image. Support depends on the model.
pub type ImageDetail {
  /// Delegate image fidelity to the selected model.
  Automatic
  /// Ask for low detail.
  LowDetail
  /// Ask for high detail.
  HighDetail
  /// Request the original image detail.
  OriginalDetail
}

/// An input paired with a deliberate storage choice.
pub opaque type Request {
  /// The internal settings never appear as free-form model arguments.
  Request(input: ModelRequest, context: Context, detail: Option(String))
}

/// Identify the Responses adapter and the caller's model.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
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
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn create_openai_model(id: String) -> Model {
  Model(provider_name, id, ModelOptions([]))
}

/// Prepare a previously authorized input for encoding.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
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
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn create_request(
  input: ModelRequest,
  conversation: Conversation,
) -> Request {
  Request(input, conversation_to_context(conversation), None)
}

/// Select the required detail for user images and tool result images.
///
/// ### Select image fidelity explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_image.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   type ImageDetail, Stateless, create_request, serialize_request,
///   set_image_detail,
/// }
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn responses_image(
///   input: ModelRequest,
///   detail: ImageDetail,
/// ) -> Result(String, ProviderFailure) {
///   input
///   |> create_request(Stateless)
///   |> set_image_detail(detail)
///   |> serialize_request
/// }
/// ```
pub fn set_image_detail(request: Request, detail: ImageDetail) -> Request {
  Request(..request, detail: Some(detail_to_string(detail)))
}

/// Check references and emit the streamed Responses JSON body.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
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
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn serialize_request(request: Request) -> Result(String, ProviderFailure) {
  serialize_body(request.input, request.context, request.detail)
}

fn conversation_to_context(conversation: Conversation) -> Context {
  case conversation {
    Stateless -> Private
    StartConversation -> First
    ContinueConversation(sources, calls) ->
      Follow(sources, map(calls, call_to_pair))
  }
}

fn call_to_pair(call: PendingCall) -> #(String, String) {
  #(call.call_id, call.name)
}

fn detail_to_string(detail: ImageDetail) -> String {
  case detail {
    Automatic -> "auto"
    LowDetail -> "low"
    HighDetail -> "high"
    OriginalDetail -> "original"
  }
}
