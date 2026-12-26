import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/history.{Original, Source}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/passage.{Passage}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{ToolCall, set_read_only, text_output, tool}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None}
import snippets/document_evidence.{
  Document, Link, NoPermittedPath, load_evidence,
}

pub fn tests() -> TestSuite {
  describe("Outside documents", [
    it(
      "trace ranked sections, a graph record and a contract lookup to permitted originals",
      fn() {
        // Arrange
        let policy = source(namespace_oid)
        let appendix = source(namespace_dns)
        let contract = source(namespace_url)
        let hidden = source(max)
        let edge = source(nil)
        let catalogue = [
          Document(hidden, "private", #(3.0, 0.0)),
          Document(appendix, "Appendix", #(0.0, 1.0)),
          Document(policy, "Renewals", #(1.0, 0.0)),
        ]
        let graph = [
          Link(policy, contract, edge, "Renewals governed by C7"),
          Link(policy, hidden, edge, "private destination"),
          Link(policy, contract, hidden, "private edge"),
        ]
        let calls = new_subject()
        let lookup =
          tool(
            name: "read_contract",
            description: "Read a permitted clause",
            input: string_schema(),
            run: clause,
          )
          |> set_read_only
        let actor = Actor(ForPerson(Principal("lee", "red", [])), [])
        let call =
          ToolCall(
            RunId(max),
            "read",
            ActionRef(nil),
            ActionRevision(max),
            AttemptId(nil),
            actor,
            None,
            "read_contract",
          )
        // Act
        let denied =
          load_evidence(
            #(1.0, 0.0),
            catalogue,
            graph,
            [policy, edge],
            contract,
            "C7",
            lookup,
            call,
            calls,
          )
        let missing_link =
          load_evidence(
            #(1.0, 0.0),
            catalogue,
            graph,
            [policy, contract],
            contract,
            "C7",
            lookup,
            call,
            calls,
          )
        let actual =
          load_evidence(
            #(1.0, 0.0),
            catalogue,
            graph,
            [policy, appendix, contract, edge],
            contract,
            "C7",
            lookup,
            call,
            calls,
          )
        send(calls, "finished")
        let first = receive_forever(calls)
        let second = receive_forever(calls)
        // Assert
        #(denied, missing_link, actual, first, second)
        |> should
        |> be_equal(#(
          Error(NoPermittedPath),
          Error(NoPermittedPath),
          Ok([
            Passage(Original(policy), 0, "Renewals"),
            Passage(Original(appendix), 0, "Appendix"),
            Passage(Original(edge), 0, "Renewals governed by C7"),
            Passage(Original(contract), 0, "Annual renewal"),
          ]),
          "C7",
          "finished",
        ))
        |> or_fail_with(
          "Expected permitted sources in rank order and only one authorized read",
        )
      },
    ),
  ])
}

fn clause(key, _call, calls) {
  send(calls, key)
  Ok(text_output("Annual renewal"))
}

fn source(id) {
  Source("red", SessionId(nil), RunId(max), 1, id)
}
