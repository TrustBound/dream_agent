//// Share the strict JSON-RPC codec between MCP and remote agent calls.
//// Only the wire parser knows whether the peer supplied an ID.

import dream_agent/failure.{
  type McpFailure, InvalidEnvelope, InvalidPacket, RemoteFailure,
}
import dream_agent/identity.{type RpcId, IntegerId, TextId}
import dream_json/json_decoders.{optional_field_decoder}
import gleam/dict.{type Dict, has_key}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type Decoder, dict, dynamic, field, int, map, one_of, optional, optional_field,
  run, string, success,
}
import gleam/function.{identity}
import gleam/json.{
  type Json, dict as json_dict, int as json_int, object, string as json_string,
  to_string,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

pub type Packet {
  Request(id: RpcId, method: String, params: Option(Dict(String, Dynamic)))
  Notice(method: String, params: Option(Dict(String, Dynamic)))
  Response(id: RpcId, answer: Result(Dict(String, Dynamic), McpFailure))
}

type Fault {
  Fault(id: Option(RpcId), code: Int, message: String, data: Option(Dynamic))
}

pub fn parse_packet(document: String) -> Result(Packet, McpFailure) {
  use value <- try(parse_document(document))
  use version <- try(validate_field(value, build_version()))
  case version {
    "2.0" -> parse_envelope(value)
    _ -> Error(InvalidEnvelope)
  }
}

pub fn serialize_request(
  id: RpcId,
  method: String,
  params: Option(Dict(String, Json)),
) -> String {
  let fields = case params {
    None -> []
    Some(params) -> [#("params", json_dict(params, identity, identity))]
  }
  object([
    #("jsonrpc", json_string("2.0")),
    #("id", id_to_json(id)),
    #("method", json_string(method)),
    ..fields
  ])
  |> to_string
}

@external(erlang, "dream_agent_rpc_ffi", "parse_document")
pub fn parse_document(document: String) -> Result(Dynamic, McpFailure)

pub fn id_to_json(id: RpcId) -> Json {
  case id {
    IntegerId(number) -> json_int(number)
    TextId(text) -> json_string(text)
  }
}

fn validate_field(
  value: Dynamic,
  decoder: Decoder(a),
) -> Result(a, McpFailure) {
  run(value, decoder) |> map_error(InvalidPacket)
}

fn build_version() -> Decoder(String) {
  use version <- field("jsonrpc", string)
  success(version)
}

fn parse_envelope(value: Dynamic) -> Result(Packet, McpFailure) {
  use fields <- try(validate_field(value, dict(string, dynamic)))
  route_packet(value, fields)
}

fn route_packet(
  value: Dynamic,
  fields: Dict(String, Dynamic),
) -> Result(Packet, McpFailure) {
  case
    has_key(fields, "method"),
    has_key(fields, "result"),
    has_key(fields, "error"),
    has_key(fields, "params")
  {
    True, False, False, _ -> validate_field(value, build_method())
    False, True, False, False -> validate_field(value, build_response())
    False, False, True, False -> parse_remote_failure(value)
    _, _, _, _ -> Error(InvalidEnvelope)
  }
}

fn build_id() -> Decoder(RpcId) {
  one_of(map(int, IntegerId), or: [map(string, TextId)])
}

fn build_method() -> Decoder(Packet) {
  use method <- field("method", string)
  use id <- optional_field_decoder("id", build_id())
  use params <- optional_field_decoder("params", dict(string, dynamic))
  success(build_call(id, method, params))
}

fn build_call(
  id: Option(RpcId),
  method: String,
  params: Option(Dict(String, Dynamic)),
) -> Packet {
  case id {
    Some(key) -> Request(key, method, params)
    None -> Notice(method, params)
  }
}

fn build_response() -> Decoder(Packet) {
  use id <- field("id", build_id())
  use payload <- field("result", dict(string, dynamic))
  success(Response(id, Ok(payload)))
}

fn build_fault() -> Decoder(Fault) {
  use id <- optional_field("id", None, optional(build_id()))
  use fault <- field("error", build_details())
  success(Fault(id, fault.0, fault.1, fault.2))
}

fn build_details() -> Decoder(#(Int, String, Option(Dynamic))) {
  use code <- field("code", int)
  use message <- field("message", string)
  use data <- optional_field_decoder("data", dynamic)
  success(#(code, message, data))
}

fn parse_remote_failure(value: Dynamic) -> Result(Packet, McpFailure) {
  use fault <- try(validate_field(value, build_fault()))
  let reason = RemoteFailure(fault.id, fault.code, fault.message, fault.data)
  case fault.id {
    None -> Error(reason)
    Some(id) -> Ok(Response(id, Error(reason)))
  }
}
