//// Construct AWS Signature Version 4 for a Bedrock JSON POST.
//// Header order follows the canonical lowercase sort order.

import dream_agent/failure.{
  type ProviderFailure, CredentialsRejected, InvalidBedrockHost, InvalidModelId,
  InvalidRequest, InvalidSigningRegion, PartialByte,
}
import gleam/bit_array.{bit_size, from_string}
import gleam/list.{all, map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{
  contains, join, lowercase, replace, to_graphemes, to_utf_codepoints,
  utf_codepoint_to_int,
}
import gleam/time/calendar.{to_rfc3339_full_date, utc_offset}
import gleam/time/timestamp.{
  type Timestamp, from_unix_seconds, to_calendar, to_rfc3339,
  to_unix_seconds_and_nanoseconds,
}
import gleam/uri.{Uri, parse, percent_encode}

const algorithm = "AWS4-HMAC-SHA256"

type Headers =
  List(#(String, String))

pub type Target {
  Target(
    host: String,
    region: String,
    path: String,
    canonical_path: String,
    digest: String,
  )
}

type SigningTime {
  SigningTime(day: String, stamp: String)
}

pub fn build_target(
  host: String,
  region: String,
  model: String,
  action: String,
  body: BitArray,
) -> Result(Target, ProviderFailure) {
  use Nil <- try(validate_host(host))
  use Nil <- try(validate_region(region))
  use Nil <- try(validate_model(model))
  use digest <- try(build_digest(body))
  let identifier = percent_encode(model)
  let path = "/model/" <> identifier <> "/" <> action
  let canonical = "/model/" <> percent_encode(identifier) <> "/" <> action
  Ok(Target(lowercase(host), region, path, canonical, digest))
}

pub fn build_headers(
  target: Target,
  access: String,
  secret: String,
  token: Option(String),
  at: Timestamp,
) -> Result(Headers, ProviderFailure) {
  use Nil <- try(validate_identity(access, secret))
  use extra <- try(build_token(token))
  let clock = create_time(at)
  let headers = [
    #("content-type", "application/json"),
    #("host", target.host),
    #("x-amz-content-sha256", target.digest),
    #("x-amz-date", clock.stamp),
    ..extra
  ]
  let names = join(map(headers, get_name), ";")
  let canonical = build_canonical(target, headers, names)
  let scope = clock.day <> "/" <> target.region <> "/bedrock/aws4_request"
  let payload =
    join(
      [
        algorithm,
        clock.stamp,
        scope,
        bytes_to_hex(build_hash(from_string(canonical))),
      ],
      "\n",
    )
  let key = build_key(secret, clock.day, target.region)
  let signature = bytes_to_hex(build_mac(key, payload))
  let authorization =
    algorithm
    <> " Credential="
    <> access
    <> "/"
    <> scope
    <> ", SignedHeaders="
    <> names
    <> ", Signature="
    <> signature
  Ok([#("authorization", authorization), ..headers])
}

fn validate_host(host: String) -> Result(Nil, ProviderFailure) {
  use Nil <- try(validate_authority(host))
  case parse("https://" <> host) {
    Ok(Uri(Some("https"), None, Some(name), _, "", None, None)) if name != "" ->
      Ok(Nil)
    Error(Nil) | Ok(_) -> Error(InvalidRequest(InvalidBedrockHost))
  }
}

fn validate_authority(host: String) -> Result(Nil, ProviderFailure) {
  case is_visible(host) {
    True -> Ok(Nil)
    False -> Error(InvalidRequest(InvalidBedrockHost))
  }
}

fn validate_region(region: String) -> Result(Nil, ProviderFailure) {
  case is_region(region) {
    True -> Ok(Nil)
    False -> Error(InvalidRequest(InvalidSigningRegion))
  }
}

fn is_region(region: String) -> Bool {
  region != "" && all(to_graphemes(region), is_region_character)
}

fn is_region_character(character: String) -> Bool {
  contains("abcdefghijklmnopqrstuvwxyz0123456789-", character)
}

fn validate_model(model: String) -> Result(Nil, ProviderFailure) {
  case model {
    "" | "." | ".." -> Error(InvalidRequest(InvalidModelId))
    _ -> Ok(Nil)
  }
}

fn build_digest(body: BitArray) -> Result(String, ProviderFailure) {
  case bit_size(body) % 8 {
    0 -> Ok(bytes_to_hex(build_hash(body)))
    _ -> Error(InvalidRequest(PartialByte))
  }
}

fn validate_identity(
  access: String,
  secret: String,
) -> Result(Nil, ProviderFailure) {
  case is_visible(access), secret {
    False, _ | _, "" -> Error(CredentialsRejected)
    True, _ -> Ok(Nil)
  }
}

fn build_token(token: Option(String)) -> Result(Headers, ProviderFailure) {
  case token {
    None -> Ok([])
    Some(value) -> build_session_header(value)
  }
}

fn build_session_header(value: String) -> Result(Headers, ProviderFailure) {
  case is_visible(value) {
    True -> Ok([#("x-amz-security-token", value)])
    False -> Error(CredentialsRejected)
  }
}

fn is_visible(value: String) -> Bool {
  value != "" && all(to_utf_codepoints(value), is_header_character)
}

fn is_header_character(character: UtfCodepoint) -> Bool {
  let code = utf_codepoint_to_int(character)
  code > 32 && code < 127
}

fn create_time(at: Timestamp) -> SigningTime {
  let #(seconds, _) = to_unix_seconds_and_nanoseconds(at)
  let #(day, _) = to_calendar(at, utc_offset)
  let date = replace(to_rfc3339_full_date(day), "-", "")
  let stamp =
    from_unix_seconds(seconds)
    |> to_rfc3339(utc_offset)
    |> replace("-", "")
    |> replace(":", "")
  SigningTime(date, stamp)
}

fn get_name(header: #(String, String)) -> String {
  header.0
}

fn header_to_string(header: #(String, String)) -> String {
  header.0 <> ":" <> header.1 <> "\n"
}

fn build_canonical(target: Target, headers: Headers, names: String) -> String {
  let lines = join(map(headers, header_to_string), "")
  join(["POST", target.canonical_path, "", lines, names, target.digest], "\n")
}

fn build_key(secret: String, day: String, region: String) -> BitArray {
  from_string("AWS4" <> secret)
  |> build_mac(day)
  |> build_mac(region)
  |> build_mac("bedrock")
  |> build_mac("aws4_request")
}

@external(erlang, "dream_agent_signing_ffi", "hash")
fn build_hash(data: BitArray) -> BitArray

@external(erlang, "dream_agent_signing_ffi", "mac")
fn build_mac(key: BitArray, data: String) -> BitArray

@external(erlang, "dream_agent_signing_ffi", "hex")
fn bytes_to_hex(bytes: BitArray) -> String
