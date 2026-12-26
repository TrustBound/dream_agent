//// Pure agent definitions and managed inputs.

import dream_access.{
  Action, Actor, Allow, Deny, ForPerson, Principal, allow, anyone,
  authorize_action, create_agent_ref, permission, rules, through,
}
import dream_agent/agent.{
  type Agent, type ModelDefinition, ModelDefinition, add_handoff, add_tool,
  agent, create_binding, find_binding, format_input, get_agent, get_agent_ref,
  get_name, input, instructions, model, output, parse_output, validate_agent,
}
import dream_agent/error.{AgentError}
import dream_agent/execution.{StartCommand}
import dream_agent/failure.{
  DuplicateChoice, InvalidAgentField, InvalidAgentFile, MalformedAgentHeader,
  MalformedJson, MissingExecution, MissingFileModel, MissingFileTools,
  SchemaFault,
}
import dream_agent/memory.{Store}
import dream_agent/outcome.{
  AmbiguousAgent, AnswerInvalid, ConfigInvalid, UnknownAgent,
}
import dream_agent/provider.{
  type Model, type ToolDefinition, Model, ModelOptions,
}
import dream_agent/schema.{enum_schema, integer_schema, string_schema}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, type ToolOutput, get_definition, tool,
}
import dream_agent/topic.{Completion, get_source}
import dream_errors.{Conflict, Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dict.{from_list, new}
import gleam/json.{UnexpectedEndOfInput, to_string}
import gleam/list.{try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map}
import snippets/answer.{answer}
import snippets/assistant.{assistant}
import snippets/calculator.{calculator}
import snippets/completion_channel.{completion_channel}
import snippets/draw_agent.{draw_agent}
import snippets/echo_tool.{echo_tool}
import snippets/equipped.{equipped}
import snippets/inspect_definition.{inspect_definition}
import snippets/offer_memory.{offer_memory}
import snippets/question.{question}
import snippets/registration.{registration}
import snippets/resolve_agent.{resolve_agent}
import snippets/reviewer_file.{reviewer}
import snippets/standalone.{standalone}
import snippets/typed_memory.{notes}

type Operation {
  Read
}

pub fn tests() -> TestSuite {
  describe("Pure agent definitions and managed inputs", [
    it("bind a file to the offered tools without invoking them", fn() {
      // Arrange
      let file =
        "---\nname: reviewer\ndescription: Check orders\nmodel: small\ntools: lookup\nmax_turns: 7\n---\nReview.\n"
      let models = from_list([#("small", example_model())])
      let offered =
        from_list([#("lookup", echo_tool()), #("unused", echo_tool())])
      // Act
      let assert Ok(loaded) = reviewer(fn(_) { Ok(file) }, models, offered)
      let assert Ok(definition) = validate_agent(loaded.definition)
      let actual = #(
        definition.name,
        loaded.description,
        definition.model,
        describe_plan(definition),
        loaded.max_turns,
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        "reviewer",
        "Check orders",
        example_model(),
        #(["Review.\n"], ["greet"]),
        Some(7),
      ))
      |> or_fail_with("Retain the declaration and only its approved tool")
    }),
    it("leave absent turn settings and tools unset", fn() {
      // Arrange
      let file =
        "---\nname: reviewer\ndescription: Check orders\nmodel: small\n---\nReview."
      let models = from_list([#("small", example_model())])
      // Act
      let assert Ok(loaded) =
        reviewer(
          fn(_) { Ok(file) },
          models,
          from_list([#("unused", echo_tool())]),
        )
      let assert Ok(definition) = validate_agent(loaded.definition)
      let actual = #(names(definition.tools), loaded.max_turns)
      // Assert
      actual
      |> should
      |> be_equal(#([], None))
      |> or_fail_with("Omitted tools never mean all tools")
    }),
    it("identify all unoffered tool aliases and unmatched models", fn() {
      // Arrange
      let file =
        "---\nname: reviewer\ndescription: Check orders\nmodel: small\ntools: missing lookup write\n---\nReview."
      let models = from_list([#("small", example_model())])
      let offered = from_list([#("lookup", echo_tool())])
      // Act
      let actual = #(
        reviewer(fn(_) { Ok(file) }, models, offered),
        reviewer(fn(_) { Ok(file) }, new(), offered),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        file_problem(MissingFileTools(["missing", "write"])),
        file_problem(MissingFileModel("small")),
      ))
      |> or_fail_with("Do not return partially bound definitions")
    }),
    it("reject invalid fields with the logical file reference", fn() {
      // Arrange
      let header =
        "---\nname: reviewer\ndescription: Check orders\nmodel: small\n"
      let models = from_list([#("small", example_model())])
      let texts = [
        "private",
        header <> "model: private\n---\n",
        "---\nname: ' '\n---\n",
        header <> "max_turns: true\n---\n",
        header <> "tools: 4\n---\n",
      ]
      // Act
      let actual =
        list.map(texts, fn(text) { reviewer(fn(_) { Ok(text) }, models, new()) })
      // Assert
      actual
      |> should
      |> be_equal([
        file_problem(MalformedAgentHeader),
        file_problem(MalformedAgentHeader),
        file_problem(InvalidAgentField("name")),
        file_problem(InvalidAgentField("max_turns")),
        file_problem(InvalidAgentField("tools")),
      ])
      |> or_fail_with("Do not include the file body in diagnostics")
    }),
    it("draw a model without evaluating its prompt or tool handler", fn() {
      // Arrange
      let check =
        tool(
          name: "check",
          description: "private tool",
          input: string_schema(),
          run: unexpected_handler,
        )
      let subject: Agent(Nil, String, String) =
        agent(name: "desk-1.0_A")
        |> model(example_model())
        |> instructions("private text")
        |> input(unexpected_input)
        |> add_tool(check)
      // Act
      let actual = draw_agent(subject)
      // Assert
      actual
      |> should
      |> be_equal("flowchart TD\n  n0[\"desk-1.0_A\"]")
      |> or_fail_with(
        "Expected the diagram to draw a model without evaluating its prompt or tool handler",
      )
    }),
    it("preserve the identity of two handoffs with the same name", fn() {
      // Arrange
      let desk = agent(name: "same")
      let subject =
        desk
        |> add_handoff(to: desk, description: "private")
        |> add_handoff(to: desk, description: "also private")
      // Act
      let actual = draw_agent(subject)
      // Assert
      actual
      |> should
      |> be_equal(
        "flowchart TD\n  n0[\"same\"]\n  n1[\"same\"]\n  n0 -.->|handoff| n1\n  n2[\"same\"]\n  n0 -.->|handoff| n2",
      )
      |> or_fail_with(
        "Expected the diagram to preserve the identity of two handoffs with the same name",
      )
    }),
    it("keep an empty display name visually blank", fn() {
      // Arrange
      let subject = agent(name: "")
      // Act
      let actual = draw_agent(subject)
      // Assert
      actual
      |> should
      |> be_equal("flowchart TD\n  n0[\"#8203;\"]")
      |> or_fail_with(
        "Expected the diagram to keep an empty display name visually blank",
      )
    }),
    it("escape control syntax and Unicode without exposing a directive", fn() {
      // Arrange
      let subject = agent(name: "\"]\n%%{init}%% <tag>& #34; ☀😀")
      // Act
      let actual = draw_agent(subject)
      // Assert
      actual
      |> should
      |> be_equal(
        "flowchart TD\n  n0[\"#34;#93;#10;#37;#37;#123;init#125;#37;#37; #60;tag#62;#38; #35;34#59; #9728;#128512;\"]",
      )
      |> or_fail_with(
        "Expected the diagram to escape control syntax and Unicode without exposing a directive",
      )
    }),

    it("follow the original reference after an agent rename", fn() {
      // Arrange
      let subject: Agent(Nil, String, String) = agent(name: "incidents")
      let producer = create_binding(subject, reference: create_agent_ref(nil))
      let previous =
        agent(name: "triage")
        |> create_binding(reference: create_agent_ref(nil))

      // Act
      let actual = get_source(completion_channel(producer))

      // Assert
      actual
      |> should
      |> be_equal(get_source(completion_channel(previous)))
      |> or_fail_with(
        "Renaming an agent must retain its completion subscription",
      )
    }),
    it("separate different producers using the same display name", fn() {
      // Arrange
      let subject: Agent(Nil, String, String) = agent(name: "incidents")
      let producer = create_binding(subject, reference: create_agent_ref(nil))
      let replacement =
        create_binding(subject, reference: create_agent_ref(max))

      // Act
      let actual = #(
        get_source(completion_channel(producer)),
        get_source(completion_channel(replacement)),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Completion(create_agent_ref(nil)),
        Completion(create_agent_ref(max)),
      ))
      |> or_fail_with("Name reuse must not substitute the producer")
    }),
    it("name a standalone agent without a principal", fn() {
      // Act
      let actual = standalone()

      // Assert
      actual
      |> should
      |> be_equal("helper")
      |> or_fail_with(
        "Expected the operation to name a standalone agent without a principal",
      )
    }),
    it("retain the current principal in a managed start", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "helper")
      let actor = Principal("lee", "company", ["reviewer"])
      let command =
        StartCommand(
          agent: create_binding(definition, reference: create_agent_ref(nil)),
          input: "look up order",
          by: actor,
        )

      // Act
      let actual = command.by

      // Assert
      actual
      |> should
      |> be_equal(Principal("lee", "company", ["reviewer"]))
      |> or_fail_with(
        "Expected the operation to retain the current principal in a managed start",
      )
    }),
    it("keep a typed input and definition in a managed command", fn() {
      // Arrange
      let definition: Agent(Nil, Int, Int) = agent(name: "counter")
      let command =
        StartCommand(
          agent: create_binding(definition, reference: create_agent_ref(nil)),
          input: 123,
          by: Principal("svc", "lab", []),
        )

      // Act
      let actual = #(get_name(get_agent(command.agent)), command.input)

      // Assert
      actual
      |> should
      |> be_equal(#("counter", 123))
      |> or_fail_with(
        "Expected the operation to keep a typed input and definition in a managed command",
      )
    }),
    it("use the registered reference in a delegated path and rule", fn() {
      // Arrange
      let person = Principal("lee", "lab", [])
      let key = create_agent_ref(nil)

      // Act
      let actual = registration(nil, by: person)

      // Assert
      actual
      |> should
      |> be_equal(#(through(anyone(), key), Actor(ForPerson(person), [key])))
      |> or_fail_with(
        "Expected the operation to use the registered reference in a delegated path and rule",
      )
    }),
    it("find the correct definition among repeated display names", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let other = create_binding(definition, reference: create_agent_ref(max))

      // Act
      let actual = find_binding(key, in: [other, support])

      // Assert
      actual
      |> should
      |> be_equal(Ok(support))
      |> or_fail_with(
        "Expected the operation to find the correct definition among repeated display names",
      )
    }),
    it("resolve the current label for an existing identity", fn() {
      // Arrange
      let key = create_agent_ref(nil)
      let renamed = create_binding(agent(name: "Orders"), reference: key)

      // Act
      let actual = resolve_agent(key, in: [renamed])

      // Assert
      actual
      |> should
      |> be_equal(Ok("Orders"))
      |> or_fail_with(
        "Expected the operation to resolve the current label for an existing identity",
      )
    }),
    it("fail when the trusted registry is empty", fn() {
      // Arrange
      let key = create_agent_ref(nil)

      // Act
      let actual = find_binding(key, in: [])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("Unknown agent", AgentError(None, None, UnknownAgent(key)))),
      )
      |> or_fail_with(
        "Expected the operation to fail when the trusted registry is empty",
      )
    }),
    it("refuse a retired identity even when the label was reused", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let retired = create_agent_ref(max)

      // Act
      let actual = find_binding(retired, in: [support])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Unknown agent",
          AgentError(None, None, UnknownAgent(retired)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a retired identity even when the label was reused",
      )
    }),
    it("reject an ambiguous registration without choosing by list order", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let other = create_binding(agent(name: "Another"), reference: key)

      // Act
      let actual = find_binding(key, in: [support, other])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Ambiguous agent registration",
          AgentError(None, None, AmbiguousAgent(key)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an ambiguous registration without choosing by list order",
      )
    }),
    it("preserve delegated permission across a display name change", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let person = Principal("lee", "lab", [])
      let policy =
        rules()
        |> allow(anyone(), to: permission(Read))
        |> allow(
          through(anyone(), get_agent_ref(support)),
          to: permission(Read),
        )
      let renamed = create_binding(agent(name: "Orders"), reference: key)
      let actor = Actor(ForPerson(person), [get_agent_ref(renamed)])

      // Act
      let actual = authorize_action(policy, actor, Action(Read, "lab", None))

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "Expected the operation to preserve delegated permission across a display name change",
      )
    }),
    it(
      "withhold delegated permission from a different identity with the same name",
      fn() {
        // Arrange
        let definition: Agent(Nil, String, String) = agent(name: "Support")
        let key = create_agent_ref(nil)
        let support = create_binding(definition, reference: key)
        let person = Principal("lee", "lab", [])
        let policy =
          rules()
          |> allow(anyone(), to: permission(Read))
          |> allow(
            through(anyone(), get_agent_ref(support)),
            to: permission(Read),
          )
        let replacement =
          create_binding(definition, reference: create_agent_ref(max))
        let actor = Actor(ForPerson(person), [get_agent_ref(replacement)])

        // Act
        let actual = authorize_action(policy, actor, Action(Read, "lab", None))

        // Assert
        actual
        |> should
        |> be_equal(Deny(
          "Add an allow rule with through for this agent and operation.",
        ))
        |> or_fail_with(
          "Expected the operation to withhold delegated permission from a different identity with the same name",
        )
      },
    ),
    it("reject a delegation through an extra unapproved agent", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let person = Principal("lee", "lab", [])
      let policy =
        rules()
        |> allow(anyone(), to: permission(Read))
        |> allow(
          through(anyone(), get_agent_ref(support)),
          to: permission(Read),
        )
      let actor = Actor(ForPerson(person), [key, create_agent_ref(max)])

      // Act
      let actual = authorize_action(policy, actor, Action(Read, "lab", None))

      // Assert
      actual
      |> should
      |> be_equal(Deny(
        "Add an allow rule with through for this agent and operation.",
      ))
      |> or_fail_with(
        "Expected the operation to reject a delegation through an extra unapproved agent",
      )
    }),
    it("reject an agent without a model or stage", fn() {
      // Act
      let actual = validate_agent(agent(name: "empty"))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Agent needs a model or a stage",
          AgentError(None, Some("empty"), ConfigInvalid(MissingExecution)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an agent without a model or stage",
      )
    }),
    it("require an executable definition before formatting input", fn() {
      // Arrange
      let definition = agent(name: "empty") |> input(unexpected_input)

      // Act
      let actual = format_input(definition, "ignored")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Agent needs a model or a stage",
          AgentError(None, Some("empty"), ConfigInvalid(MissingExecution)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to require an executable definition before formatting input",
      )
    }),
    it("require an executable definition before reading output", fn() {
      // Arrange
      let definition = agent(name: "empty") |> output(integer_schema())

      // Act
      let actual = parse_output(definition, "17")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Agent needs a model or a stage",
          AgentError(None, Some("empty"), ConfigInvalid(MissingExecution)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to require an executable definition before reading output",
      )
    }),
    it("describe a text model without running a provider", fn() {
      // Act
      let actual = validate_agent(assistant())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelDefinition(
          "translator",
          example_model(),
          ["Translate the given sentence."],
          [],
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to describe a text model without running a provider",
      )
    }),
    it("preserve the complete text input", fn() {
      // Act
      let actual = question(assistant(), "  hello\n🌱  ")

      // Assert
      actual
      |> should
      |> be_equal(Ok("  hello\n🌱  "))
      |> or_fail_with(
        "Expected the operation to preserve the complete text input",
      )
    }),
    it("return raw text without requiring a JSON string", fn() {
      // Act
      let actual = answer(assistant(), "  hello\n🌱  ")

      // Assert
      actual
      |> should
      |> be_equal(Ok("  hello\n🌱  "))
      |> or_fail_with(
        "Expected the operation to return raw text without requiring a JSON string",
      )
    }),
    it("render a typed application value as a question", fn() {
      // Act
      let actual = question(calculator(example_model()), 21)

      // Assert
      actual
      |> should
      |> be_equal(Ok("Double 21"))
      |> or_fail_with(
        "Expected the operation to render a typed application value as a question",
      )
    }),
    it("read the declared structured output", fn() {
      // Act
      let actual = answer(calculator(example_model()), "42")

      // Assert
      actual
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with(
        "Expected the operation to read the declared structured output",
      )
    }),
    it("retain malformed JSON details for a structured answer", fn() {
      // Act
      let actual = parse_output(calculator(example_model()), "{")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([], MalformedJson(UnexpectedEndOfInput))),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain malformed JSON details for a structured answer",
      )
    }),
    it("inspect the output schema without invoking the input formatter", fn() {
      // Arrange
      let definition = calculator(example_model()) |> input(unexpected_input)

      // Act
      let actual = map(validate_agent(definition), answer_schema)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some("{\"type\":\"integer\"}")))
      |> or_fail_with(
        "Expected the operation to inspect the output schema without invoking the input formatter",
      )
    }),
    it("preserve an explicit text description when changing the model", fn() {
      // Arrange
      let definition =
        assistant()
        |> input(describe_person)
        |> model(Model("example", "other", ModelOptions([])))

      // Act
      let actual = format_input(definition, "Lee")

      // Assert
      actual
      |> should
      |> be_equal(Ok("For Lee"))
      |> or_fail_with(
        "Expected the operation to preserve an explicit text description when changing the model",
      )
    }),
    it("preserve an explicit JSON text reader when changing the model", fn() {
      // Arrange
      let definition =
        assistant() |> output(string_schema()) |> model(example_model())

      // Act
      let actual = parse_output(definition, "\"Lee\"")

      // Assert
      actual
      |> should
      |> be_equal(Ok("Lee"))
      |> or_fail_with(
        "Expected the operation to preserve an explicit JSON text reader when changing the model",
      )
    }),
    it("fail validation on an invalid answer schema", fn() {
      // Arrange
      let definition =
        assistant() |> output(enum_schema(#("go", True), [#("go", False)]))

      // Act
      let actual = validate_agent(definition)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("go"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to fail validation on an invalid answer schema",
      )
    }),
    it("fail validation on a malformed tool declaration", fn() {
      // Arrange
      let invalid =
        tool(
          name: "invalid",
          description: "Invalid",
          input: enum_schema(#("go", True), [#("go", False)]),
          run: unexpected_handler,
        )
      let definition = assistant() |> add_tool(invalid)

      // Act
      let actual = validate_agent(definition)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("go"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to fail validation on a malformed tool declaration",
      )
    }),
    it("offer the store tools in order without invoking memory handlers", fn() {
      // Arrange
      let read =
        tool(
          name: "find_notes",
          description: "Read",
          input: string_schema(),
          run: unexpected_handler,
        )
      let write =
        tool(
          name: "save_note",
          description: "Save",
          input: integer_schema(),
          run: unexpected_handler,
        )
      let store =
        Store(
          fn(_, _) { panic as "read" },
          fn(_, _, _) { panic as "save" },
          fn(_, _) { panic as "forget" },
          fn() { [read, write] },
        )
      let collection = notes(store)
      // Act
      let actual =
        assistant()
        |> offer_memory(collection)
        |> validate_agent
        |> map(describe_plan)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(["Translate the given sentence."], ["find_notes", "save_note"])),
      )
      |> or_fail_with("Expected both typed tools without any store call")
    }),
    it("retain the order of tools with different input types", fn() {
      // Arrange
      let first =
        tool(
          name: "z",
          description: "First",
          input: integer_schema(),
          run: unexpected_handler,
        )
      let second =
        tool(
          name: "a",
          description: "Second",
          input: string_schema(),
          run: unexpected_handler,
        )
      let definition = assistant() |> add_tool(first)

      // Act
      let actual =
        map(try_map(equipped(definition, second), get_definition), names)

      // Assert
      actual
      |> should
      |> be_equal(Ok(["z", "a"]))
      |> or_fail_with(
        "Expected the operation to retain the order of tools with different input types",
      )
    }),
    it(
      "inspect ordered instructions and tools without calling the handlers",
      fn() {
        // Arrange
        let first =
          tool(
            name: "z",
            description: "First",
            input: integer_schema(),
            run: unexpected_handler,
          )
        let second =
          tool(
            name: "a",
            description: "Second",
            input: string_schema(),
            run: unexpected_handler,
          )
        let definition = assistant() |> add_tool(first)
        let combined = definition |> instructions("Second.") |> add_tool(second)

        // Act
        let actual = map(validate_agent(combined), describe_plan)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(#(["Translate the given sentence.", "Second."], ["z", "a"])),
        )
        |> or_fail_with(
          "Expected the operation to inspect ordered instructions and tools without calling the handlers",
        )
      },
    ),
    it("inspect the same typed model through a managed binding", fn() {
      // Arrange
      let definition = calculator(example_model())
      let expected = validate_agent(definition)
      let binding = create_binding(definition, reference: create_agent_ref(nil))

      // Act
      let actual = inspect_definition(binding)

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Expected the operation to inspect the same typed model through a managed binding",
      )
    }),
    it("keep executable type information across a managed start", fn() {
      // Arrange
      let binding =
        create_binding(
          calculator(example_model()),
          reference: create_agent_ref(nil),
        )
      let command = StartCommand(binding, 0, Principal("lee", "lab", []))

      // Act
      let actual = format_input(get_agent(command.agent), command.input)

      // Assert
      actual
      |> should
      |> be_equal(Ok("Double 0"))
      |> or_fail_with(
        "Expected the operation to keep executable type information across a managed start",
      )
    }),
  ])
}

fn example_model() -> Model {
  Model("example", "small", ModelOptions([]))
}

fn unexpected_input(_input: String) -> String {
  panic as "Inspection must not format a prompt"
}

fn describe_person(name: String) -> String {
  "For " <> name
}

fn unexpected_handler(
  _input: input,
  _call: ToolCall,
  _services: Nil,
) -> Result(ToolOutput, ToolFailure) {
  panic as "Inspection must not run a tool"
}

fn answer_schema(definition: ModelDefinition) -> Option(String) {
  option.map(definition.output, to_string)
}

fn tool_name(definition: ToolDefinition) -> String {
  definition.name
}

fn names(tools: List(ToolDefinition)) -> List(String) {
  list.map(tools, tool_name)
}

fn describe_plan(definition: ModelDefinition) -> #(List(String), List(String)) {
  #(definition.instructions, names(definition.tools))
}

fn file_problem(fault) {
  Error(Invalid(
    "Invalid agent file",
    AgentError(None, None, ConfigInvalid(InvalidAgentFile("reviewer", fault))),
  ))
}
