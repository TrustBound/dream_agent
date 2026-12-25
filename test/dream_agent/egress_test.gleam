//// The trusted dialer reports only the route actually used.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/egress.{
  type Destination, Credential, Destination, MaskedRoute, Redirect, Response,
  Transport, create_proxy, run_request,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{BackendCrashed, OperationDenied, OperationFailed}
import dream_agent/identity.{RunId}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{
  Request, Sandbox, Scope, run_operation, start_session, stop_session,
}
import dream_errors.{Failed}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/masked_proxy.{masked_proxy}
import snippets/proxy_request.{proxy_request}

pub fn tests() -> TestSuite {
  describe("Sandbox proxy", [
    it("dispatch the bound route for a permitted effective host", fn() {
      // Arrange
      let target = #("repo.example", "/objects")
      // Act
      let actual = proxy_request(scope(), ["repo.example"], adapter(), target)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Response(#(scope(), "repo.example", "/objects"))))
      |> or_fail_with("Expected the authorized route with its run identity")
    }),
    it("deny an empty network policy before dispatch", fn() {
      // Arrange
      let proxy = create_proxy(scope(), domains: [], transport: adapter())
      // Act
      let actual = run_request(proxy, #("repo.example", "/objects"))
      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected no destination to pass")
    }),
    it("deny another hostname containing the approved text", fn() {
      // Arrange
      let target = #("repo.example.other.example", "/objects")
      // Act
      let actual = proxy_request(scope(), ["repo.example"], adapter(), target)
      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected exact domain membership")
    }),
    it(
      "deny an absent effective host even if an empty entry was supplied",
      fn() {
        // Arrange
        let target = #("", "/objects")
        // Act
        let actual = proxy_request(scope(), [""], adapter(), target)
        // Assert
        actual
        |> should
        |> be_equal(denied())
        |> or_fail_with("Expected a missing effective host to fail closed")
      },
    ),
    it("refuse a redirect before a second dispatch", fn() {
      // Arrange
      let target = #("repo.example", "/redirect")
      // Act
      let actual = proxy_request(scope(), ["repo.example"], adapter(), target)
      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected the next destination to need its own authority")
    }),
    it("return an approved redirect to the harness for another decision", fn() {
      // Arrange
      let domains = ["repo.example", "cdn.example"]
      // Act
      let actual =
        proxy_request(scope(), domains, adapter(), #(
          "repo.example",
          "/redirect",
        ))
      // Assert
      actual
      |> should
      |> be_equal(Ok(Redirect(#("cdn.example", "/file"))))
      |> or_fail_with(
        "Expected an explicit redirect with no automatic second request",
      )
    }),
    it("recheck changed policy before following a redirect", fn() {
      // Arrange
      let assert Ok(Redirect(next)) =
        proxy_request(scope(), ["repo.example", "cdn.example"], adapter(), #(
          "repo.example",
          "/redirect",
        ))
      // Act
      let actual = proxy_request(scope(), ["repo.example"], adapter(), next)
      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected the old redirect to confer no authority")
    }),
    it(
      "evaluate the prepared destination even when the request names an allowed host",
      fn() {
        // Arrange
        let transport =
          Transport(..adapter(), prepare: fn(_, _) {
            Ok(Destination("changed.example", "/data"))
          })
        // Act
        let actual =
          proxy_request(scope(), ["repo.example"], transport, #(
            "repo.example",
            "/data",
          ))
        // Assert
        actual
        |> should
        |> be_equal(denied())
        |> or_fail_with("Expected policy on the effective hostname")
      },
    ),
    it("keep private transport failures out of a sandbox response", fn() {
      // Arrange
      let transport =
        Transport(..adapter(), dispatch: fn(_, _) {
          Error(OperationFailed("private details"))
        })
      // Act
      let actual =
        proxy_request(scope(), ["repo.example"], transport, #(
          "repo.example",
          "/data",
        ))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Sandbox operation failed",
          AgentError(
            Some(RunId(nil)),
            None,
            SandboxFailed(OperationFailed("private details")),
          ),
        )),
      )
      |> or_fail_with("Expected a safe dispatch failure")
    }),
    it("withhold private preparation exceptions", fn() {
      // Arrange
      let transport =
        Transport(..adapter(), prepare: fn(_, _) { panic as "private details" })
      // Act
      let result =
        proxy_request(scope(), ["repo.example"], transport, #(
          "repo.example",
          "/data",
        ))
      let actual = case result {
        Error(Failed(
          message,
          AgentError(_, _, SandboxFailed(BackendCrashed(_))),
        )) -> message
        _ -> "missing private cause"
      }
      // Assert
      actual
      |> should
      |> be_equal("Sandbox backend crashed")
      |> or_fail_with("Expected a safe preparation failure")
    }),

    it("check each network operation inside a run-bound sandbox session", fn() {
      // Arrange
      let backend =
        Sandbox(
          ["repo.example"],
          fn(domains, scope) {
            Ok(create_proxy(scope, domains:, transport: adapter()))
          },
          fn(_, _, _) { Ok(Nil) },
          fn(proxy, _, operation) { Ok(run_request(proxy, operation)) },
          fn(_) { Ok(Nil) },
        )
      let assert Ok(session) = start_session(backend, scope: scope())
      let actor = Actor(ForPerson(Principal("lee", "red", [])), [])
      let permitted = Request(RunId(nil), actor, #("repo.example", "/objects"))
      let refused = Request(RunId(nil), actor, #("repo.example", "/redirect"))
      // Act
      let actual = #(
        run_operation(session, permitted),
        run_operation(session, refused),
        stop_session(session),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Ok(Response(#(scope(), "repo.example", "/objects")))),
        Ok(denied()),
        Ok(Nil),
      ))
      |> or_fail_with("Expected the same proxy policy throughout the session")
    }),
    it(
      "substitute a private value only at the bound host and remove literal echoes",
      fn() {
        // Arrange
        let credential = binding()
        // Act
        let actual =
          send_masked("origin.example", "GITHUB_TOKEN", credential, deliver)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Response("reflected [secret] and [secret]")))
        |> or_fail_with(
          "Expected a private substitution and a filtered public result",
        )
      },
    ),
    it("deny a placeholder bound to a different credential", fn() {
      // Arrange
      let credential = binding()
      // Act
      let actual =
        send_masked("origin.example", "UNRELATED", credential, deliver)
      // Assert
      actual
      |> should
      |> be_equal(rejected("Credential binding changed"))
      |> or_fail_with("Expected an exact placeholder binding")
    }),
    it(
      "refuse credential lookup for another permitted host after a redirect",
      fn() {
        // Arrange
        let credential = binding()
        let assert Ok(Redirect(next)) =
          send_masked("origin.example", "GITHUB_TOKEN", credential, fn(_, _) {
            Ok(Redirect("mirror.example"))
          })
        // Act
        let actual = send_masked(next, "GITHUB_TOKEN", credential, deliver)
        // Assert
        actual
        |> should
        |> be_equal(rejected("Credential binding changed"))
        |> or_fail_with(
          "Expected a new credential grant at the new destination",
        )
      },
    ),
    it("deny redirects that would expose a credential", fn() {
      // Arrange
      let credential = binding()
      // Act
      let actual =
        send_masked("origin.example", "GITHUB_TOKEN", credential, fn(_, secret) {
          Ok(Redirect("mirror.example/" <> secret))
        })
      // Assert
      actual
      |> should
      |> be_equal(rejected("Unsafe redirect"))
      |> or_fail_with("Expected a secret-free redirect rejection")
    }),
    it("stop before substitution on a refused secret lookup", fn() {
      // Arrange
      let credential = Credential(..binding(), load: fn(_, _) { Error(Nil) })
      // Act
      let actual =
        send_masked("origin.example", "GITHUB_TOKEN", credential, deliver)
      // Assert
      actual
      |> should
      |> be_equal(failed("Credential unavailable"))
      |> or_fail_with("Expected a safe lookup failure")
    }),
    it("withhold an absent credential from the private transport", fn() {
      // Arrange
      let credential = Credential(..binding(), load: fn(_, _) { Ok("") })
      // Act
      let actual =
        send_masked("origin.example", "GITHUB_TOKEN", credential, deliver)
      // Assert
      actual
      |> should
      |> be_equal(failed("Credential unavailable"))
      |> or_fail_with("Expected no empty substitution")
    }),
    it("remove credential-bearing stack frames from the returned cause", fn() {
      // Arrange
      let credential = binding()
      // Act
      let actual =
        send_masked("origin.example", "GITHUB_TOKEN", credential, fn(_, secret) {
          panic as secret
        })
      // Assert
      actual
      |> should
      |> be_equal(failed("Private dispatch failed"))
      |> or_fail_with("Expected no secret in any returned error field")
    }),
    it(
      "keep both allowed and denied audit entries free of the private value",
      fn() {
        // Arrange
        let log = new_subject()
        let credential =
          Credential(..binding(), load: fn(_, name) {
            send(log, #("resolve", name))
            Ok(fixture_token)
          })
        let prepare = fn(_, host) {
          send(log, #("prepare", host))
          Ok(Destination(
            host,
            MaskedRoute("/api", "GITHUB_TOKEN", credential, deliver),
          ))
        }
        // Act
        let allowed =
          masked_proxy(scope(), ["origin.example"], "origin.example", prepare)
        let blocked =
          masked_proxy(
            scope(),
            ["origin.example", "mirror.example"],
            "mirror.example",
            prepare,
          )
        send(log, #("end", ""))
        let actual = #(allowed, blocked, [
          receive_forever(log),
          receive_forever(log),
          receive_forever(log),
          receive_forever(log),
        ])
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(Response("reflected [secret] and [secret]")),
            rejected("Credential binding changed"),
            [
              #("prepare", "origin.example"),
              #("resolve", "GITHUB_TOKEN"),
              #("prepare", "mirror.example"),
              #("end", ""),
            ],
          ),
        )
        |> or_fail_with(
          "Expected only the configured host to reach private resolution and no secret in the audit",
        )
      },
    ),
  ])
}

fn scope() {
  Scope("red", RunId(nil))
}

fn denied() {
  Error(
    agent_error_to_dream_error(AgentError(
      Some(RunId(nil)),
      None,
      SandboxFailed(OperationDenied("Destination not allowed")),
    )),
  )
}

fn adapter() {
  Transport(
    fn(_, request: #(String, String)) { Ok(Destination(request.0, request.1)) },
    dispatch,
  )
}

fn dispatch(scope, target: Destination(String)) {
  case target.route {
    "/redirect" -> Ok(Redirect(#("cdn.example", "/file")))
    _ -> Ok(Response(#(scope, target.host, target.route)))
  }
}

const fixture_token = "synthetic-copper-rainfall"

fn binding() {
  Credential("GITHUB_TOKEN", "origin.example", fn(current, name) {
    let assert True = current == scope()
    let assert "GITHUB_TOKEN" = name
    Ok(fixture_token)
  })
}

fn send_masked(host, placeholder, credential, deliver) {
  masked_proxy(
    scope(),
    ["origin.example", "mirror.example"],
    host,
    fn(_, destination) {
      Ok(Destination(
        destination,
        MaskedRoute("/api", placeholder, credential, deliver),
      ))
    },
  )
}

fn deliver(target: Destination(String), secret) {
  let assert Destination("origin.example", "/api") = target
  let assert True = secret == fixture_token
  Ok(Response("reflected " <> secret <> " and " <> secret))
}

fn rejected(message) {
  Error(Failed(
    "Sandbox operation denied",
    AgentError(Some(RunId(nil)), None, SandboxFailed(OperationDenied(message))),
  ))
}

fn failed(message) {
  Error(Failed(
    "Sandbox operation failed",
    AgentError(Some(RunId(nil)), None, SandboxFailed(OperationFailed(message))),
  ))
}
