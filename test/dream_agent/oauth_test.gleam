//// Test only the public adapter boundary with synthetic metadata.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  AuthorizationBindingChanged, AuthorizationIssuerChanged,
  AuthorizationIssuerMissing, AuthorizationIssuerUnlisted,
  AuthorizationResourceChanged,
}
import dream_agent/oauth.{
  type Binding, type Metadata, Binding, Callback, ClientId, Issuer, Metadata,
  Resource, SignInId,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, nil}
import gleam/option.{None, Some}
import snippets/oauth_binding.{check_discovery, check_return}

pub fn tests() -> TestSuite {
  describe("MCP sign-in", [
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
