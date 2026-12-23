//// Check the versioned descriptions a harness hands to its own exporter.

import dream_agent/identity.{RunId}
import dream_agent/money.{microdollars}
import dream_agent/provider.{type Model, Model, ModelOptions}
import dream_agent/trace.{
  AgentRun, Label, Measurement, ModelCall, SpanDescription, ToolExecution,
  build_span, set_cost, set_run, set_usage,
}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dict.{from_list}
import gleam/json.{string}
import snippets/span_metadata.{span_metadata}

pub fn tests() -> TestSuite {
  describe("OpenTelemetry GenAI span metadata", [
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
