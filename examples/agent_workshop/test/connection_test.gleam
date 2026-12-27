import connection.{Offline, Setting, load_backend}
import dream_agent/goal.{PartiallyAchieved}
import dream_config/loader.{NotSet}
import dream_http_client/client.{
  Header, HttpResponse, get_auto_redirect, get_body, get_connect_timeout,
  get_headers, get_host, get_method, get_path, get_timeout, post,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/function.{identity}
import gleam/json.{string, to_string}
import gleam/list.{all, contains}
import gleam/option.{Some}
import gleam/result.{map_error}
import gleam/string as strings
import handbook.{Team, answer}
import inbox.{run_ticket}
import order_desk.{run_lookup}
import refund.{EmailFailed, reconcile}
import trip.{run_trip}
import workshop.{get_message}

pub fn tests() -> TestSuite {
  describe("connection", [
    it("runs all five applications through Responses", fn() {
      // Arrange
      let provider = "openai"
      // Act
      let actual = exercise(provider)
      // Assert
      actual
      |> should
      |> be_equal(expected())
      |> or_fail_with("Check the Responses exchange")
    }),
    it("runs all five applications through Messages", fn() {
      // Arrange
      let provider = "anthropic"
      // Act
      let actual = exercise(provider)
      // Assert
      actual
      |> should
      |> be_equal(expected())
      |> or_fail_with("Check the Messages exchange")
    }),
    it("refuses a tool proposal for another order", fn() {
      // Arrange
      let backend = fixture("openai", respond)
      // Act
      let actual = run_lookup(backend, "R2") |> map_error(get_message)
      // Assert
      actual
      |> should
      |> be_equal(Error("Proposed order differs from the requested order."))
      |> or_fail_with("Check the order before lookup")
    }),
    it("never substitutes a mock answer or prints a provider error body", fn() {
      // Arrange
      let backend =
        fixture("anthropic", fn(_) {
          Ok(HttpResponse(401, [], from_string("private")))
        })
      // Act
      let actual =
        run_trip(backend, "Lisbon", ["rain"]) |> map_error(get_message)
      // Assert
      actual
      |> should
      |> be_equal(Error("Provider returned HTTP 401."))
      |> or_fail_with("Report status only")
    }),
    it("rejects an unfinished response", fn() {
      // Arrange
      let backend = fixture("openai", fn(_) { Ok(HttpResponse(200, [], <<>>)) })
      // Act
      let actual =
        run_trip(backend, "Lisbon", ["rain"]) |> map_error(get_message)
      // Assert
      actual
      |> should
      |> be_equal(Error(
        "Could not encode the request or decode the provider stream.",
      ))
      |> or_fail_with("Reject incomplete streams")
    }),
    it("requires only the provider for mock runs", fn() {
      // Arrange
      let read = fn(name) {
        case name {
          "DREAM_AGENT_PROVIDER" -> Ok("mock")
          _ -> Error(NotSet(name))
        }
      }
      // Act
      let actual = load_backend(read, respond)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Offline))
      |> or_fail_with("Mock needs no key")
    }),
    it("rejects missing or invalid settings before dispatch", fn() {
      // Arrange
      let invalid = [
        #("DREAM_AGENT_PROVIDER", "other"),
        #("DREAM_AGENT_MODEL", ""),
        #("DREAM_AGENT_EFFORT", ""),
        #("DREAM_AGENT_MAX_OUTPUT_TOKENS", "0"),
        #("DREAM_AGENT_CONNECT_TIMEOUT_MS", "-1"),
        #("DREAM_AGENT_REQUEST_TIMEOUT_MS", "later"),
        #("OPENAI_API_KEY", "fake\nheader"),
      ]
      // Act
      let actual = list.map(invalid, check_setting)
      // Assert
      actual
      |> should
      |> be_equal(list.map(invalid, fn(pair) { Error(Setting(pair.0)) }))
      |> or_fail_with("Each error names only the failing setting")
    }),
  ])
}

fn check_setting(pair) {
  let #(key, value) = pair
  let read = fn(name) {
    case name == key {
      True -> Ok(value)
      False -> setting("openai", name)
    }
  }
  load_backend(read, respond)
}

fn expected() {
  #(
    Ok("delivery — live answer"),
    Ok("live answer"),
    Ok("live answer"),
    Ok("live answer"),
    Ok(PartiallyAchieved),
  )
}

fn exercise(provider) {
  let backend = fixture(provider, respond)
  #(
    run_ticket(backend, "My parcel") |> map_error(get_message),
    run_trip(backend, "Lisbon", ["rain"]) |> map_error(get_message),
    run_lookup(backend, "B7") |> map_error(get_message),
    answer(backend, Team, "leave") |> map_error(get_message),
    reconcile(backend, EmailFailed)
      |> result.map(fn(report) { report.overall })
      |> map_error(get_message),
  )
}

fn fixture(provider, send) {
  let assert Ok(backend) = load_backend(setting(provider, _), send)
  backend
}

fn setting(provider, name) {
  case provider, name {
    _, "DREAM_AGENT_PROVIDER" -> Ok(provider)
    _, "DREAM_AGENT_MODEL" -> Ok("test-model")
    _, "DREAM_AGENT_EFFORT" -> Ok("medium")
    _, "DREAM_AGENT_MAX_OUTPUT_TOKENS" -> Ok("512")
    _, "DREAM_AGENT_CONNECT_TIMEOUT_MS" -> Ok("123")
    _, "DREAM_AGENT_REQUEST_TIMEOUT_MS" -> Ok("456")
    "openai", "OPENAI_API_KEY" -> Ok("test-openai")
    "anthropic", "ANTHROPIC_API_KEY" -> Ok("test-anthropic")
    _, _ -> Error(NotSet(name))
  }
}

fn respond(request) {
  let assert Ok(body) = bit_array.to_string(get_body(request))
  case valid_request(request, body) {
    True -> Ok(HttpResponse(200, [], from_string(stream(request, body))))
    False -> Ok(HttpResponse(400, [], <<>>))
  }
}

fn valid_request(request, body) {
  all(
    [
      valid_endpoint(request, body),
      get_method(request) == post,
      get_timeout(request) == Some(456),
      get_connect_timeout(request) == Some(123),
      get_auto_redirect(request) == Some(False),
      strings.contains(body, "\"model\":\"test-model\""),
      strings.contains(body, "\"stream\":true"),
      !strings.contains(body, "test-openai"),
      !strings.contains(body, "test-anthropic"),
    ],
    identity,
  )
}

fn valid_endpoint(request, body) {
  case get_host(request), get_path(request) {
    "api.openai.com", "/v1/responses" ->
      contains(
        get_headers(request),
        Header("authorization", "Bearer test-openai"),
      )
      && strings.contains(body, "\"max_output_tokens\":512")
    "api.anthropic.com", "/v1/messages" ->
      contains(get_headers(request), Header("x-api-key", "test-anthropic"))
      && contains(
        get_headers(request),
        Header("anthropic-version", "2023-06-01"),
      )
      && strings.contains(body, "\"max_tokens\":512")
    _, _ -> False
  }
}

fn stream(request, body) {
  let #(tool, content) = reply(body)
  let data = to_string(string(content))
  case get_host(request) {
    "api.openai.com" -> responses(tool, data)
    _ -> messages(tool, data)
  }
}

fn reply(body) {
  case
    strings.contains(body, "amount_cents"),
    strings.contains(body, "\"queue\""),
    strings.contains(body, "order_status"),
    strings.contains(body, "In transit")
  {
    True, _, _, _ -> #(False, "{\"order_id\":\"B7\",\"amount_cents\":500}")
    _, True, _, _ -> #(False, "{\"queue\":\"delivery\"}")
    _, _, True, False -> #(True, "{\"order_id\":\"B7\"}")
    _, _, _, _ -> #(False, "live answer")
  }
}

fn responses(tool, data) {
  let #(start, finish) = case tool {
    True -> #(
      "{\"id\":\"f\",\"type\":\"function_call\",\"name\":\"order_status\",\"call_id\":\"c\",\"arguments\":\"\",\"status\":\"in_progress\"}",
      "{\"id\":\"f\",\"type\":\"function_call\",\"name\":\"order_status\",\"call_id\":\"c\",\"arguments\":"
        <> data
        <> ",\"status\":\"completed\"}",
    )
    False -> #(
      "{\"id\":\"m\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[],\"status\":\"in_progress\"}",
      "{\"id\":\"m\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":"
        <> data
        <> "}],\"status\":\"completed\"}",
    )
  }
  "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n"
  <> "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":"
  <> start
  <> "}\n\n"
  <> "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":"
  <> finish
  <> "}\n\n"
  <> "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":["
  <> finish
  <> "],\"usage\":{\"input_tokens\":7,\"output_tokens\":4}}}\n\n"
}

fn messages(tool, data) {
  let #(start, delta, reason) = case tool {
    True -> #(
      "{\"type\":\"tool_use\",\"id\":\"c\",\"name\":\"order_status\",\"input\":{}}",
      "{\"type\":\"input_json_delta\",\"partial_json\":" <> data <> "}",
      "tool_use",
    )
    False -> #(
      "{\"type\":\"text\",\"text\":\"\"}",
      "{\"type\":\"text_delta\",\"text\":" <> data <> "}",
      "end_turn",
    )
  }
  "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"response\",\"role\":\"assistant\",\"content\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":1}}}\n\n"
  <> "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":"
  <> start
  <> "}\n\n"
  <> "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":"
  <> delta
  <> "}\n\n"
  <> "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
  <> "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\""
  <> reason
  <> "\"},\"usage\":{\"output_tokens\":12}}\n\n"
  <> "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
}
