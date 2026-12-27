//// Select an explicit transport once per command. Credentials stay in the
//// request closure, separate from agent definitions and model history.

import dream_agent/anthropic.{create_anthropic_model}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{Stateless, create_openai_model, create_request}
import dream_agent/provider.{
  type Effort, type Model, type ModelResponse, EndOfTurn, HighEffort, LowEffort,
  MaximumEffort, MediumEffort, ModelRequest, NoCache, ServerContext,
  ToolUseRequested,
}
import dream_agent/turn.{type ModelWork}
import dream_config/loader.{type ConfigError}
import dream_http_client/client.{
  type ClientRequest, type HttpResponse, type SendError, Header, RequestError,
  ResponseError, body, headers, host, method, new, path, post, set_auto_redirect,
  set_connect_timeout, timeout,
}
import gleam/erlang/process.{new_subject}
import gleam/int.{parse, to_string}
import gleam/io.{println_error}
import gleam/option.{None}
import gleam/result.{map_error, try}
import gleam/string.{contains, trim}

/// The selected execution path. A live failure never invokes a fixture.
pub type Backend {
  /// Use the example's local answer.
  Offline
  /// Send the plan to the selected provider.
  Live(model: Model, respond: fn(ModelWork) -> Result(ModelResponse, Failure))
}

/// Only safe classifications reach the command line.
pub type Failure {
  /// A setting was absent or invalid. Keep its name only.
  Setting(name: String)
  /// No HTTP response was available.
  Unavailable
  /// Preserve the HTTP status without provider headers or response data.
  Status(code: Int)
  /// Keep the adapter's typed error private.
  Protocol(cause: ProviderFailure)
  /// No complete, usable answer was returned.
  Interrupted
}

type Service {
  OpenAI
  Anthropic
}

type Settings {
  Settings(
    service: Service,
    request: ClientRequest,
    tokens: Int,
    effort: Effort,
  )
}

/// Read only the selected provider's key. Inject a fake transport for tests.
///
/// ```gleam
/// import connection
/// import dream_config/loader
/// import dream_http_client/client
///
/// pub fn example() {
///   connection.load_backend(loader.get_required, client.send)
/// }
/// ```
pub fn load_backend(
  read: fn(String) -> Result(String, ConfigError),
  send: fn(ClientRequest) -> Result(HttpResponse, SendError),
) -> Result(Backend, Failure) {
  use name <- try(require_value(read, "DREAM_AGENT_PROVIDER"))
  select_backend(name, read, send)
}

/// Format an error without revealing request data or provider responses.
///
/// ```gleam
/// import connection
///
/// pub fn example() {
///   connection.format_failure(connection.Status(401))
/// }
/// ```
pub fn format_failure(reason: Failure) -> String {
  case reason {
    Setting(name) -> "Check " <> name <> "."
    Status(code) -> "Provider returned HTTP " <> to_string(code) <> "."
    Unavailable -> "Provider connection failed. Check network and timeouts."
    Protocol(_) -> "Could not encode the request or decode the provider stream."
    Interrupted -> "The model did not complete the requested step."
  }
}

fn select_backend(name, read, send) {
  case name {
    "mock" -> Ok(Offline)
    "openai" -> create_live(OpenAI, read, send)
    "anthropic" -> create_live(Anthropic, read, send)
    _ -> Error(Setting("DREAM_AGENT_PROVIDER"))
  }
}

fn require_value(read, name) {
  use value <- try(read(name) |> map_error(fn(_) { Setting(name) }))
  case trim(value) {
    "" -> Error(Setting(name))
    _ -> Ok(trim(value))
  }
}

fn require_positive(read, name) {
  use value <- try(require_value(read, name))
  parse_positive(value, name)
}

fn parse_positive(value, name) {
  case parse(value) {
    Ok(n) if n > 0 -> Ok(n)
    Ok(_) | Error(Nil) -> Error(Setting(name))
  }
}

fn get_effort(value) {
  case value {
    "low" -> Ok(LowEffort)
    "medium" -> Ok(MediumEffort)
    "high" -> Ok(HighEffort)
    "max" -> Ok(MaximumEffort)
    _ -> Error(Setting("DREAM_AGENT_EFFORT"))
  }
}

fn create_live(service, read, send) {
  use id <- try(require_value(read, "DREAM_AGENT_MODEL"))
  use effort <- try(require_value(read, "DREAM_AGENT_EFFORT"))
  use selected <- try(get_effort(effort))
  use tokens <- try(require_positive(read, "DREAM_AGENT_MAX_OUTPUT_TOKENS"))
  use connect <- try(require_positive(read, "DREAM_AGENT_CONNECT_TIMEOUT_MS"))
  use wait <- try(require_positive(read, "DREAM_AGENT_REQUEST_TIMEOUT_MS"))
  let base =
    new()
    |> method(post)
    |> set_auto_redirect(False)
    |> set_connect_timeout(connect)
    |> timeout(wait)
  use #(model, request) <- try(bind_provider(service, id, base, read))
  let config = Settings(service, request, tokens, selected)
  Ok(Live(model, run_request(_, config, send)))
}

fn require_key(read, name) {
  use key <- try(require_value(read, name))
  case contains(key, "\r"), contains(key, "\n") {
    False, False -> Ok(key)
    _, _ -> Error(Setting(name))
  }
}

fn bind_provider(service, id, base, read) {
  let common = [
    Header("content-type", "application/json"),
    Header("accept", "text/event-stream"),
  ]
  case service {
    OpenAI -> {
      use key <- try(require_key(read, "OPENAI_API_KEY"))
      let request =
        base
        |> host("api.openai.com")
        |> path("/v1/responses")
        |> headers([Header("authorization", "Bearer " <> key), ..common])
      Ok(#(create_openai_model(id), request))
    }
    Anthropic -> {
      use key <- try(require_key(read, "ANTHROPIC_API_KEY"))
      let request =
        base
        |> host("api.anthropic.com")
        |> path("/v1/messages")
        |> headers([
          Header("x-api-key", key),
          Header("anthropic-version", "2023-06-01"),
          ..common
        ])
      Ok(#(create_anthropic_model(id), request))
    }
  }
}

fn run_request(work: ModelWork, config: Settings, send) {
  let input =
    ModelRequest(
      "workshop",
      work.model,
      work.instructions,
      work.tools,
      work.messages,
      work.output,
      config.effort,
      config.tokens,
      NoCache,
      ServerContext(False, False),
      None,
      "",
    )
  use payload <- try(serialize(config.service, input) |> map_error(Protocol))
  use bytes <- try(read_body(send(body(config.request, payload))))
  use response <- try(decode(config.service, bytes) |> map_error(Protocol))
  let usage = response.usage
  println_error(
    "Reported tokens — input "
    <> to_string(usage.input_tokens)
    <> ", output "
    <> to_string(usage.output_tokens)
    <> ", cache read "
    <> to_string(usage.cache_read_tokens)
    <> ", cache write "
    <> to_string(usage.cache_write_tokens),
  )
  case response.stop {
    EndOfTurn | ToolUseRequested -> Ok(response)
    _ -> Error(Interrupted)
  }
}

fn read_body(result: Result(HttpResponse, SendError)) {
  case result {
    Ok(response) if response.status == 200 -> Ok(response.body)
    Ok(response) | Error(ResponseError(response)) ->
      Error(Status(response.status))
    Error(RequestError(_)) -> Error(Unavailable)
  }
}

fn serialize(service, input) {
  case service {
    OpenAI -> openai.serialize_request(create_request(input, Stateless))
    Anthropic -> anthropic.serialize_request(input)
  }
}

// The CLI only prints checked answers. Partial events stay private to this VM.
fn decode(service, bytes) {
  let events = new_subject()
  case service {
    OpenAI -> {
      use stream <- try(
        openai.create_response_stream(events:)
        |> openai.apply_response_chunk(bytes),
      )
      openai.get_response(stream)
    }
    Anthropic -> {
      use stream <- try(
        anthropic.create_response_stream(events:)
        |> anthropic.apply_response_chunk(bytes),
      )
      anthropic.get_response(stream)
    }
  }
}
