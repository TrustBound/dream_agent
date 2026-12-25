//// Drive a synthetic browser return through the isolated storage harness.
//// No real credentials or network requests are involved.

import dream_agent/error.{AgentError}
import dream_agent/failure.{AuthorizationBindingChanged, BrowserStateChanged}
import dream_agent/oauth.{
  type Binding, type StoredState, Binding, BrowserSessionId, BrowserState,
  ClientId, CodeVerifier, CredentialBinding, CredentialId, Issuer, Metadata,
  Resource, SignInAdapter, SignInId, StoredState, StoredVerifier, TokenRequest,
  TokenResponse,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Invalid}
import dream_uuid.{from_string, namespace_url, to_string}
import gleam/io.{println}
import gleam/option.{None, Some}
import gleam/result.{try}
import gleam/set.{from_list as scope_set}
import snippets/browser_state.{check_browser}
import snippets/oauth_authorization.{authorization_fields}
import snippets/oauth_binding.{check_discovery}
import snippets/oauth_grant.{check_grant}
import snippets/oauth_return.{finish_sign_in}
import snippets/oauth_token_request.{prepare_exchange}
import snippets/oauth_token_response.{decode_grant}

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
  let verifier =
    CodeVerifier("synthetic-verifier-for-a-private-browser-return_12345")
  let assert Ok(fields) = authorization_fields(pending, stored.secret, verifier)
  let assert True =
    fields
    == [
      #("response_type", "code"),
      #("client_id", "client"),
      #("redirect_uri", "https://app.test/return"),
      #("resource", "https://tools.test/item"),
      #("state", "test+state"),
      #("code_challenge", "3M8E-r_E-Nny9XM2gqSF31Zflx57EHNgI9sR9lubL1I"),
      #("code_challenge_method", "S256"),
    ]
  let adapter =
    SignInAdapter(
      fn(current, state) { consume(stored, current, state, verifier) },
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

fn consume(stored: StoredState, binding: Binding, state, verifier) {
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
  let CodeVerifier(secret) = verifier
  get_consumption(outcome, stored.binding, secret)
}

fn get_consumption(outcome, original, secret) {
  case outcome {
    "committed" -> Ok(StoredVerifier(original, secret))
    "replay" -> Error(refusal())
    _ -> panic as "Unexpected state outcome"
  }
}

fn send_code(binding: Binding, proof, code) {
  let assert Ok(TokenRequest(endpoint, body)) =
    prepare_exchange(binding, proof, code)
  let assert True =
    body
    == "grant_type=authorization_code&client_id=client&redirect_uri=https%3A%2F%2Fapp.test%2Freturn&resource=https%3A%2F%2Ftools.test%2Fitem&code=test%2Bcode&code_verifier=synthetic-verifier-for-a-private-browser-return_12345"
  let response = exchange("exchange " <> endpoint)
  let assert Ok(token) = decode_grant(response, binding.server)
  let assert TokenResponse(
    "synthetic",
    "Bearer",
    None,
    Some("write read"),
    None,
  ) = token
  let grant =
    CredentialBinding(
      CredentialId(namespace_url),
      "red",
      "lee",
      Resource("https://tools.test/item"),
      Issuer("https://auth.test"),
      ClientId("client"),
      scope_set(["read", "write"]),
    )
  let assert Ok(Nil) = check_grant(grant, binding, token)
  let assert "stored" = exchange("store grant")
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
