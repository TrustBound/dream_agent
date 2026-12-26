//// Test only the public adapter boundary with synthetic metadata.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  AuthorizationBindingChanged, AuthorizationExchangeCrashed,
  AuthorizationIssuerChanged, AuthorizationIssuerMissing,
  AuthorizationIssuerUnlisted, AuthorizationRefused,
  AuthorizationResourceChanged, BrowserSessionChanged, BrowserStateChanged,
  ConnectionLost, GrantBindingChanged, GrantScopesChanged,
  InvalidAuthorizationQuery, InvalidAuthorizationResponse, InvalidChallenge,
  InvalidCodeVerifier, InvalidDocument, InvalidIssuerLocation, InvalidPacket,
  InvalidResourceLocation, InvalidTokenResponse, MissingBrowserState,
  RepeatedAuthorizationParameter, RepeatedChallengeParameter, RepeatedMember,
  ResourceDiscoveryCrashed, ServerDiscoveryCrashed, StateConsumptionCrashed,
}
import dream_agent/oauth.{
  type AuthorizationCode, type Binding, type BrowserState, type Issuer,
  type Metadata, type Resource, AuthorizationCode, Binding, BrowserSessionId,
  BrowserState, Callback, Challenge, ClientId, CodeVerifier, CredentialBinding,
  CredentialId, Discovery, Issuer, Metadata, Resource, SignInAdapter, SignInId,
  StoredState, StoredVerifier, TokenChallenge, TokenRequest, TokenResponse,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, nil}
import gleam/dict.{from_list}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{type Option, None, Some}
import gleam/result.{is_ok}
import gleam/set.{from_list as scope_set}
import snippets/browser_state.{check_browser}
import snippets/oauth_authorization.{authorization_fields}
import snippets/oauth_binding.{check_discovery, check_return}
import snippets/oauth_challenges.{read_challenges}
import snippets/oauth_discovery.{discover_sign_in}
import snippets/oauth_grant.{check_grant}
import snippets/oauth_issuer_locations.{issuer_locations}
import snippets/oauth_resource_locations.{resource_locations}
import snippets/oauth_return.{finish_sign_in}
import snippets/oauth_token_request.{prepare_exchange}
import snippets/oauth_token_response.{decode_grant}

type Event {
  ReadResource(Resource)
  ReadServer(Issuer)
  Checked(Binding, BrowserState)
  Sent(Binding, String, AuthorizationCode)
  End
}

type Behavior {
  Normal
  Stale
  Lost
  CrashState
  CrashExchange
}

pub fn tests() -> TestSuite {
  describe("MCP sign-in", [
    it("match the effective scopes regardless of wire order", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse("synthetic", "Bearer", None, Some("Write read"), None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected to match the effective scopes regardless of wire order",
      )
    }),
    it("compare repeated scopes as a set", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse(
          "synthetic",
          "Bearer",
          None,
          Some("read read Write"),
          None,
        )
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected to compare repeated scopes as a set")
    }),
    it(
      "keep the independently resolved grant when the response omits scope",
      fn() {
        // Arrange
        let grant =
          CredentialBinding(
            CredentialId(nil),
            "red",
            "lee",
            Resource("https://tools.test/item"),
            Issuer("https://auth.test"),
            ClientId("client"),
            scope_set(["read", "Write"]),
          )
        let current = binding()
        let response = TokenResponse("synthetic", "Bearer", None, None, None)
        // Act
        let actual = check_grant(grant, current, response)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with(
          "Expected to keep the independently resolved grant when the response omits scope",
        )
      },
    ),
    it("withhold the credential after changed case", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse("synthetic", "Bearer", None, Some("read write"), None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant scopes changed",
          AgentError(None, None, McpFailed("catalog", GrantScopesChanged)),
        )),
      )
      |> or_fail_with("Expected to withhold the credential after changed case")
    }),
    it("withhold the credential after an additional scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse(
          "synthetic",
          "Bearer",
          None,
          Some("Write read admin"),
          None,
        )
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant scopes changed",
          AgentError(None, None, McpFailed("catalog", GrantScopesChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the credential after an additional scope",
      )
    }),
    it("withhold the credential after a missing scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse("synthetic", "Bearer", None, Some("read"), None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant scopes changed",
          AgentError(None, None, McpFailed("catalog", GrantScopesChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the credential after a missing scope",
      )
    }),
    it("withhold the credential after a different scope delimiter", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response =
        TokenResponse("synthetic", "Bearer", None, Some("read+Write"), None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant scopes changed",
          AgentError(None, None, McpFailed("catalog", GrantScopesChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the credential after a different scope delimiter",
      )
    }),
    it("refuse a different organization even with no response scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "blue",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response = TokenResponse("synthetic", "Bearer", None, None, None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant binding changed",
          AgentError(None, None, McpFailed("catalog", GrantBindingChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a different organization even with no response scope",
      )
    }),
    it("refuse a different account even with no response scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "other",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response = TokenResponse("synthetic", "Bearer", None, None, None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant binding changed",
          AgentError(None, None, McpFailed("catalog", GrantBindingChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a different account even with no response scope",
      )
    }),
    it("refuse a different issuer even with no response scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://other.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response = TokenResponse("synthetic", "Bearer", None, None, None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant binding changed",
          AgentError(None, None, McpFailed("catalog", GrantBindingChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a different issuer even with no response scope",
      )
    }),
    it("refuse a different resource even with no response scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/other"),
          Issuer("https://auth.test"),
          ClientId("client"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response = TokenResponse("synthetic", "Bearer", None, None, None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant binding changed",
          AgentError(None, None, McpFailed("catalog", GrantBindingChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a different resource even with no response scope",
      )
    }),
    it("refuse a different client even with no response scope", fn() {
      // Arrange
      let grant =
        CredentialBinding(
          CredentialId(nil),
          "red",
          "lee",
          Resource("https://tools.test/item"),
          Issuer("https://auth.test"),
          ClientId("another"),
          scope_set(["read", "Write"]),
        )
      let current = binding()
      let response = TokenResponse("synthetic", "Bearer", None, None, None)
      // Act
      let actual = check_grant(grant, current, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "OAuth grant binding changed",
          AgentError(None, None, McpFailed("catalog", GrantBindingChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a different client even with no response scope",
      )
    }),

    it(
      "preserve omitted grant fields without supplying a lifetime or scope",
      fn() {
        // Arrange
        let body =
          "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\"}"
        // Act
        let actual = decode_grant(body, "catalog")
        // Assert
        actual
        |> should
        |> be_equal(Ok(TokenResponse("example+/=", "BeArEr", None, None, None)))
        |> or_fail_with(
          "Expected to preserve omitted grant fields without supplying a lifetime or scope",
        )
      },
    ),
    it(
      "keep explicit zero distinct from missing expiry and retain scope spelling",
      fn() {
        // Arrange
        let body =
          "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"scope\": \"read Write\", \"refresh_token\": \"synthetic\", \"expires_in\": 0, \"extension\": {\"unknown\": true}}"
        // Act
        let actual = decode_grant(body, "catalog")
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(TokenResponse(
            "example+/=",
            "BeArEr",
            Some("synthetic"),
            Some("read Write"),
            Some(0),
          )),
        )
        |> or_fail_with(
          "Expected to keep explicit zero distinct from missing expiry and retain scope spelling",
        )
      },
    ),
    it("preserve an extension token type for the trusted adapter", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"DPoP\", \"expires_in\": 120}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(TokenResponse("example+/=", "DPoP", None, None, Some(120))),
      )
      |> or_fail_with(
        "Expected to preserve an extension token type for the trusted adapter",
      )
    }),
    it("reject mixed success and error without copying the description", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"error\": \"invalid_grant\", \"error_description\": \"secret\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject mixed success and error without copying the description",
      )
    }),
    it("reject even a null error alongside a token", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"error\": null}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with("Expected to reject even a null error alongside a token")
    }),
    it("reject an error response in the success path", fn() {
      // Arrange
      let body = "{\"error\": \"secret\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject an error response in the success path",
      )
    }),
    it("reject a missing access token", fn() {
      // Arrange
      let body = "{\"token_type\": \"Bearer\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with("Expected to reject a missing access token")
    }),
    it("reject a missing token type", fn() {
      // Arrange
      let body = "{\"access_token\": \"secret\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with("Expected to reject a missing token type")
    }),
    it("withhold malformed token JSON", fn() {
      // Arrange
      let body = "{\"access_token\":\"private\""
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          AgentError(None, None, McpFailed("catalog", InvalidDocument)),
        )),
      )
      |> or_fail_with("Expected to withhold malformed token JSON")
    }),
    it("reject an escaped duplicate credential key", fn() {
      // Arrange
      let body =
        "{\"access_token\":\"private\",\"access_\\u0074oken\":\"other\",\"token_type\":\"Bearer\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          AgentError(None, None, McpFailed("catalog", RepeatedMember)),
        )),
      )
      |> or_fail_with("Expected to reject an escaped duplicate credential key")
    }),
    it("reject empty access token without exposing private values", fn() {
      // Arrange
      let body = "{\"access_token\": \"\", \"token_type\": \"BeArEr\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject empty access token without exposing private values",
      )
    }),
    it("reject empty token type without exposing private values", fn() {
      // Arrange
      let body = "{\"access_token\": \"example+/=\", \"token_type\": \"\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject empty token type without exposing private values",
      )
    }),
    it("reject empty scope without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"scope\": \"\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject empty scope without exposing private values",
      )
    }),
    it("reject empty refresh token without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"refresh_token\": \"\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject empty refresh token without exposing private values",
      )
    }),
    it("reject malformed expires in without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"expires_in\": \"private\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject malformed expires in without exposing private values",
      )
    }),
    it("reject malformed refresh token without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"refresh_token\": null}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject malformed refresh token without exposing private values",
      )
    }),
    it("reject malformed access token without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": {\"secret\": true}, \"token_type\": \"BeArEr\"}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject malformed access token without exposing private values",
      )
    }),
    it("reject malformed scope without exposing private values", fn() {
      // Arrange
      let body =
        "{\"access_token\": \"example+/=\", \"token_type\": \"BeArEr\", \"scope\": [\"secret\"]}"
      // Act
      let actual = decode_grant(body, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid OAuth token response",
          AgentError(None, None, McpFailed("catalog", InvalidTokenResponse)),
        )),
      )
      |> or_fail_with(
        "Expected to reject malformed scope without exposing private values",
      )
    }),

    it(
      "match the RFC 7636 Appendix B challenge without exposing the verifier",
      fn() {
        // Arrange
        let resource = Resource("https://tools.test/item")
        let original =
          Binding(
            ..binding(),
            client_id: ClientId("client"),
            redirect_uri: "https://app.test/return",
            resource:,
          )
        let assert Ok(pending) =
          check_discovery(original, Metadata(..metadata(), resource:))
        let verifier =
          CodeVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let state = BrowserState("private")
        // Act
        let actual = authorization_fields(pending, state, verifier)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            #("response_type", "code"),
            #("client_id", "client"),
            #("redirect_uri", "https://app.test/return"),
            #("resource", "https://tools.test/item"),
            #("state", "private"),
            #("code_challenge", "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"),
            #("code_challenge_method", "S256"),
          ]),
        )
        |> or_fail_with(
          "Expected to match the RFC 7636 Appendix B challenge without exposing the verifier",
        )
      },
    ),
    it(
      "preserve raw checked fields and derive the challenge for this verifier",
      fn() {
        // Arrange
        let resource = Resource("https://tools.test/item?q=%2F")
        let original =
          Binding(
            ..binding(),
            client_id: ClientId("app +"),
            redirect_uri: "https://app.test/cb?x=1&y=2",
            resource:,
          )
        let assert Ok(pending) =
          check_discovery(original, Metadata(..metadata(), resource:))
        let verifier =
          CodeVerifier("synthetic-verifier-for-a-private-browser-return_12345")
        let state = BrowserState("a+b%3D")
        // Act
        let actual = authorization_fields(pending, state, verifier)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            #("response_type", "code"),
            #("client_id", "app +"),
            #("redirect_uri", "https://app.test/cb?x=1&y=2"),
            #("resource", "https://tools.test/item?q=%2F"),
            #("state", "a+b%3D"),
            #("code_challenge", "3M8E-r_E-Nny9XM2gqSF31Zflx57EHNgI9sR9lubL1I"),
            #("code_challenge_method", "S256"),
          ]),
        )
        |> or_fail_with(
          "Expected to preserve raw checked fields and derive the challenge for this verifier",
        )
      },
    ),
    it("withhold authorization fields for absent browser state", fn() {
      // Arrange
      let resource = Resource("https://tools.test/item")
      let original =
        Binding(
          ..binding(),
          client_id: ClientId("client"),
          redirect_uri: "https://app.test/return",
          resource:,
        )
      let assert Ok(pending) =
        check_discovery(original, Metadata(..metadata(), resource:))
      let verifier = CodeVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
      let state = BrowserState("")
      // Act
      let actual = authorization_fields(pending, state, verifier)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing authorization state",
          AgentError(None, None, McpFailed("catalog", MissingBrowserState)),
        )),
      )
      |> or_fail_with(
        "Expected to withhold authorization fields for absent browser state",
      )
    }),

    it("reject a short verifier at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      let reason =
        Invalid(
          "Invalid PKCE verifier",
          AgentError(None, None, McpFailed("catalog", InvalidCodeVerifier)),
        )
      #(fields, request)
      |> should
      |> be_equal(#(Error(reason), Error(reason)))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("accept the shortest valid verifier at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret = "AaZz09-._~BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      #(is_ok(fields), is_ok(request))
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("accept the longest valid verifier at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret =
        "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      #(is_ok(fields), is_ok(request))
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("reject an oversized verifier at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret =
        "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      let reason =
        Invalid(
          "Invalid PKCE verifier",
          AgentError(None, None, McpFailed("catalog", InvalidCodeVerifier)),
        )
      #(fields, request)
      |> should
      |> be_equal(#(Error(reason), Error(reason)))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("reject a non-ASCII verifier at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxé"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      let reason =
        Invalid(
          "Invalid PKCE verifier",
          AgentError(None, None, McpFailed("catalog", InvalidCodeVerifier)),
        )
      #(fields, request)
      |> should
      |> be_equal(#(Error(reason), Error(reason)))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("reject a verifier with a trailing space at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      let reason =
        Invalid(
          "Invalid PKCE verifier",
          AgentError(None, None, McpFailed("catalog", InvalidCodeVerifier)),
        )
      #(fields, request)
      |> should
      |> be_equal(#(Error(reason), Error(reason)))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("reject a reserved character at both steps", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) = check_discovery(original, metadata())
      let secret = "0000000000000000000000000000000000000000000:"
      let proof = StoredVerifier(original, secret)
      let state = BrowserState("private")
      let code = AuthorizationCode("approved")
      // Act
      let fields = authorization_fields(pending, state, CodeVerifier(secret))
      let request = prepare_exchange(original, proof, code)
      // Assert
      let reason =
        Invalid(
          "Invalid PKCE verifier",
          AgentError(None, None, McpFailed("catalog", InvalidCodeVerifier)),
        )
      #(fields, request)
      |> should
      |> be_equal(#(Error(reason), Error(reason)))
      |> or_fail_with(
        "Expected matching verifier checks before redirect and exchange",
      )
    }),

    it("bind the public client and verifier to one token endpoint", fn() {
      // Arrange
      let original =
        Binding(
          ..binding(),
          client_id: ClientId("client"),
          redirect_uri: "https://app.test/return",
          resource: Resource("https://tools.test/item"),
        )
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = original
      let code = AuthorizationCode("a+b")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(TokenRequest(
          "https://auth.test/token",
          "grant_type=authorization_code&client_id=client&redirect_uri=https%3A%2F%2Fapp.test%2Freturn&resource=https%3A%2F%2Ftools.test%2Fitem&code=a%2Bb&code_verifier=synthetic-verifier-for-a-private-browser-return_12345",
        )),
      )
      |> or_fail_with(
        "Expected to bind the public client and verifier to one token endpoint",
      )
    }),
    it("encode form delimiters and unicode once", fn() {
      // Arrange
      let original =
        Binding(
          ..binding(),
          client_id: ClientId("café +"),
          redirect_uri: "https://app.test/return?a=1&b=2",
          resource: Resource("https://tools.test/a%2Fb?q=a+b"),
        )
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = original
      let code = AuthorizationCode("a +&code_verifier=other%23#λ")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(TokenRequest(
          "https://auth.test/token",
          "grant_type=authorization_code&client_id=caf%C3%A9+%2B&redirect_uri=https%3A%2F%2Fapp.test%2Freturn%3Fa%3D1%26b%3D2&resource=https%3A%2F%2Ftools.test%2Fa%252Fb%3Fq%3Da%2Bb&code=a+%2B%26code_verifier%3Dother%2523%23%CE%BB&code_verifier=synthetic-verifier-for-a-private-browser-return_12345",
        )),
      )
      |> or_fail_with("Expected to encode form delimiters and unicode once")
    }),
    it("preserve a literal percent escape in the decoded code", fn() {
      // Arrange
      let original =
        Binding(
          ..binding(),
          client_id: ClientId("client"),
          redirect_uri: "https://app.test/return",
          resource: Resource("https://tools.test/item"),
        )
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = original
      let code = AuthorizationCode("%2B")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(TokenRequest(
          "https://auth.test/token",
          "grant_type=authorization_code&client_id=client&redirect_uri=https%3A%2F%2Fapp.test%2Freturn&resource=https%3A%2F%2Ftools.test%2Fitem&code=%252B&code_verifier=synthetic-verifier-for-a-private-browser-return_12345",
        )),
      )
      |> or_fail_with(
        "Expected to preserve a literal percent escape in the decoded code",
      )
    }),
    it("withhold the verifier after a changed sign in", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = Binding(..original, sign_in: SignInId(nil))
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed sign in",
      )
    }),
    it("withhold the verifier after a changed account", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = Binding(..original, account: "bob")
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed account",
      )
    }),
    it("withhold the verifier after a changed organization", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = Binding(..original, organization: "other")
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed organization",
      )
    }),
    it("withhold the verifier after a changed resource", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current =
        Binding(..original, resource: Resource("https://tools.test/other"))
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed resource",
      )
    }),
    it("withhold the verifier after a changed client id", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = Binding(..original, client_id: ClientId("foreign"))
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed client id",
      )
    }),
    it("withhold the verifier after a changed issuer", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current = Binding(..original, issuer: Issuer("https://other.test"))
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed issuer",
      )
    }),
    it("withhold the verifier after a changed redirect uri", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current =
        Binding(..original, redirect_uri: "https://app.test/elsewhere")
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed redirect uri",
      )
    }),
    it("withhold the verifier after a changed token endpoint", fn() {
      // Arrange
      let original = binding()
      let proof =
        StoredVerifier(
          original,
          "synthetic-verifier-for-a-private-browser-return_12345",
        )
      let current =
        Binding(..original, token_endpoint: "https://other.test/token")
      let code = AuthorizationCode("private")
      // Act
      let actual = prepare_exchange(current, proof, code)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to withhold the verifier after a changed token endpoint",
      )
    }),

    it("use the advertised location from the chosen scheme", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/tenant"
      // Act
      let actual =
        resource_locations(
          Resource(identifier),
          Some(Challenge(
            "bearer",
            from_list([#("resource_metadata", "https://other.example/r?q=A")]),
          )),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(["https://other.example/r?q=A"]))
      |> or_fail_with(
        "Expected to use the advertised location from the chosen scheme",
      )
    }),
    it("leave an empty advertised value for explicit transport rejection", fn() {
      // Arrange
      let identifier = "https://tools.example:8443"
      // Act
      let actual =
        resource_locations(
          Resource(identifier),
          Some(Challenge("bearer", from_list([#("resource_metadata", "")]))),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok([""]))
      |> or_fail_with(
        "Expected to leave an empty advertised value for explicit transport rejection",
      )
    }),
    it("keep scope separate from a missing location", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/a"
      // Act
      let actual =
        resource_locations(
          Resource(identifier),
          Some(Challenge("bearer", from_list([#("scope", "read")]))),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-protected-resource/a",
          "https://tools.example:8443/.well-known/oauth-protected-resource",
        ]),
      )
      |> or_fail_with("Expected to keep scope separate from a missing location")
    }),
    it("use well known discovery for an encoded challenge", fn() {
      // Arrange
      let identifier = "https://tools.example:8443"
      // Act
      let actual =
        resource_locations(
          Resource(identifier),
          Some(TokenChallenge("other", "private")),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(["https://tools.example:8443/.well-known/oauth-protected-resource"]),
      )
      |> or_fail_with(
        "Expected to use well known discovery for an encoded challenge",
      )
    }),
    it("keep the raw path query and port before the root fallback", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/a%2Fb/tool?x=one&x=two"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-protected-resource/a%2Fb/tool?x=one&x=two",
          "https://tools.example:8443/.well-known/oauth-protected-resource",
        ]),
      )
      |> or_fail_with(
        "Expected to keep the raw path query and port before the root fallback",
      )
    }),
    it("avoid a second copy of the root location", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(["https://tools.example:8443/.well-known/oauth-protected-resource"]),
      )
      |> or_fail_with("Expected to avoid a second copy of the root location")
    }),
    it("preserve a resource query without a path", fn() {
      // Arrange
      let identifier = "https://tools.example:8443?id=xy"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-protected-resource?id=xy",
          "https://tools.example:8443/.well-known/oauth-protected-resource",
        ]),
      )
      |> or_fail_with("Expected to preserve a resource query without a path")
    }),
    it("preserve the literal address of an IPv6 resource", fn() {
      // Arrange
      let identifier = "https://[::1]:8443/"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(["https://[::1]:8443/.well-known/oauth-protected-resource"]),
      )
      |> or_fail_with(
        "Expected to preserve the literal address of an IPv6 resource",
      )
    }),
    it("reject a relative resource path", fn() {
      // Arrange
      let identifier = "/private"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid resource discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidResourceLocation)),
        )),
      )
      |> or_fail_with("Expected to reject a relative resource path")
    }),
    it("reject an empty authority", fn() {
      // Arrange
      let identifier = "https:///abc"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid resource discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidResourceLocation)),
        )),
      )
      |> or_fail_with("Expected to reject an empty authority")
    }),
    it("reject a malformed address", fn() {
      // Arrange
      let identifier = "https://[bad"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid resource discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidResourceLocation)),
        )),
      )
      |> or_fail_with("Expected to reject a malformed address")
    }),
    it("reject a resource fragment", fn() {
      // Arrange
      let identifier = "https://tools.example:8443#secret"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid resource discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidResourceLocation)),
        )),
      )
      |> or_fail_with("Expected to reject a resource fragment")
    }),
    it("reject embedded user credentials", fn() {
      // Arrange
      let identifier = "https://person:private@tools.example"
      // Act
      let actual = resource_locations(Resource(identifier), None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid resource discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidResourceLocation)),
        )),
      )
      |> or_fail_with("Expected to reject embedded user credentials")
    }),
    it("offer OAuth before OpenID at the issuer root", fn() {
      // Arrange
      let identifier = "https://tools.example:8443"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-authorization-server",
          "https://tools.example:8443/.well-known/openid-configuration",
        ]),
      )
      |> or_fail_with(
        "Expected to offer OAuth before OpenID at the issuer root",
      )
    }),
    it("avoid duplicate OpenID discovery for a root slash", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-authorization-server",
          "https://tools.example:8443/.well-known/openid-configuration",
        ]),
      )
      |> or_fail_with(
        "Expected to avoid duplicate OpenID discovery for a root slash",
      )
    }),
    it("preserve tenant paths for both OpenID placements", fn() {
      // Arrange
      let identifier = "https://tools.example:8443/a/b/"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://tools.example:8443/.well-known/oauth-authorization-server/a/b",
          "https://tools.example:8443/.well-known/openid-configuration/a/b",
          "https://tools.example:8443/a/b/.well-known/openid-configuration",
        ]),
      )
      |> or_fail_with(
        "Expected to preserve tenant paths for both OpenID placements",
      )
    }),
    it("retain brackets for an IPv6 issuer without a port", fn() {
      // Arrange
      let identifier = "https://[2001:db8::1]"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          "https://[2001:db8::1]/.well-known/oauth-authorization-server",
          "https://[2001:db8::1]/.well-known/openid-configuration",
        ]),
      )
      |> or_fail_with(
        "Expected to retain brackets for an IPv6 issuer without a port",
      )
    }),
    it("reject an issuer query", fn() {
      // Arrange
      let identifier = "https://tools.example:8443?secret"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid issuer discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidIssuerLocation)),
        )),
      )
      |> or_fail_with("Expected to reject an issuer query")
    }),
    it("reject an issuer fragment", fn() {
      // Arrange
      let identifier = "https://tools.example:8443#secret"
      // Act
      let actual = issuer_locations(Issuer(identifier))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid issuer discovery location",
          AgentError(None, None, McpFailed("catalog", InvalidIssuerLocation)),
        )),
      )
      |> or_fail_with("Expected to reject an issuer fragment")
    }),

    it("keep absent authentication fields distinct from malformed input", fn() {
      // Arrange
      let headers: List(String) = []
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected to keep absent authentication fields distinct from malformed input",
      )
    }),
    it("preserve all schemes and bind each scope to its own location", fn() {
      // Arrange
      let headers: List(String) = [
        "Basic realm=\"users\", Bearer resource_metadata=\"https://Tools.test/a,b\", Scope=\"read Write\"",
        "DPoP resource_metadata=\"https://second.test\", scope=x",
      ]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Challenge("basic", from_list([#("realm", "users")])),
          Challenge(
            "bearer",
            from_list([
              #("resource_metadata", "https://Tools.test/a,b"),
              #("scope", "read Write"),
            ]),
          ),
          Challenge(
            "dpop",
            from_list([
              #("resource_metadata", "https://second.test"),
              #("scope", "x"),
            ]),
          ),
        ]),
      )
      |> or_fail_with(
        "Expected to preserve all schemes and bind each scope to its own location",
      )
    }),
    it(
      "preserve a quoted comma and escaped quote without creating another challenge",
      fn() {
        // Arrange
        let headers: List(String) = [
          "Bearer realm=\"one, \\\"two\\\" and \\\\path \", scope=\"a,b\"",
        ]
        // Act
        let actual = read_challenges(headers, "catalog")
        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            Challenge(
              "bearer",
              from_list([
                #("realm", "one, \"two\" and \\path "),
                #("scope", "a,b"),
              ]),
            ),
          ]),
        )
        |> or_fail_with(
          "Expected to preserve a quoted comma and escaped quote without creating another challenge",
        )
      },
    ),
    it("keep token padding and a bare challenge", fn() {
      // Arrange
      let headers: List(String) = [" Negotiate aZ0-._~+/==, Bearer, Basic abc "]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          TokenChallenge("negotiate", "aZ0-._~+/=="),
          Challenge("bearer", from_list([])),
          TokenChallenge("basic", "abc"),
        ]),
      )
      |> or_fail_with("Expected to keep token padding and a bare challenge")
    }),
    it("join field lines without losing parameters", fn() {
      // Arrange
      let headers: List(String) = [
        "bEaReR  Scope = abc ",
        " Realm\t=\t\"Å\tB\", , Basic realm=\"\"",
      ]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Challenge(
            "bearer",
            from_list([#("scope", "abc"), #("realm", "Å\tB")]),
          ),
          Challenge("basic", from_list([#("realm", "")])),
        ]),
      )
      |> or_fail_with("Expected to join field lines without losing parameters")
    }),
    it("preserve quoted whitespace at the end of a field", fn() {
      // Arrange
      let headers: List(String) = ["Bearer scope=\"  two  \"  "]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(Ok([Challenge("bearer", from_list([#("scope", "  two  ")]))]))
      |> or_fail_with(
        "Expected to preserve quoted whitespace at the end of a field",
      )
    }),
    it("keep extension token punctuation", fn() {
      // Arrange
      let headers: List(String) = ["Foo a=9!#$%&'*+-.^_`|~"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([Challenge("foo", from_list([#("a", "9!#$%&'*+-.^_`|~")]))]),
      )
      |> or_fail_with("Expected to keep extension token punctuation")
    }),
    it("reject repeated case variants in the same challenge", fn() {
      // Arrange
      let headers: List(String) = ["Bearer scope=alpha, SCOPE=beta"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Repeated HTTP authentication parameter",
          AgentError(
            None,
            None,
            McpFailed("catalog", RepeatedChallengeParameter),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to reject repeated case variants in the same challenge",
      )
    }),
    it("reject repeated metadata across field lines", fn() {
      // Arrange
      let headers: List(String) = [
        "Bearer resource_metadata=\"private\"",
        "Resource_Metadata=\"other\"",
      ]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Repeated HTTP authentication parameter",
          AgentError(
            None,
            None,
            McpFailed("catalog", RepeatedChallengeParameter),
          ),
        )),
      )
      |> or_fail_with("Expected to reject repeated metadata across field lines")
    }),
    it("reject a parameter without a scheme", fn() {
      // Arrange
      let headers: List(String) = ["realm=other"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject a parameter without a scheme")
    }),
    it("reject a parameter after token credentials", fn() {
      // Arrange
      let headers: List(String) = ["Basic abc==, realm=other"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject a parameter after token credentials")
    }),
    it("reject a missing parameter value", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=test,scope="]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject a missing parameter value")
    }),
    it("reject an invalid scheme", fn() {
      // Arrange
      let headers: List(String) = ["@realm"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject an invalid scheme")
    }),
    it("reject a tab in place of required scheme space", fn() {
      // Arrange
      let headers: List(String) = ["Bearer\trealm=x"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with(
        "Expected to reject a tab in place of required scheme space",
      )
    }),
    it("reject an invalid first parameter", fn() {
      // Arrange
      let headers: List(String) = ["Bearer @=value"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject an invalid first parameter")
    }),
    it("reject an invalid continuation", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=x, scope=a:b"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject an invalid continuation")
    }),
    it("reject an unterminated quote", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=\"private"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject an unterminated quote")
    }),
    it("reject text after a quoted value", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=\"a\"b"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject text after a quoted value")
    }),
    it("reject a quote inside a token", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=a\"b\""]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject a quote inside a token")
    }),
    it("reject a control in quoted text", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=\"a\rb\""]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject a control in quoted text")
    }),
    it("reject an escaped newline", fn() {
      // Arrange
      let headers: List(String) = ["Bearer realm=\"a\\\nb\""]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject an escaped newline")
    }),
    it("reject ambiguous token padding", fn() {
      // Arrange
      let headers: List(String) = ["Negotiate x==x"]
      // Act
      let actual = read_challenges(headers, "catalog")
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid HTTP authentication challenge",
          AgentError(None, None, McpFailed("catalog", InvalidChallenge)),
        )),
      )
      |> or_fail_with("Expected to reject ambiguous token padding")
    }),

    it("verify the original browser session and exact decoded secret", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a+b x")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected to verify the original browser session and exact decoded secret",
      )
    }),
    it("reject a different browser with the same sign-in", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = binding()
      let session = BrowserSessionId(namespace_url)
      let returned = BrowserState("a+b x")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The authenticated browser session changed",
          AgentError(None, None, McpFailed("catalog", BrowserSessionChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to reject a different browser with the same sign-in",
      )
    }),
    it("reject a different sign-in from the original browser", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = Binding(..binding(), sign_in: SignInId(nil))
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a+b x")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to reject a different sign-in from the original browser",
      )
    }),
    it("reject an account switch within the same browser", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = Binding(..binding(), account: "kim")
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a+b x")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to reject an account switch within the same browser",
      )
    }),
    it("reject a replaced secret without disclosing its value", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a+b y")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The returned browser state does not match",
          AgentError(None, None, McpFailed("catalog", BrowserStateChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to reject a replaced secret without disclosing its value",
      )
    }),
    it("reject a shorter secret without raising", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a+b")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The returned browser state does not match",
          AgentError(None, None, McpFailed("catalog", BrowserStateChanged)),
        )),
      )
      |> or_fail_with("Expected to reject a shorter secret without raising")
    }),
    it("refuse a second decoding of the returned state", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("a+b x"))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("a%2Bb+x")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The returned browser state does not match",
          AgentError(None, None, McpFailed("catalog", BrowserStateChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse a second decoding of the returned state",
      )
    }),
    it("refuse two absent secrets even when the record matches", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState(""))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Missing authorization state",
          AgentError(None, None, McpFailed("catalog", MissingBrowserState)),
        )),
      )
      |> or_fail_with(
        "Expected to refuse two absent secrets even when the record matches",
      )
    }),
    it("compare state by original bytes without normalization", fn() {
      // Arrange
      let original =
        StoredState(binding(), BrowserSessionId(nil), BrowserState("é"))
      let current = binding()
      let session = BrowserSessionId(nil)
      let returned = BrowserState("é")
      // Act
      let actual = check_browser(original, current, session, returned)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The returned browser state does not match",
          AgentError(None, None, McpFailed("catalog", BrowserStateChanged)),
        )),
      )
      |> or_fail_with(
        "Expected to compare state by original bytes without normalization",
      )
    }),

    it(
      "read only the selected listed issuer after the protected resource",
      fn() {
        // Arrange
        let original = binding()
        let resource =
          "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
        let server =
          "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
        // Act
        let actual = discover(resource, server, Some(original.issuer))
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(original), [
            ReadResource(original.resource),
            ReadServer(original.issuer),
          ]),
        )
        |> or_fail_with(
          "Expected to read only the selected listed issuer after the protected resource",
        )
      },
    ),
    it("require a returned issuer after discovery advertised it", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, None)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The advertised authorization issuer is missing",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerMissing),
            ),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with(
        "Expected to require a returned issuer after discovery advertised it",
      )
    }),
    it(
      "accept an absent issuer when the metadata omits the advertisement",
      fn() {
        // Arrange
        let original = binding()
        let resource =
          "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
        let server =
          "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\"}"
        // Act
        let actual = discover(resource, server, None)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(original), [
            ReadResource(original.resource),
            ReadServer(original.issuer),
          ]),
        )
        |> or_fail_with(
          "Expected to accept an absent issuer when the metadata omits the advertisement",
        )
      },
    ),
    it("check an issuer even when support was explicitly false", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":false}"
      // Act
      let actual =
        discover(resource, server, Some(Issuer("https://other.test")))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The authorization issuer changed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerChanged),
            ),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with(
        "Expected to check an issuer even when support was explicitly false",
      )
    }),
    it("stop before issuer discovery on resource substitution", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/other\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Protected resource metadata names a different resource",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationResourceChanged),
            ),
          )),
          [ReadResource(original.resource)],
        ),
      )
      |> or_fail_with(
        "Expected to stop before issuer discovery on resource substitution",
      )
    }),
    it("never visit an unlisted issuer", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://third.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The selected issuer is absent from the resource metadata",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerUnlisted),
            ),
          )),
          [ReadResource(original.resource)],
        ),
      )
      |> or_fail_with("Expected to never visit an unlisted issuer")
    }),
    it("reject a substituted issuer document", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://other.test\",\"token_endpoint\":\"https://other.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The authorization issuer changed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerChanged),
            ),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with("Expected to reject a substituted issuer document")
    }),
    it("reject a changed token endpoint after discovery", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/other\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The sign-in binding changed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationBindingChanged),
            ),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with(
        "Expected to reject a changed token endpoint after discovery",
      )
    }),
    it("reject a malformed resource", fn() {
      // Arrange
      let original = binding()
      let resource = "{"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Invalid MCP message",
            AgentError(None, None, McpFailed("catalog", InvalidDocument)),
          )),
          [ReadResource(original.resource)],
        ),
      )
      |> or_fail_with("Expected to reject a malformed resource")
    }),
    it("reject a repeated escaped issuer", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true,\"\\u0069ssuer\":\"https://other.test\"}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Invalid MCP message",
            AgentError(None, None, McpFailed("catalog", RepeatedMember)),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with("Expected to reject a repeated escaped issuer")
    }),
    it("reject a non-list issuer declaration", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":\"wrong\",\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Invalid MCP message",
            AgentError(
              None,
              None,
              McpFailed(
                "catalog",
                InvalidPacket([
                  DecodeError("List", "String", ["authorization_servers"]),
                ]),
              ),
            ),
          )),
          [ReadResource(original.resource)],
        ),
      )
      |> or_fail_with("Expected to reject a non-list issuer declaration")
    }),
    it("reject a string in place of the issuer flag", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":\"true\"}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Invalid MCP message",
            AgentError(
              None,
              None,
              McpFailed(
                "catalog",
                InvalidPacket([
                  DecodeError("Bool", "String", [
                    "authorization_response_iss_parameter_supported",
                  ]),
                ]),
              ),
            ),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with("Expected to reject a string in place of the issuer flag")
    }),
    it("redact a crashing resource reader", fn() {
      // Arrange
      let original = binding()
      let resource = "crash"
      let server =
        "{\"issuer\":\"https://auth.test\",\"token_endpoint\":\"https://auth.test/token\",\"authorization_response_iss_parameter_supported\":true}"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Protected resource discovery crashed",
            AgentError(
              None,
              None,
              McpFailed("catalog", ResourceDiscoveryCrashed),
            ),
          )),
          [ReadResource(original.resource)],
        ),
      )
      |> or_fail_with("Expected to redact a crashing resource reader")
    }),
    it("redact a crashing server reader", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server = "crash"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Authorization server discovery crashed",
            AgentError(None, None, McpFailed("catalog", ServerDiscoveryCrashed)),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with("Expected to redact a crashing server reader")
    }),
    it("preserve a returned metadata transport failure", fn() {
      // Arrange
      let original = binding()
      let resource =
        "{\"resource\":\"https://tools.test/item\",\"authorization_servers\":[\"https://other.test\",\"https://auth.test\"],\"extra\":42}"
      let server = "unavailable"
      // Act
      let actual = discover(resource, server, Some(original.issuer))
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "lost",
            AgentError(None, None, McpFailed("catalog", ConnectionLost)),
          )),
          [ReadResource(original.resource), ReadServer(original.issuer)],
        ),
      )
      |> or_fail_with(
        "Expected to preserve a returned metadata transport failure",
      )
    }),

    it(
      "decode state and code exactly once and exchange only after consumption",
      fn() {
        // Arrange
        let query =
          "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F&extension=ok"
        // Act
        let actual = observe(query, Normal, binding())
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok("stored"), [
            Checked(binding(), BrowserState("a+b x")),
            Sent(binding(), "proof", AuthorizationCode("c%2F")),
          ]),
        )
        |> or_fail_with(
          "Expected to decode state and code exactly once and exchange only after consumption",
        )
      },
    ),
    it("reject malformed callback encoding", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=%ZZ"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Invalid authorization response encoding",
            AgentError(
              None,
              None,
              McpFailed("catalog", InvalidAuthorizationQuery),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject malformed callback encoding")
    }),
    it("reject a repeated encoded issuer", fn() {
      // Arrange
      let query =
        "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F&%69ss=other"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Repeated authorization response parameter",
            AgentError(
              None,
              None,
              McpFailed("catalog", RepeatedAuthorizationParameter),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject a repeated encoded issuer")
    }),
    it("reject a repeated encoded state", fn() {
      // Arrange
      let query =
        "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F&st%61te=other"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Repeated authorization response parameter",
            AgentError(
              None,
              None,
              McpFailed("catalog", RepeatedAuthorizationParameter),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject a repeated encoded state")
    }),
    it("reject a repeated encoded code", fn() {
      // Arrange
      let query =
        "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F&%63ode=other"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Repeated authorization response parameter",
            AgentError(
              None,
              None,
              McpFailed("catalog", RepeatedAuthorizationParameter),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject a repeated encoded code")
    }),
    it("reject a missing advertised issuer before consumption", fn() {
      // Arrange
      let query = "state=x&code=y"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The advertised authorization issuer is missing",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerMissing),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with(
        "Expected to reject a missing advertised issuer before consumption",
      )
    }),
    it("reject a missing state before consumption", fn() {
      // Arrange
      let query = "iss=https://auth.test&code=x"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Missing authorization state",
            AgentError(None, None, McpFailed("catalog", MissingBrowserState)),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject a missing state before consumption")
    }),
    it("reject an empty state before consumption", fn() {
      // Arrange
      let query = "iss=https://auth.test&state=&code=x"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Missing authorization state",
            AgentError(None, None, McpFailed("catalog", MissingBrowserState)),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject an empty state before consumption")
    }),
    it("refuse a URL without a callback result", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Expected an authorization code or an error",
            AgentError(
              None,
              None,
              McpFailed("catalog", InvalidAuthorizationResponse),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to refuse a URL without a callback result")
    }),
    it("reject an empty code", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code="
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Expected an authorization code or an error",
            AgentError(
              None,
              None,
              McpFailed("catalog", InvalidAuthorizationResponse),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject an empty code")
    }),
    it("reject a code alongside a denial", fn() {
      // Arrange
      let query =
        "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F&error=denied"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Expected an authorization code or an error",
            AgentError(
              None,
              None,
              McpFailed("catalog", InvalidAuthorizationResponse),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to reject a code alongside a denial")
    }),
    it("consume the refusal without returning private response details", fn() {
      // Arrange
      let query =
        "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&error=denied&error_description=private"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Authorization server refused sign-in",
            AgentError(None, None, McpFailed("catalog", AuthorizationRefused)),
          )),
          [Checked(binding(), BrowserState("a+b x"))],
        ),
      )
      |> or_fail_with(
        "Expected to consume the refusal without returning private response details",
      )
    }),
    it("check the issuer even on denial", fn() {
      // Arrange
      let query = "iss=https://other.test&state=a&error=denied"
      // Act
      let actual = observe(query, Normal, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The authorization issuer changed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationIssuerChanged),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with("Expected to check the issuer even on denial")
    }),
    it("reject a changed client before state consumption", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F"
      // Act
      let actual =
        observe(
          query,
          Normal,
          Binding(..binding(), client_id: ClientId("other")),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "The sign-in binding changed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationBindingChanged),
            ),
          )),
          [],
        ),
      )
      |> or_fail_with(
        "Expected to reject a changed client before state consumption",
      )
    }),
    it("stop before exchange on a consumed state", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F"
      // Act
      let actual = observe(query, Stale, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "stale",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationBindingChanged),
            ),
          )),
          [Checked(binding(), BrowserState("a+b x"))],
        ),
      )
      |> or_fail_with("Expected to stop before exchange on a consumed state")
    }),
    it("redact a crashing state adapter", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F"
      // Act
      let actual = observe(query, CrashState, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Sign-in state consumption crashed",
            AgentError(
              None,
              None,
              McpFailed("catalog", StateConsumptionCrashed),
            ),
          )),
          [Checked(binding(), BrowserState("a+b x"))],
        ),
      )
      |> or_fail_with("Expected to redact a crashing state adapter")
    }),
    it("redact a crashing exchange", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F"
      // Act
      let actual = observe(query, CrashExchange, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Authorization exchange crashed",
            AgentError(
              None,
              None,
              McpFailed("catalog", AuthorizationExchangeCrashed),
            ),
          )),
          [
            Checked(binding(), BrowserState("a+b x")),
            Sent(binding(), "proof", AuthorizationCode("c%2F")),
          ],
        ),
      )
      |> or_fail_with("Expected to redact a crashing exchange")
    }),
    it("preserve a lost exchange result without repeating the call", fn() {
      // Arrange
      let query = "iss=https%3A%2F%2Fauth.test&state=a%2Bb+x&code=c%252F"
      // Act
      let actual = observe(query, Lost, binding())
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "lost",
            AgentError(None, None, McpFailed("catalog", ConnectionLost)),
          )),
          [
            Checked(binding(), BrowserState("a+b x")),
            Sent(binding(), "proof", AuthorizationCode("c%2F")),
          ],
        ),
      )
      |> or_fail_with(
        "Expected to preserve a lost exchange result without repeating the call",
      )
    }),

    it("reject another resource path", fn() {
      // Arrange
      let original = binding()
      let document =
        Metadata(..metadata(), resource: Resource("https://tools.test/other"))
      // Act
      let actual = check_discovery(original, document)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Protected resource metadata names a different resource",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationResourceChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject another resource path")
    }),
    it("reject an unlisted issuer", fn() {
      // Arrange
      let original = binding()
      let document =
        Metadata(..metadata(), authorization_servers: [
          Issuer("https://other.test"),
        ])
      // Act
      let actual = check_discovery(original, document)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The selected issuer is absent from the resource metadata",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationIssuerUnlisted),
          ),
        )),
      )
      |> or_fail_with("Expected to reject an unlisted issuer")
    }),
    it("reject a substituted metadata issuer", fn() {
      // Arrange
      let original = binding()
      let document =
        Metadata(..metadata(), issuer: Issuer("https://other.test"))
      // Act
      let actual = check_discovery(original, document)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The authorization issuer changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationIssuerChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a substituted metadata issuer")
    }),
    it("reject a substituted token endpoint", fn() {
      // Arrange
      let original = binding()
      let document =
        Metadata(..metadata(), token_endpoint: "https://other.test/token")
      // Act
      let actual = check_discovery(original, document)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a substituted token endpoint")
    }),
    it("accept a matching advertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response = Callback(original, Some(Issuer("https://auth.test")))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(Ok(original))
      |> or_fail_with("Expected to accept a matching advertised issuer")
    }),
    it("reject a trailing slash on a returned advertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response = Callback(original, Some(Issuer("https://auth.test/")))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The authorization issuer changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationIssuerChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to reject a trailing slash on a returned advertised issuer",
      )
    }),
    it("accept a matching unadvertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: False),
        )
      let response = Callback(original, Some(Issuer("https://auth.test")))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(Ok(original))
      |> or_fail_with("Expected to accept a matching unadvertised issuer")
    }),
    it("reject a trailing slash on a returned unadvertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: False),
        )
      let response = Callback(original, Some(Issuer("https://auth.test/")))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The authorization issuer changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationIssuerChanged),
          ),
        )),
      )
      |> or_fail_with(
        "Expected to reject a trailing slash on a returned unadvertised issuer",
      )
    }),
    it("reject an omitted advertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response = Callback(original, None)
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The advertised authorization issuer is missing",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationIssuerMissing),
          ),
        )),
      )
      |> or_fail_with("Expected to reject an omitted advertised issuer")
    }),
    it("accept an omitted unadvertised issuer", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: False),
        )
      let response = Callback(original, None)
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(Ok(original))
      |> or_fail_with("Expected to accept an omitted unadvertised issuer")
    }),
    it("reject a changed transaction on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, sign_in: SignInId(nil)),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed transaction on return")
    }),
    it("reject a changed server on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(Binding(..original, server: "other"), Some(original.issuer))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed server on return")
    }),
    it("reject a changed organization on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, organization: "blue"),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed organization on return")
    }),
    it("reject a changed account on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(Binding(..original, account: "kim"), Some(original.issuer))
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed account on return")
    }),
    it("reject a changed resource on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, resource: Resource("https://tools.test/other")),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed resource on return")
    }),
    it("reject a changed issuer on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, issuer: Issuer("https://other.test")),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed issuer on return")
    }),
    it("reject a changed client on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, client_id: ClientId("other")),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed client on return")
    }),
    it("reject a changed redirect on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, redirect_uri: "https://app.test/other"),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed redirect on return")
    }),
    it("reject a changed token endpoint on return", fn() {
      // Arrange
      let original = binding()
      let assert Ok(pending) =
        check_discovery(
          original,
          Metadata(..metadata(), advertises_issuer: True),
        )
      let response =
        Callback(
          Binding(..original, token_endpoint: "https://auth.test/other"),
          Some(original.issuer),
        )
      // Act
      let actual = check_return(pending, response)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "The sign-in binding changed",
          AgentError(
            None,
            None,
            McpFailed("catalog", AuthorizationBindingChanged),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a changed token endpoint on return")
    }),
  ])
}

fn binding() -> Binding {
  Binding(
    SignInId(namespace_url),
    "catalog",
    "red",
    "lee",
    Resource("https://tools.test/item"),
    Issuer("https://auth.test"),
    ClientId("client"),
    "https://app.test/return",
    "https://auth.test/token",
  )
}

fn metadata() -> Metadata {
  Metadata(
    Resource("https://tools.test/item"),
    [Issuer("https://other.test"), Issuer("https://auth.test")],
    Issuer("https://auth.test"),
    "https://auth.test/token",
    True,
  )
}

fn observe(query: String, behavior: Behavior, live: Binding) {
  let assert Ok(pending) = check_discovery(binding(), metadata())
  let events = new_subject()
  let adapter =
    SignInAdapter(
      consume: fn(original, state) {
        send(events, Checked(original, state))
        get_consumption(behavior)
      },
      exchange: fn(original, permit, code) {
        send(events, Sent(original, permit, code))
        get_exchange(behavior)
      },
    )
  let outcome = finish_sign_in(pending, adapter, live, query)
  send(events, End)
  #(outcome, load_events(events))
}

fn load_events(events: Subject(Event)) -> List(Event) {
  case receive_forever(events) {
    End -> []
    event -> [event, ..load_events(events)]
  }
}

fn get_consumption(behavior: Behavior) {
  case behavior {
    CrashState -> panic as "private state"
    Stale ->
      Error(Invalid(
        "stale",
        AgentError(
          None,
          None,
          McpFailed("catalog", AuthorizationBindingChanged),
        ),
      ))
    _ -> Ok("proof")
  }
}

fn get_exchange(behavior: Behavior) {
  case behavior {
    CrashExchange -> panic as "private code"
    Lost ->
      Error(Failed(
        "lost",
        AgentError(None, None, McpFailed("catalog", ConnectionLost)),
      ))
    _ -> Ok("stored")
  }
}

fn discover(resource: String, server: String, reply: Option(Issuer)) {
  let events = new_subject()
  let original = binding()
  let transport =
    Discovery(
      events,
      fn(target, log) {
        send(log, ReadResource(target))
        read_document(resource)
      },
      fn(target, log) {
        send(log, ReadServer(target))
        read_document(server)
      },
    )
  let result = case discover_sign_in(original, transport) {
    Ok(pending) -> check_return(pending, Callback(original, reply))
    Error(problem) -> Error(problem)
  }
  send(events, End)
  #(result, load_events(events))
}

fn read_document(document: String) {
  case document {
    "crash" -> panic as "private transport data"
    "unavailable" ->
      Error(Failed(
        "lost",
        AgentError(None, None, McpFailed("catalog", ConnectionLost)),
      ))
    _ -> Ok(document)
  }
}
