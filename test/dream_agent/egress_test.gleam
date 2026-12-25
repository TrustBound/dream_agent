//// The trusted dialer reports only the route actually used.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/egress.{
  type Destination, Destination, Redirect, Response, Transport, create_proxy,
  run_request,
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
import gleam/option.{None, Some}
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
