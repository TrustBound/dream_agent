//// Drive a synthetic browser return through the isolated storage harness.
//// No real credentials or network requests are involved.

import dream_agent/error.{AgentError}
import dream_agent/failure.{AuthorizationBindingChanged, BrowserStateChanged}
import dream_agent/oauth.{
  type Binding, type StoredState, AuthorizationCode, Binding, BrowserSessionId,
  BrowserState, ClientId, Issuer, Metadata, Resource, SignInAdapter, SignInId,
  StoredState,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Invalid}
import dream_uuid.{from_string, to_string}
import gleam/io.{println}
import gleam/option.{None}
import gleam/result.{try}
import snippets/browser_state.{check_browser}
import snippets/oauth_binding.{check_discovery}
import snippets/oauth_return.{finish_sign_in}

pub fn main() -> Nil {
  let assert Ok(id) = from_string(exchange("sign-in"))
  let resource = Resource("https://tools.test/item")
  let issuer = Issuer("https://auth.test")
  let binding =
    Binding(
      SignInId(id),
      "catalog",
      "red",
      "lee",
      resource,
      issuer,
      ClientId("client"),
      "https://app.test/return",
      "https://auth.test/token",
    )
  let metadata =
    Metadata(resource, [issuer], issuer, binding.token_endpoint, True)
  let assert Ok(pending) = check_discovery(binding, metadata)
  let assert Ok(browser) = from_string(exchange("browser"))
  let stored =
    StoredState(binding, BrowserSessionId(browser), BrowserState("test+state"))
  let adapter =
    SignInAdapter(
      fn(current, state) { consume(stored, current, state) },
      send_code,
    )
  let invalid =
    "iss=https%3A%2F%2Fauth.test&code=test%2Bcode&state=test%2Bother"
  let assert Error(Invalid(
    _,
    AgentError(_, _, McpFailed(_, BrowserStateChanged)),
  )) = finish_sign_in(pending, adapter, binding, invalid)
  let query = "iss=https%3A%2F%2Fauth.test&code=test%2Bcode&state=test%2Bstate"
  case finish_sign_in(pending, adapter, binding, query) {
    Ok(receipt) -> println(receipt)
    Error(problem) -> {
      let assert True = problem == refusal()
      println("withheld")
    }
  }
}

fn consume(stored: StoredState, binding: Binding, state) {
  let assert Ok(browser) = from_string(exchange("session"))
  use _ <- try(check_browser(stored, binding, BrowserSessionId(browser), state))
  let SignInId(id) = binding.sign_in
  let outcome =
    exchange(
      "consume "
      <> to_string(id)
      <> " "
      <> binding.organization
      <> " "
      <> binding.account,
    )
  get_consumption(outcome, binding.sign_in)
}

fn get_consumption(outcome, reference) {
  case outcome {
    "committed" -> Ok(reference)
    "replay" -> Error(refusal())
    _ -> panic as "Unexpected state outcome"
  }
}

fn send_code(binding: Binding, proof, code) {
  let assert True = binding.sign_in == proof
  let assert AuthorizationCode("test+code") = code
  let assert "stored" = exchange("exchange " <> binding.token_endpoint)
  Ok("signed in")
}

fn refusal() {
  Invalid(
    "Sign-in unavailable",
    AgentError(None, None, McpFailed("catalog", AuthorizationBindingChanged)),
  )
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
