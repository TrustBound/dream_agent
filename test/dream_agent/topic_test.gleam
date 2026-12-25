//// Exercise typed topic contracts through the public API.

import dream_access.{type Principal, Principal, create_agent_ref}
import dream_agent/agent.{type Agent, agent, create_binding}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/execution.{
  type WindowMode, FixedWindow, PublicationWriter, SlidingWindow,
}
import dream_agent/failure.{
  Field, InvalidPublicationWindow, MissingField, SchemaFault,
}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{AnswerInvalid, ConfigInvalid, DefinitionUnavailable}
import dream_agent/topic.{
  type MessageId, type Publication, Message, MessageId, Named, Publication,
  build_message, deserialize_publication, get_source, serialize_publication,
  set_message_key, set_message_subject,
}
import dream_errors.{type Error, Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil, to_string}
import gleam/option.{None, Some}
import gleam/time/duration.{nanoseconds, seconds}
import snippets/alert_topic.{Alert, alert_topic}
import snippets/completion_channel.{completion_channel}
import snippets/deliver_alert.{deliver_alert}
import snippets/text_channel.{text_channel}
import snippets/windowed_message.{submit_event}

pub fn tests() -> TestSuite {
  describe("Typed message topics", [
    it(
      "pass the exact fixed window and return the previous message identity",
      fn() {
        // Arrange
        let actor = Principal("lee", "red", [])
        let writer =
          PublicationWriter(
            #(FixedWindow, 1_000_000_000),
            MessageId(max),
            commit_event,
          )
        // Act
        let actual =
          submit_event(
            Alert("opened", "invoices"),
            alert_topic(),
            writer,
            actor,
            FixedWindow,
            seconds(1),
          )
        // Assert
        actual
        |> should
        |> be_equal(Ok(MessageId(nil)))
        |> or_fail_with("Expected the original ID from the authorized writer")
      },
    ),
    it(
      "pass the exact sliding window and return the previous message identity",
      fn() {
        // Arrange
        let actor = Principal("lee", "red", [])
        let writer =
          PublicationWriter(#(SlidingWindow, 1), MessageId(max), commit_event)
        // Act
        let actual =
          submit_event(
            Alert("opened", "invoices"),
            alert_topic(),
            writer,
            actor,
            SlidingWindow,
            nanoseconds(1),
          )
        // Assert
        actual
        |> should
        |> be_equal(Ok(MessageId(nil)))
        |> or_fail_with("Expected the original ID from the authorized writer")
      },
    ),
    it("reject a zero publication window before saving", fn() {
      // Arrange
      let actor = Principal("lee", "red", [])
      let writer =
        PublicationWriter(#(FixedWindow, 1), MessageId(max), commit_event)
      let window = seconds(0)
      // Act
      let actual =
        submit_event(
          Alert("opened", "invoices"),
          alert_topic(),
          writer,
          actor,
          FixedWindow,
          window,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Publication window must be positive",
          AgentError(
            None,
            None,
            ConfigInvalid(InvalidPublicationWindow(window)),
          ),
        )),
      )
      |> or_fail_with("Expected validation before calling the writer")
    }),
    it("reject a negative publication window before saving", fn() {
      // Arrange
      let actor = Principal("lee", "red", [])
      let writer =
        PublicationWriter(#(FixedWindow, 1), MessageId(max), commit_event)
      let window = nanoseconds(-1)
      // Act
      let actual =
        submit_event(
          Alert("opened", "invoices"),
          alert_topic(),
          writer,
          actor,
          FixedWindow,
          window,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Publication window must be positive",
          AgentError(
            None,
            None,
            ConfigInvalid(InvalidPublicationWindow(window)),
          ),
        )),
      )
      |> or_fail_with("Expected validation before calling the writer")
    }),
    it("reserve completion topics for their managed producer", fn() {
      // Arrange
      let subject: Agent(Nil, String, String) = agent(name: "notes")
      let channel =
        completion_channel(create_binding(
          subject,
          reference: create_agent_ref(nil),
        ))
      let writer =
        PublicationWriter(#(FixedWindow, 1), MessageId(max), commit_event)
      // Act
      let actual =
        submit_event(
          "event",
          channel,
          writer,
          Principal("lee", "red", []),
          FixedWindow,
          nanoseconds(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Definition unavailable",
          AgentError(None, None, DefinitionUnavailable),
        )),
      )
      |> or_fail_with("Expected no direct publication for a completion topic")
    }),
    it("preserve a refused write without returning the proposed ID", fn() {
      // Arrange
      let writer =
        PublicationWriter(#(FixedWindow, 1), MessageId(max), commit_event)
      // Act
      let actual =
        submit_event(
          Alert("opened", "invoices"),
          alert_topic(),
          writer,
          Principal("lee", "other", []),
          FixedWindow,
          nanoseconds(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("Refused", AgentError(None, None, DefinitionUnavailable))),
      )
      |> or_fail_with("Expected the scoped store failure")
    }),
    it("preserve an alert identity and its independent routing facts", fn() {
      // Arrange
      let body = Alert("opened", "invoices")
      let id = MessageId(max)

      // Act
      let actual = deliver_alert(alert_topic(), body, id)

      // Assert
      actual
      |> should
      |> be_equal(
        Some(Ok(Message(id, "opened", Some("service/invoices"), body))),
      )
      |> or_fail_with(
        "An alert must retain the original ID, key, subject and typed data",
      )
    }),
    it("keep JSON-looking text a string without inventing a subject", fn() {
      // Arrange
      let body = "{\"number\":42}"
      let id = MessageId(nil)

      // Act
      let actual =
        deliver_alert(text_channel(DefinitionVersion("v1")), body, id)

      // Assert
      actual
      |> should
      |> be_equal(Some(Ok(Message(id, to_string(nil), None, body))))
      |> or_fail_with(
        "A text topic uses the message ID as its key and leaves its subject absent",
      )
    }),
    it("encode a text body with its selected name and exact version", fn() {
      // Arrange
      let version = DefinitionVersion("v1")
      let notes = text_channel(version)
      let assert Named(codec) = get_source(notes)
      let body = build_message(notes, "42", id: MessageId(max))

      // Act
      let actual = serialize_publication(body, using: codec)

      // Assert
      actual
      |> should
      |> be_equal(Publication(
        "notes",
        version,
        MessageId(max),
        to_string(max),
        None,
        "\"42\"",
      ))
      |> or_fail_with(
        "Store the quoted payload with its original codec identity",
      )
    }),
    it("preserve historical routing when current functions have changed", fn() {
      // Arrange
      let version = DefinitionVersion("v1")
      let notes = text_channel(version)
      let assert Named(codec) = get_source(notes)
      let changed =
        notes |> set_message_key(unexpected) |> set_message_subject(unexpected)
      let assert Named(current) = get_source(changed)
      let original = Message(MessageId(nil), "origin", Some("old"), "body")
      let stored = serialize_publication(original, using: codec)

      // Act
      let actual = deserialize_publication(stored, using: current)

      // Assert
      actual
      |> should
      |> be_equal(Ok(original))
      |> or_fail_with("Delivery must not regenerate an earlier key or subject")
    }),
    it("keep two identities for messages with the same deduplication key", fn() {
      // Arrange
      let topic = alert_topic()
      let alert = Alert("event", "orders")
      let first = build_message(topic, alert, id: MessageId(nil))
      let second = build_message(topic, alert, id: MessageId(max))

      // Act
      let actual = #(first.id, first.key, second.id, second.key)

      // Assert
      actual
      |> should
      |> be_equal(#(MessageId(nil), "event", MessageId(max), "event"))
      |> or_fail_with(
        "A key describes possible duplicates and cannot replace the publication ID",
      )
    }),
    it("reject another name before touching malformed JSON", fn() {
      // Arrange
      let version = DefinitionVersion("v1")
      let notes = text_channel(version)
      let assert Named(codec) = get_source(notes)
      let stored =
        Publication(
          "other",
          DefinitionVersion("v1"),
          MessageId(max),
          "key",
          None,
          "{",
        )

      // Act
      let actual = deserialize_publication(stored, using: codec)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Definition unavailable",
          AgentError(None, None, DefinitionUnavailable),
        )),
      )
      |> or_fail_with(
        "A message uses the named source and exact version recorded at publication",
      )
    }),
    it("reject a different version before touching malformed JSON", fn() {
      // Arrange
      let version = DefinitionVersion("v1")
      let notes = text_channel(version)
      let assert Named(codec) = get_source(notes)
      let stored =
        Publication(
          "notes",
          DefinitionVersion("v2"),
          MessageId(max),
          "key",
          None,
          "{",
        )

      // Act
      let actual = deserialize_publication(stored, using: codec)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Definition unavailable",
          AgentError(None, None, DefinitionUnavailable),
        )),
      )
      |> or_fail_with(
        "A message uses the named source and exact version recorded at publication",
      )
    }),
    it("preserve the failed field when a stored alert is incomplete", fn() {
      // Arrange
      let assert Named(codec) = get_source(alert_topic())
      let stored =
        Publication(
          "alert.fired",
          DefinitionVersion("v1"),
          MessageId(nil),
          "event",
          None,
          "{\"id\":\"event\"}",
        )

      // Act
      let actual = deserialize_publication(stored, using: codec)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("service")], MissingField)),
          ),
        )),
      )
      |> or_fail_with("The schema error should identify the missing service")
    }),
    it("distinguish a producer from a named text source", fn() {
      // Arrange
      let subject: Agent(Nil, String, String) = agent(name: "notes")
      let binding = create_binding(subject, reference: create_agent_ref(nil))

      // Act
      let actual =
        deliver_alert(completion_channel(binding), "hello", MessageId(nil))

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Only a named topic has its own publishing codec")
    }),
  ])
}

fn unexpected(_text: String) -> String {
  panic as "Stored publications already have their routing facts"
}

fn commit_event(
  expected: #(WindowMode, Int),
  who: Principal,
  publication: Publication,
  mode: WindowMode,
  ns: Int,
) -> Result(MessageId, Error(AgentError)) {
  let event =
    Publication(
      "alert.fired",
      DefinitionVersion("v1"),
      MessageId(max),
      "opened",
      Some("service/invoices"),
      "{\"id\":\"opened\",\"service\":\"invoices\"}",
    )
  case
    #(expected, who, publication)
    == #(#(mode, ns), Principal("lee", "red", []), event)
  {
    True -> Ok(MessageId(nil))
    False ->
      Error(Failed("Refused", AgentError(None, None, DefinitionUnavailable)))
  }
}
