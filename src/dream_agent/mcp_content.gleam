//// Read untrusted content on a registered MCP connection. Resolve access
//// before sending and again before releasing any returned content. The
//// caller owns the selection, credential binding and subsequent publication.

import dream_agent/error.{type AgentError}
import dream_agent/failure.{InvalidPacket}
import dream_agent/identity.{type RpcId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/mcp.{
  type Answer, type Call, type Session, Call, Legacy, get_server_name,
  load_protocol, start_content_read,
}
import dream_agent/message.{type UserPart}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import gleam/bit_array.{base64_decode}
import gleam/dict.{type Dict, from_list, has_key, to_list}
import gleam/dynamic.{type Dynamic, properties, string as dynamic_string}
import gleam/dynamic/decode.{
  type DecodeError, type Decoder, dict, dynamic, failure, field, float, int,
  list, map as decode_map, one_of, optional_field, run, string, success, then,
}
import gleam/erlang/process.{type Monitor, type Selector, map_selector}
import gleam/erlang/reference.{type Reference}
import gleam/function.{identity}
import gleam/json.{dict as json_dict, string as json_string}
import gleam/list.{map, try_each, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

/// The operation checked by the harness. A resource URI is opaque to the host.
pub type Read {
  /// Resolve an exact resource, including a file of an approved skill.
  ReadResource(uri: String)
  /// Preserve prompt arguments as their original string values.
  GetPrompt(name: String, arguments: Dict(String, String))
  /// Inspect the manifest of a skill offered by the negotiated extension.
  GetSkill(uri: String)
}

/// The identity supplied by the application, bound to the exact connection.
pub type ContentServer {
  /// Check the current audience, registration and requested operation.
  /// Reject revoked access even if the original request was permitted.
  ContentServer(
    session: Session,
    audience: Reference,
    authorize: fn(Origin, Read) -> Result(Nil, Error(AgentError)),
  )
}

/// Retain the request separately from each returned URI and message.
pub type Origin {
  /// A display name alone never identifies a server or an audience.
  Origin(
    server: String,
    session: Session,
    audience: Reference,
    id: RpcId,
    request: Read,
  )
}

/// Select once and release the monitor on completion or abandonment.
pub type ContentRequest {
  /// A reply is private until the application releases it to an audience.
  ContentRequest(
    watch: Monitor,
    replies: Selector(Result(ContentReply, Error(AgentError))),
  )
}

/// The original private evidence accompanies its checked projection.
pub type ContentReply {
  /// Keep all extension fields, annotations and result metadata.
  ContentReply(origin: Origin, content: Content, fields: Dict(String, Dynamic))
}

/// An observation cannot install a tool, execute a script or grant access.
pub type Content {
  /// One read can return several ordered items.
  ResourceContents(parts: List(ResourcePart))
  /// Retain the speaker on every prompt message.
  PromptMessages(messages: List(PromptMessage))
  /// Unverified metadata for the application's skill review.
  SkillOffered(offer: SkillOffer)
  /// The exact continuation request remains in the private reply fields.
  InputRequested
}

/// Retain both text and binary resources without coercion.
pub type ResourcePart {
  /// A resource may have a different URI from the request.
  ResourcePart(uri: String, media_type: Option(String), body: ResourceBody)
}

/// The declared resource payload.
pub type ResourceBody {
  /// Text including whitespace.
  ResourceText(text: String)
  /// Decoded bytes.
  ResourceBlob(data: BitArray)
}

/// The server describes a speaker. It does not authenticate a person.
pub type Speaker {
  /// A quoted user message.
  User
  /// A quoted assistant message.
  Assistant
}

/// A single message in the server's order.
pub type PromptMessage {
  /// Keep the full original fields for annotations and extensions.
  PromptMessage(
    speaker: Speaker,
    part: PromptPart,
    fields: Dict(String, Dynamic),
  )
}

/// Supported prompt content is inert until the application reviews it.
pub type PromptPart {
  /// Literal template output.
  Text(value: String)
  /// An image with its supplied MIME type.
  Image(media_type: String, data: BitArray)
  /// Encoded audio with no playback or audio dependencies.
  Audio(media_type: String, data: BitArray)
  /// Data supplied within the prompt.
  Embedded(resource: ResourcePart)
  /// Never follow a link automatically.
  Link(uri: String, name: String)
}

/// An entry for review. Verify the manifest and content before activation.
pub type SkillOffer {
  /// Frontmatter is untrusted even when the server is known.
  SkillOffer(
    uri: String,
    frontmatter: Dict(String, Dynamic),
    resources: Manifest,
  )
}

/// Content integrity evidence advertised by the server.
pub type Manifest {
  /// The server states that no stable manifest exists.
  DynamicFiles
  /// Bind consent to the verified files, including the main document.
  DeclaredFiles(files: List(SkillFile))
}

/// An unverified file descriptor. Reading it requires its own permission.
pub type SkillFile {
  /// Preserve the original URI, digest and size for independent verification.
  SkillFile(uri: String, digest: String, size: Int)
}

/// A reviewed input and the exact prompt message that produced it.
pub type PromptInput {
  /// Keep provenance alongside the input through history transformations.
  PromptInput(origin: Origin, message: PromptMessage, part: UserPart)
}

/// Request one registered resource, prompt or skill. The router requires
/// negotiated support and attaches discovery metadata on modern connections.
///
/// ### Request a checked observation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_read.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp_content.{
///   type ContentRequest, type ContentServer, type Read, start_content,
/// }
/// import dream_errors.{type Error}
///
/// pub fn read_peer(
///   server: ContentServer,
///   id: RpcId,
///   request: Read,
/// ) -> Result(ContentRequest, Error(AgentError)) {
///   start_content(server, id, request)
/// }
/// ```
pub fn start_content(
  server: ContentServer,
  id: RpcId,
  request: Read,
) -> Result(ContentRequest, Error(AgentError)) {
  let origin =
    Origin(
      get_server_name(server.session),
      server.session,
      server.audience,
      id,
      request,
    )
  use Nil <- try(server.authorize(origin, request))
  use protocol <- try(load_protocol(server.session))
  let pending = start_content_read(server.session, build_read(id, request))
  let modern = case protocol {
    Legacy(..) -> False
    _ -> True
  }
  Ok(ContentRequest(
    pending.watch,
    map_selector(pending.replies, parse_content(_, origin, server, modern)),
  ))
}

/// Review each message for the current recipient. The application chooses
/// how to represent quoted roles, media and links in its own input types.
///
/// ### Review original prompt messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_prompt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp_content.{
///   type ContentReply, type Origin, type PromptInput, type PromptMessage,
///   load_prompt_parts,
/// }
/// import dream_agent/message.{type UserPart}
/// import dream_errors.{type Error}
///
/// pub fn review_prompt(
///   reply: ContentReply,
///   check: fn(Origin, PromptMessage) -> Result(UserPart, Error(AgentError)),
/// ) -> Result(List(PromptInput), Error(AgentError)) {
///   load_prompt_parts(reply, release: check)
/// }
/// ```
pub fn load_prompt_parts(
  reply: ContentReply,
  release release: fn(Origin, PromptMessage) ->
    Result(UserPart, Error(AgentError)),
) -> Result(List(PromptInput), Error(AgentError)) {
  case reply.content {
    PromptMessages(messages) ->
      try_map(messages, load_prompt_part(_, reply.origin, release))
    _ -> Error(content_error([], reply.origin))
  }
}

fn load_prompt_part(
  message: PromptMessage,
  origin: Origin,
  release: fn(Origin, PromptMessage) -> Result(UserPart, Error(AgentError)),
) -> Result(PromptInput, Error(AgentError)) {
  use part <- try(release(origin, message))
  Ok(PromptInput(origin, message, part))
}

fn build_read(id: RpcId, request: Read) -> Call {
  case request {
    ReadResource(uri) -> build_uri_read(id, "resources/read", uri)
    GetSkill(uri) -> build_uri_read(id, "skills/get", uri)
    GetPrompt(name, arguments) ->
      Call(
        id,
        "prompts/get",
        Some(
          from_list([
            #("name", json_string(name)),
            #("arguments", json_dict(arguments, identity, json_string)),
          ]),
        ),
      )
  }
}

fn build_uri_read(id: RpcId, method: String, uri: String) -> Call {
  Call(id, method, Some(from_list([#("uri", json_string(uri))])))
}

fn parse_content(
  answer: Answer,
  origin: Origin,
  server: ContentServer,
  modern: Bool,
) -> Result(ContentReply, Error(AgentError)) {
  use fields <- try(answer)
  use Nil <- try(server.authorize(origin, origin.request))
  let document = properties(map(to_list(fields), build_property))
  use content <- try(
    run(document, build_reply(origin.request, modern))
    |> map_error(content_error(_, origin)),
  )
  use Nil <- try(authorize_content(content, server, origin))
  Ok(ContentReply(origin, content, fields))
}

fn build_property(pair: #(String, Dynamic)) -> #(Dynamic, Dynamic) {
  #(dynamic_string(pair.0), pair.1)
}

fn content_error(
  errors: List(DecodeError),
  origin: Origin,
) -> Error(AgentError) {
  create_error(McpFailed(origin.server, InvalidPacket(errors)))
}

fn authorize_content(
  content: Content,
  server: ContentServer,
  origin: Origin,
) -> Result(Nil, Error(AgentError)) {
  case content {
    ResourceContents(parts) ->
      try_each(parts, authorize_resource(_, server, origin))
    PromptMessages(messages) ->
      try_each(messages, authorize_message(_, server, origin))
    SkillOffered(_) | InputRequested -> Ok(Nil)
  }
}

fn authorize_resource(
  part: ResourcePart,
  server: ContentServer,
  origin: Origin,
) -> Result(Nil, Error(AgentError)) {
  server.authorize(origin, ReadResource(part.uri))
}

fn authorize_message(
  message: PromptMessage,
  server: ContentServer,
  origin: Origin,
) -> Result(Nil, Error(AgentError)) {
  case message.part {
    Embedded(resource) -> authorize_resource(resource, server, origin)
    Link(uri, _) -> server.authorize(origin, ReadResource(uri))
    _ -> Ok(Nil)
  }
}

fn build_reply(request: Read, modern: Bool) -> Decoder(Content) {
  case modern {
    False -> build_complete(request)
    True -> {
      use kind <- field("resultType", string)
      build_modern_reply(kind, request)
    }
  }
}

fn build_modern_reply(kind: String, request: Read) -> Decoder(Content) {
  case kind {
    "complete" -> build_modern_content(request)
    "input_required" -> build_input_request()
    _ -> failure(InputRequested, expected: "MCP result type")
  }
}

fn build_input_request() -> Decoder(Content) {
  use inputs <- optional_field(
    "inputRequests",
    None,
    decode_map(dict(string, dynamic), Some),
  )
  use state <- optional_field("requestState", None, decode_map(string, Some))
  case inputs, state {
    None, None ->
      failure(InputRequested, expected: "input requests or request state")
    _, _ -> success(InputRequested)
  }
}

fn build_modern_content(request: Read) -> Decoder(Content) {
  case request {
    GetPrompt(..) -> build_complete(request)
    _ -> {
      use _ttl <- field(
        "ttlMs",
        one_of(decode_map(int, dynamic.int), or: [
          decode_map(float, dynamic.float),
        ]),
      )
      use _scope <- field("cacheScope", then(string, require_scope))
      build_complete(request)
    }
  }
}

fn require_scope(value: String) -> Decoder(Nil) {
  case value {
    "public" | "private" -> success(Nil)
    _ -> failure(Nil, expected: "cache scope")
  }
}

fn build_complete(request: Read) -> Decoder(Content) {
  case request {
    ReadResource(_) ->
      field(
        "contents",
        decode_map(list(build_resource()), ResourceContents),
        success,
      )
    GetPrompt(..) ->
      field(
        "messages",
        decode_map(list(build_message()), PromptMessages),
        success,
      )
    GetSkill(uri) ->
      field("skill", decode_map(build_skill(uri), SkillOffered), success)
  }
}

fn build_resource() -> Decoder(ResourcePart) {
  use uri <- field("uri", string)
  use mime <- optional_field("mimeType", None, decode_map(string, Some))
  use body <- then(build_body())
  success(ResourcePart(uri, mime, body))
}

fn build_body() -> Decoder(ResourceBody) {
  use fields <- then(dict(string, dynamic))
  build_resource_body(fields)
}

fn build_resource_body(fields: Dict(String, Dynamic)) -> Decoder(ResourceBody) {
  case has_key(fields, "text"), has_key(fields, "blob") {
    True, False -> field("text", decode_map(string, ResourceText), success)
    False, True ->
      field(
        "blob",
        decode_map(then(string, parse_bytes), ResourceBlob),
        success,
      )
    _, _ -> failure(ResourceText(""), expected: "text or blob")
  }
}

fn parse_bytes(text: String) -> Decoder(BitArray) {
  case base64_decode(text) {
    Ok(bytes) -> success(bytes)
    Error(Nil) -> failure(<<>>, expected: "base64 data")
  }
}

fn build_message() -> Decoder(PromptMessage) {
  use role <- field("role", then(string, parse_role))
  use part <- field("content", build_part())
  use fields <- then(dict(string, dynamic))
  success(PromptMessage(role, part, fields))
}

fn parse_role(role: String) -> Decoder(Speaker) {
  case role {
    "user" -> success(User)
    "assistant" -> success(Assistant)
    _ -> failure(User, expected: "prompt role")
  }
}

fn build_part() -> Decoder(PromptPart) {
  use kind <- field("type", string)
  build_typed_part(kind)
}

fn build_typed_part(kind: String) -> Decoder(PromptPart) {
  case kind {
    "text" -> field("text", decode_map(string, Text), success)
    "image" -> build_media(Image)
    "audio" -> build_media(Audio)
    "resource" ->
      field("resource", decode_map(build_resource(), Embedded), success)
    "resource_link" -> build_link()
    _ -> failure(Text(""), expected: "prompt content")
  }
}

fn build_link() -> Decoder(PromptPart) {
  use uri <- field("uri", string)
  use name <- field("name", string)
  success(Link(uri, name))
}

fn build_media(
  wrap: fn(String, BitArray) -> PromptPart,
) -> Decoder(PromptPart) {
  use mime <- field("mimeType", string)
  use data <- field("data", then(string, parse_bytes))
  success(wrap(mime, data))
}

fn build_skill(expected: String) -> Decoder(SkillOffer) {
  use uri <- field("uri", string)
  use fields <- field("frontmatter", build_frontmatter())
  use files <- field("resources", build_manifest())
  let offer = SkillOffer(uri, fields, files)
  case uri == expected {
    True -> success(offer)
    False -> failure(offer, expected: "requested skill URI")
  }
}

fn build_frontmatter() -> Decoder(Dict(String, Dynamic)) {
  use _name <- field("name", string)
  use _description <- field("description", string)
  dict(string, dynamic)
}

fn build_manifest() -> Decoder(Manifest) {
  one_of(decode_map(list(build_file()), DeclaredFiles), or: [
    then(string, parse_dynamic),
  ])
}

fn parse_dynamic(value: String) -> Decoder(Manifest) {
  case value {
    "dynamic" -> success(DynamicFiles)
    _ -> failure(DynamicFiles, expected: "skill files or dynamic manifest")
  }
}

fn build_file() -> Decoder(SkillFile) {
  use uri <- field("uri", string)
  use digest <- field("digest", string)
  use size <- field("size", int)
  success(SkillFile(uri, digest, size))
}
