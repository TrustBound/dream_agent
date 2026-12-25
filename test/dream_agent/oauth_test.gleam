//// Test only the public adapter boundary with synthetic metadata.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  AuthorizationBindingChanged, AuthorizationExchangeCrashed,
  AuthorizationIssuerChanged, AuthorizationIssuerMissing,
  AuthorizationIssuerUnlisted, AuthorizationRefused,
  AuthorizationResourceChanged, ConnectionLost, InvalidAuthorizationQuery,
  InvalidAuthorizationResponse, MissingBrowserState,
  RepeatedAuthorizationParameter, StateConsumptionCrashed,
}
import dream_agent/oauth.{
  type AuthorizationCode, type Binding, type BrowserState, type Metadata,
  AuthorizationCode, Binding, BrowserState, Callback, ClientId, Issuer, Metadata,
  Resource, SignInAdapter, SignInId,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/oauth_binding.{check_discovery, check_return}
import snippets/oauth_return.{finish_sign_in}

type Event {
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
