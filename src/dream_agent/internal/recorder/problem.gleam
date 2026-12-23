//// A closed vocabulary of provider failures in a recording.
//// Decode known cases only. No term deserialization or atom creation.

import dream_agent/failure.{
  type ProviderFailure, type RequestFault, ConnectionFailed, CredentialsRejected,
  InvalidBedrockHost, InvalidModelId, InvalidProviderData, InvalidRequest,
  InvalidSigningRegion, InvalidTextDocument, InvalidToolCorrelation,
  MissingImageDetail, Overloaded, PartialByte, ProviderMismatch, RateLimited,
  RequestRejected, ResponseFailed, ResponseUnreadable, ScriptExhausted,
  ScriptStopped, SpendCapReached, StateMismatch, StreamBroken, StreamRejected,
  UnexpectedRequest, UnsupportedCache, UnsupportedContext, UnsupportedDocument,
  UnsupportedEffort, UnsupportedImage, UnsupportedModelOptions,
  UnsupportedOutput, UnsupportedProviderItem, UnsupportedReasoning,
  UnsupportedTools,
}
import gleam/dynamic/decode.{
  type DecodeError as FieldError, type Decoder, DecodeError as FieldError, at,
  failure, field, list, map, optional, success, then,
}
import gleam/json.{
  type DecodeError, type Json, UnableToDecode, UnexpectedByte,
  UnexpectedEndOfInput, UnexpectedSequence, array, nullable, object,
}

pub fn failure_to_json(reason: ProviderFailure) -> Json {
  case reason {
    UnexpectedRequest(reference) ->
      build_object("unexpected_request", [
        #("reference", json.string(reference)),
      ])
    ScriptExhausted -> build_object("script_exhausted", [])
    ScriptStopped -> build_object("script_stopped", [])
    RateLimited(retry_after_milliseconds) ->
      build_object("rate_limited", [
        #(
          "retry_after_milliseconds",
          nullable(retry_after_milliseconds, json.int),
        ),
      ])
    SpendCapReached -> build_object("spend_cap_reached", [])
    Overloaded -> build_object("overloaded", [])
    InvalidRequest(fault) ->
      build_object("invalid_request", [
        #("fault", json.string(format_fault(fault))),
      ])
    RequestRejected(status, code, message) ->
      build_object("request_rejected", [
        #("status", json.int(status)),
        #("code", json.string(code)),
        #("message", json.string(message)),
      ])
    CredentialsRejected -> build_object("credentials_rejected", [])
    ConnectionFailed(message) ->
      build_object("connection_failed", [#("message", json.string(message))])
    StreamBroken(message) ->
      build_object("stream_broken", [#("message", json.string(message))])
    StreamRejected(code, message) ->
      build_object("stream_rejected", [
        #("code", json.string(code)),
        #("message", json.string(message)),
      ])
    ResponseFailed(id, code, message) ->
      build_object("response_failed", [
        #("id", json.string(id)),
        #("code", json.string(code)),
        #("message", json.string(message)),
      ])
    InvalidProviderData(problem) ->
      build_object("invalid_provider_data", [
        #("problem", problem_to_json(problem)),
      ])
    ResponseUnreadable(message) ->
      build_object("response_unreadable", [#("message", json.string(message))])
    ProviderMismatch -> build_object("provider_mismatch", [])
    StateMismatch -> build_object("state_mismatch", [])
  }
}

pub fn build_failure() -> Decoder(ProviderFailure) {
  field("type", decode.string, route_failure)
}

fn route_failure(kind: String) -> Decoder(ProviderFailure) {
  case kind {
    "unexpected_request" ->
      map(at(["reference"], decode.string), UnexpectedRequest)
    "script_exhausted" -> success(ScriptExhausted)
    "script_stopped" -> success(ScriptStopped)
    "rate_limited" ->
      map(at(["retry_after_milliseconds"], optional(decode.int)), RateLimited)
    "spend_cap_reached" -> success(SpendCapReached)
    "overloaded" -> success(Overloaded)
    "invalid_request" ->
      map(at(["fault"], then(decode.string, parse_fault)), InvalidRequest)
    "request_rejected" -> build_request_rejected()
    "credentials_rejected" -> success(CredentialsRejected)
    "connection_failed" -> map(at(["message"], decode.string), ConnectionFailed)
    "stream_broken" -> map(at(["message"], decode.string), StreamBroken)
    "stream_rejected" -> build_stream_rejected()
    "response_failed" -> build_response_failed()
    "invalid_provider_data" ->
      map(at(["problem"], build_problem()), InvalidProviderData)
    "response_unreadable" ->
      map(at(["message"], decode.string), ResponseUnreadable)
    "provider_mismatch" -> success(ProviderMismatch)
    "state_mismatch" -> success(StateMismatch)
    _ -> failure(ScriptExhausted, "recorded failure type")
  }
}

fn build_request_rejected() -> Decoder(ProviderFailure) {
  use status <- field("status", decode.int)
  use code <- field("code", decode.string)
  use message <- field("message", decode.string)
  success(RequestRejected(status, code, message))
}

fn build_stream_rejected() -> Decoder(ProviderFailure) {
  use code <- field("code", decode.string)
  use message <- field("message", decode.string)
  success(StreamRejected(code, message))
}

fn build_response_failed() -> Decoder(ProviderFailure) {
  use id <- field("id", decode.string)
  use code <- field("code", decode.string)
  use message <- field("message", decode.string)
  success(ResponseFailed(id, code, message))
}

fn format_fault(fault: RequestFault) -> String {
  case fault {
    InvalidBedrockHost -> "invalid_bedrock_host"
    InvalidSigningRegion -> "invalid_signing_region"
    InvalidModelId -> "invalid_model_id"
    InvalidToolCorrelation -> "invalid_tool_correlation"
    MissingImageDetail -> "missing_image_detail"
    PartialByte -> "partial_byte"
    InvalidTextDocument -> "invalid_text_document"
    UnsupportedDocument -> "unsupported_document"
    UnsupportedReasoning -> "unsupported_reasoning"
    UnsupportedProviderItem -> "unsupported_provider_item"
    UnsupportedModelOptions -> "unsupported_model_options"
    UnsupportedTools -> "unsupported_tools"
    UnsupportedEffort -> "unsupported_effort"
    UnsupportedImage -> "unsupported_image"
    UnsupportedOutput -> "unsupported_output"
    UnsupportedCache -> "unsupported_cache"
    UnsupportedContext -> "unsupported_context"
  }
}

fn parse_fault(value: String) -> Decoder(RequestFault) {
  case value {
    "invalid_bedrock_host" -> success(InvalidBedrockHost)
    "invalid_signing_region" -> success(InvalidSigningRegion)
    "invalid_model_id" -> success(InvalidModelId)
    "invalid_tool_correlation" -> success(InvalidToolCorrelation)
    "missing_image_detail" -> success(MissingImageDetail)
    "partial_byte" -> success(PartialByte)
    "invalid_text_document" -> success(InvalidTextDocument)
    "unsupported_document" -> success(UnsupportedDocument)
    "unsupported_reasoning" -> success(UnsupportedReasoning)
    "unsupported_provider_item" -> success(UnsupportedProviderItem)
    "unsupported_model_options" -> success(UnsupportedModelOptions)
    "unsupported_tools" -> success(UnsupportedTools)
    "unsupported_effort" -> success(UnsupportedEffort)
    "unsupported_image" -> success(UnsupportedImage)
    "unsupported_output" -> success(UnsupportedOutput)
    "unsupported_cache" -> success(UnsupportedCache)
    "unsupported_context" -> success(UnsupportedContext)
    _ -> failure(InvalidModelId, "recorded request fault")
  }
}

fn build_object(kind: String, values: List(#(String, Json))) -> Json {
  object([#("type", json.string(kind)), ..values])
}

fn problem_to_json(problem: DecodeError) -> Json {
  case problem {
    UnexpectedEndOfInput -> build_object("end", [])
    UnexpectedByte(byte) ->
      build_object("byte", [#("value", json.string(byte))])
    UnexpectedSequence(value) ->
      build_object("sequence", [#("value", json.string(value))])
    UnableToDecode(errors) ->
      build_object("fields", [#("errors", array(errors, field_to_json))])
  }
}

fn field_to_json(problem: FieldError) -> Json {
  object([
    #("expected", json.string(problem.expected)),
    #("found", json.string(problem.found)),
    #("path", array(problem.path, json.string)),
  ])
}

fn build_problem() -> Decoder(DecodeError) {
  field("type", decode.string, route_problem)
}

fn route_problem(kind: String) -> Decoder(DecodeError) {
  case kind {
    "end" -> success(UnexpectedEndOfInput)
    "byte" -> map(at(["value"], decode.string), UnexpectedByte)
    "sequence" -> map(at(["value"], decode.string), UnexpectedSequence)
    "fields" -> map(at(["errors"], list(build_field())), UnableToDecode)
    _ -> failure(UnexpectedEndOfInput, "recorded decoding problem")
  }
}

fn build_field() -> Decoder(FieldError) {
  use expected <- field("expected", decode.string)
  use found <- field("found", decode.string)
  use path <- field("path", list(decode.string))
  success(FieldError(expected, found, path))
}
