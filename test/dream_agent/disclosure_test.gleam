//// Preserve mandatory AI attribution independently of the rendering transport.

import dream_access.{
  type Actor, type Principal, Actor, ForPerson, GrantId, Principal,
  StandingInFor, create_agent_ref,
}
import dream_agent/disclosure.{
  type Attributed, AiOnBehalfOf, Attributed, DelegatedWriter,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/execution.{type WindowMode, FixedWindow}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{StandInChanged}
import dream_agent/replay.{Removed}
import dream_agent/topic.{type MessageId, type Publication, MessageId}
import dream_errors.{type Error, Conflict}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/option.{None}
import gleam/time/duration.{nanoseconds}
import snippets/attributed_output.{attributed_writer, project_reply}
import snippets/text_channel.{text_channel}
import snippets/windowed_message.{submit_event}

pub fn tests() -> TestSuite {
  describe("Outward attribution", [
    it("preserve AI attribution outside the checked reply", fn() {
      // Arrange
      let actor = delegated_actor()

      // Act
      let actual = project_reply("checked", actor)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Attributed(
          AiOnBehalfOf(create_agent_ref(nil), "red", "lee"),
          "checked",
        )),
      )
      |> or_fail_with(
        "Expected to preserve AI attribution outside the checked reply",
      )
    }),

    it("keep the mark when an outward body is removed", fn() {
      // Arrange
      let actor = delegated_actor()

      // Act
      let actual = project_reply(Removed, actor)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Attributed(
          AiOnBehalfOf(create_agent_ref(nil), "red", "lee"),
          Removed,
        )),
      )
      |> or_fail_with(
        "Expected to keep the mark when an outward body is removed",
      )
    }),

    it("reject a direct person on the stand-in path", fn() {
      // Arrange
      let actor = Actor(ForPerson(reader()), [create_agent_ref(nil)])

      // Act
      let actual = project_reply("checked", actor)

      // Assert
      actual
      |> should
      |> be_equal(invalid_delegation())
      |> or_fail_with("Expected to reject a direct person on the stand-in path")
    }),

    it("reject a missing responsible agent", fn() {
      // Arrange
      let actor = Actor(StandingInFor(reader(), GrantId("private")), [])

      // Act
      let actual = project_reply("checked", actor)

      // Assert
      actual
      |> should
      |> be_equal(invalid_delegation())
      |> or_fail_with("Expected to reject a missing responsible agent")
    }),

    it(
      "pass attribution and the private proof separately to the trusted publisher",
      fn() {
        // Arrange
        let writer =
          attributed_writer(DelegatedWriter(
            delegated_actor(),
            delegated_actor(),
            MessageId(nil),
            record_attribution,
          ))

        // Act
        let actual =
          submit_event(
            "checked",
            text_channel(DefinitionVersion("v1")),
            writer,
            reader(),
            FixedWindow,
            nanoseconds(1),
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(MessageId(nil)))
        |> or_fail_with(
          "Expected to pass attribution and the private proof separately to the trusted publisher",
        )
      },
    ),

    it("reject a substituted publisher", fn() {
      // Arrange
      let writer =
        attributed_writer(DelegatedWriter(
          delegated_actor(),
          delegated_actor(),
          MessageId(nil),
          record_attribution,
        ))

      // Act
      let actual =
        submit_event(
          "checked",
          text_channel(DefinitionVersion("v1")),
          writer,
          Principal("other", "red", []),
          FixedWindow,
          nanoseconds(1),
        )

      // Assert
      actual
      |> should
      |> be_equal(invalid_delegation())
      |> or_fail_with("Expected to reject a substituted publisher")
    }),

    it("reject the same publisher in another tenant", fn() {
      // Arrange
      let writer =
        attributed_writer(DelegatedWriter(
          delegated_actor(),
          delegated_actor(),
          MessageId(nil),
          record_attribution,
        ))

      // Act
      let actual =
        submit_event(
          "checked",
          text_channel(DefinitionVersion("v1")),
          writer,
          Principal("lee", "other", []),
          FixedWindow,
          nanoseconds(1),
        )

      // Assert
      actual
      |> should
      |> be_equal(invalid_delegation())
      |> or_fail_with("Expected to reject the same publisher in another tenant")
    }),
  ])
}

fn reader() -> Principal {
  Principal("lee", "red", [])
}

fn delegated_actor() -> Actor {
  Actor(
    StandingInFor(Principal("lee", "red", ["private"]), GrantId("confidential")),
    [create_agent_ref(nil), create_agent_ref(max)],
  )
}

fn record_attribution(
  expected: Actor,
  actor: Actor,
  output: Attributed(Publication),
  mode: WindowMode,
  duration: Int,
) -> Result(MessageId, Error(AgentError)) {
  let assert True = expected == actor
  let assert True =
    output.attribution == AiOnBehalfOf(create_agent_ref(nil), "red", "lee")
  let assert True = output.content.body == "\"checked\""
  let assert FixedWindow = mode
  let assert 1 = duration
  Ok(output.content.id)
}

fn invalid_delegation() {
  Error(Conflict(
    "Stand-in grant changed",
    AgentError(None, None, StandInChanged),
  ))
}
