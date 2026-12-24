//// Legacy MCP wire documents. Discovery and connection ownership stay in the router.

import dream_agent/identity.{type RpcId}
import dream_agent/internal/mcp/json_rpc.{id_to_json}
import gleam/dict.{type Dict, from_list}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{type Decoder, dict, dynamic, field, string, success}
import gleam/function.{identity}
import gleam/json.{
  type Json, dict as json_dict, object, string as json_string, to_string,
}

pub fn build_parameters(
  version: String,
  name: String,
  release: String,
  capabilities: Dict(String, Json),
) -> Dict(String, Json) {
  from_list([
    #("protocolVersion", json_string(version)),
    #("capabilities", json_dict(capabilities, identity, identity)),
    #(
      "clientInfo",
      object([#("name", json_string(name)), #("version", json_string(release))]),
    ),
  ])
}

pub fn build_handshake() -> Decoder(#(String, Dict(String, Dynamic))) {
  use version <- field("protocolVersion", string)
  use capabilities <- field("capabilities", dict(string, dynamic))
  use _ <- field("serverInfo", build_server())
  success(#(version, capabilities))
}

pub fn serialize_initialized() -> String {
  object([
    #("jsonrpc", json_string("2.0")),
    #("method", json_string("notifications/initialized")),
  ])
  |> to_string
}

pub fn serialize_answer(id: RpcId, fields: List(#(String, Json))) -> String {
  object([
    #("jsonrpc", json_string("2.0")),
    #("id", id_to_json(id)),
    #("result", object(fields)),
  ])
  |> to_string
}

fn build_server() -> Decoder(Nil) {
  use _ <- field("name", string)
  use _ <- field("version", string)
  success(Nil)
}
