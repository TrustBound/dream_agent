//// Check the versioned descriptions a harness hands to its own exporter.

import dream_agent/agent.{agent}
import dream_agent/event.{CheckedText, create_checked_text}
import dream_agent/identity.{RunId}
import dream_agent/money.{microdollars}
import dream_agent/protection.{add_text, create_secrets}
import dream_agent/provider.{type Model, Model, ModelOptions}
import dream_agent/topic.{MessageId}
import dream_agent/trace.{
  type Exporter, AgentRun, CheckedContent, DeliverMessage, DeliveryId, Exporter,
  Label, Measurement, MetadataOnly, ModelCall, PublishMessage, SpanDescription,
  ToolExecution, build_span, set_cost, set_run, set_usage,
}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dict.{from_list}
import gleam/erlang/process.{
  type Subject, new_subject, receive_forever, send, spawn_unlinked,
}
import gleam/json.{string}
import gleam/option.{type Option, None, Some}
import snippets/span_metadata.{span_metadata}
import snippets/trace_work.{root_context, trace_work}

type Log {
  Opened(Option(String), String, Option(String))
  Closed(String, Bool)
  End
}

pub fn tests() -> TestSuite {
  describe("OpenTelemetry GenAI span metadata", [
    it("link only operational identifiers across message spans", fn() {
      // Arrange
      let message = MessageId(nil)
      let attributes = [
        #("messaging.message.id", Label("00000000-0000-0000-0000-000000000000")),
      ]
      // Act
      let published = build_span(PublishMessage(message))
      let delivered = build_span(DeliverMessage(message, DeliveryId(max)))
      // Assert
      #(published.attributes, delivered.attributes)
      |> should
      |> be_equal(#(
        from_list(attributes),
        from_list([
          #(
            "dream_agent.delivery.id",
            Label("ffffffff-ffff-ffff-ffff-ffffffffffff"),
          ),
          ..attributes
        ]),
      ))
      |> or_fail_with(
        "Expected one shared publication and a separate delivery identifier",
      )
    }),
    it("exclude checked content from both message operations", fn() {
      // Arrange
      let log = new_subject()
      let root = root_context(recording(log), create_secrets(), CheckedContent)
      let assert Ok(CheckedText(text)) =
        create_checked_text(agent(name: "author"), "private")
      let message = MessageId(nil)
      // Act
      let result =
        trace_work(root, PublishMessage(message), Some(text), fn(parent) {
          use _ <- trace_work(
            parent,
            DeliverMessage(message, DeliveryId(max)),
            Some(text),
          )
          Ok(Nil)
        })
      let actual = #(result, collect_log(log))
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Nil), [
          Opened(None, "publish", None),
          Opened(Some("publish"), "process", None),
          Closed("process", True),
          Closed("publish", True),
        ]),
      )
      |> or_fail_with("Expected private content to stay out of message spans")
    }),
    it(
      "nest a helper below its spawning operation and close in reverse order",
      fn() {
        // Arrange
        let log = new_subject()
        let root = root_context(recording(log), create_secrets(), MetadataOnly)
        // Act
        let result =
          trace_work(root, AgentRun("lead"), None, fn(parent) {
            use tool <- trace_work(parent, ToolExecution("delegate"), None)
            use helper <- trace_work(tool, AgentRun("helper"), None)
            use _ <- trace_work(helper, ModelCall(model()), None)
            Ok("private reply")
          })
        let actual = #(result, collect_log(log))
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok("private reply"), [
            Opened(None, "invoke_agent lead", None),
            Opened(Some("invoke_agent lead"), "execute_tool delegate", None),
            Opened(Some("execute_tool delegate"), "invoke_agent helper", None),
            Opened(Some("invoke_agent helper"), "chat sample", None),
            Closed("chat sample", True),
            Closed("invoke_agent helper", True),
            Closed("execute_tool delegate", True),
            Closed("invoke_agent lead", True),
          ]),
        )
        |> or_fail_with(
          "Expected each span to use its immediate parent and close after its child",
        )
      },
    ),
    it("suppress even checked content when capture is disabled", fn() {
      // Arrange
      let log = new_subject()
      let root =
        root_context(
          recording(log),
          add_text(create_secrets(), "token"),
          MetadataOnly,
        )
      let assert Ok(CheckedText(text)) =
        create_checked_text(agent(name: "author"), "private")
      // Act
      let result =
        trace_work(root, ToolExecution("token"), Some(text), fn(_) {
          Error("unreviewed draft")
        })
      let actual = #(result, collect_log(log))
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error("unreviewed draft"), [
          Opened(None, "execute_tool [secret]", None),
          Closed("execute_tool [secret]", False),
        ]),
      )
      |> or_fail_with(
        "Expected sanitized operation metadata and no private content or error",
      )
    }),
    it("sanitize checked text before capture", fn() {
      // Arrange
      let log = new_subject()
      let root =
        root_context(
          recording(log),
          add_text(create_secrets(), "token"),
          CheckedContent,
        )
      let assert Ok(CheckedText(text)) =
        create_checked_text(agent(name: "author"), "approved token")
      // Act
      let assert Ok(Nil) =
        trace_work(root, AgentRun("helper"), Some(text), fn(_) { Ok(Nil) })
      let actual = collect_log(log)
      // Assert
      actual
      |> should
      |> be_equal([
        Opened(None, "invoke_agent helper", Some("approved [secret]")),
        Closed("invoke_agent helper", True),
      ])
      |> or_fail_with(
        "Expected checked content to pass through the secret filter",
      )
    }),
    it("finish a crashed span without exporting the exception", fn() {
      // Arrange
      let log = new_subject()
      let root = root_context(recording(log), create_secrets(), CheckedContent)
      // Act
      let _worker =
        spawn_unlinked(fn() {
          let _result =
            trace_work(root, AgentRun("test"), None, fn(_) {
              panic as "unreviewed draft"
            })
          Nil
        })
      let actual = #(receive_forever(log), receive_forever(log))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Opened(None, "invoke_agent test", None),
        Closed("invoke_agent test", False),
      ))
      |> or_fail_with("Expected a private crash to close the active span")
    }),

    it("redact exported attributes alongside the operation name", fn() {
      // Arrange
      let log = new_subject()
      let adapter =
        Exporter(fn(_, span, _) { send(log, span) }, fn(_, _) { Nil })
      let root =
        root_context(adapter, add_text(create_secrets(), "token"), MetadataOnly)
      // Act
      let assert Ok(Nil) =
        trace_work(root, ToolExecution("lookup-token"), None, fn(_) { Ok(Nil) })
      let actual = receive_forever(log)
      // Assert
      actual
      |> should
      |> be_equal(build_span(ToolExecution("lookup-[secret]")))
      |> or_fail_with(
        "Expected secret replacement in the tool attribute and span name",
      )
    }),

    it("name an agent run by its operation and agent", fn() {
      // Act
      let actual = build_span(AgentRun("researcher"))

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "invoke_agent researcher",
        from_list([
          #("gen_ai.operation.name", Label("invoke_agent")),
          #("gen_ai.agent.name", Label("researcher")),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to name an agent run by its operation and agent",
      )
    }),
    it("use only the operation when the agent has no name", fn() {
      // Act
      let actual = build_span(AgentRun(""))

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "invoke_agent",
        from_list([#("gen_ai.operation.name", Label("invoke_agent"))]),
      ))
      |> or_fail_with(
        "Expected the operation to use only the operation when the agent has no name",
      )
    }),
    it("name a tool by its registered name", fn() {
      // Act
      let actual = build_span(ToolExecution("search"))

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "execute_tool search",
        from_list([
          #("gen_ai.operation.name", Label("execute_tool")),
          #("gen_ai.tool.name", Label("search")),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to name a tool by its registered name",
      )
    }),
    it(
      "keep private model options and unreported measurements out of a span",
      fn() {
        // Act
        let actual = build_span(ModelCall(model()))

        // Assert
        actual
        |> should
        |> be_equal(SpanDescription(
          "v0.1.0",
          "chat sample",
          from_list([
            #("gen_ai.operation.name", Label("chat")),
            #("gen_ai.request.model", Label("sample")),
            #("gen_ai.provider.name", Label("demo")),
          ]),
        ))
        |> or_fail_with(
          "Expected the operation to keep private model options and unreported measurements out of a span",
        )
      },
    ),
    it("count cache reads and writes once and keep integer cost exact", fn() {
      // Arrange
      let usage = Usage(10, 6, 3, 8, 1, 0)

      // Act
      let actual =
        span_metadata(
          model(),
          RunId(nil),
          usage,
          microdollars(9_007_199_254_740_993),
        )

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "chat sample",
        from_list([
          #("gen_ai.operation.name", Label("chat")),
          #("gen_ai.request.model", Label("sample")),
          #("gen_ai.provider.name", Label("demo")),
          #("dream_agent.run.id", Label("00000000-0000-0000-0000-000000000000")),
          #("dream_agent.agent.path", Label("research")),
          #("gen_ai.usage.input_tokens", Measurement(21)),
          #("gen_ai.usage.output_tokens", Measurement(6)),
          #("gen_ai.usage.cache_read.input_tokens", Measurement(8)),
          #("gen_ai.usage.cache_write.input_tokens", Measurement(3)),
          #("dream_agent.cost.microdollars", Measurement(9_007_199_254_740_993)),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to count cache reads and writes once and keep integer cost exact",
      )
    }),
    it("clear stale cache counts when replacing an observation", fn() {
      // Arrange
      let original =
        build_span(ModelCall(model())) |> set_usage(Usage(10, 6, 3, 8, 1, 0))

      // Act
      let actual = set_usage(original, Usage(11, 0, 0, 0, 1, 0))

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "chat sample",
        from_list([
          #("gen_ai.operation.name", Label("chat")),
          #("gen_ai.request.model", Label("sample")),
          #("gen_ai.provider.name", Label("demo")),
          #("gen_ai.usage.input_tokens", Measurement(11)),
          #("gen_ai.usage.output_tokens", Measurement(0)),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to clear stale cache counts when replacing an observation",
      )
    }),
    it("distinguish a measured free call from an unpriced call", fn() {
      // Arrange
      let original = build_span(ModelCall(model())) |> set_cost(microdollars(4))

      // Act
      let actual = set_cost(original, microdollars(0))

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "chat sample",
        from_list([
          #("gen_ai.operation.name", Label("chat")),
          #("gen_ai.request.model", Label("sample")),
          #("gen_ai.provider.name", Label("demo")),
          #("dream_agent.cost.microdollars", Measurement(0)),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to distinguish a measured free call from an unpriced call",
      )
    }),
    it("replace both run attributes without changing the operation name", fn() {
      // Arrange
      let original =
        build_span(AgentRun("child")) |> set_run(RunId(max), path: "parent")

      // Act
      let actual = set_run(original, RunId(nil), path: "parent/child")

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "invoke_agent child",
        from_list([
          #("gen_ai.operation.name", Label("invoke_agent")),
          #("gen_ai.agent.name", Label("child")),
          #("dream_agent.run.id", Label("00000000-0000-0000-0000-000000000000")),
          #("dream_agent.agent.path", Label("parent/child")),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to replace both run attributes without changing the operation name",
      )
    }),
  ])
}

fn model() -> Model {
  Model("demo", "sample", ModelOptions([#("private", string("secret"))]))
}

fn recording(log: Subject(Log)) -> Exporter(String) {
  Exporter(
    fn(parent, span, text) {
      send(log, Opened(parent, span.name, text))
      span.name
    },
    fn(handle, ok) { send(log, Closed(handle, ok)) },
  )
}

fn collect_log(log: Subject(Log)) -> List(Log) {
  send(log, End)
  read_log(log)
}

fn read_log(log: Subject(Log)) -> List(Log) {
  case receive_forever(log) {
    End -> []
    value -> [value, ..read_log(log)]
  }
}
