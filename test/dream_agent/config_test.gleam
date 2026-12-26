//// Exercise the actual typed storage and turn paths in independent registries.

import dream_access.{
  Actor, ForPerson, Principal, allow, anyone, create_agent_ref, permission,
  rules,
}
import dream_agent/access.{ResumeRun}
import dream_agent/agent.{
  type AgentBinding, add_tool, agent, create_binding, get_completion_topic,
  instructions, model,
}
import dream_agent/authorization.{
  AccessDenied, Applied, Current, Inactive, ManagedStore, run_authorized,
}
import dream_agent/config.{
  type Definition, type Pin, type Registration, type Registry, Branch, Codec,
  Definition, Pin, StoredInput, StoredOutput, add_agent, add_child,
  add_historical_agent, add_provider, add_registration, create_config,
  create_registration, deserialize_output, find_active_pin, find_subscribers,
  restore_state, serialize_input, validate_config,
}
import dream_agent/error.{AgentError}
import dream_agent/execution.{
  type Run, FinishedStep, ForkStore, ForkWrite, ReaderId, Run, RunAudience,
  SharedOrder, create_fork, fork_request,
}
import dream_agent/failure.{
  DuplicateAgentName, DuplicateProvider, MissingExecution,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{
  type RunStatus, AmbiguousAgent, Automatic, Cancelled, Completed, ConfigInvalid,
  DefinitionUnavailable, Finished, JsonOutput, OutputPending, ProviderTurn,
  Ready, RunFinished, Running, StoredInputInvalid, StoredOutputInvalid,
  TextOutput, UnknownAgent, UnknownProvider, UserMessageStep, Waiting,
}
import dream_agent/provider.{type Model, Model, ModelOptions}
import dream_agent/topic.{
  type Publication, MessageId, Named, ProducerSource, Publication, build_message,
  create_text_topic, get_source, serialize_publication,
}
import dream_agent/turn.{
  type State, NeedModel, Produced, apply_reply, create_reply, get_plan,
  get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{Conflict, Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{type Uuid, max, nil, v5}
import gleam/dynamic/decode.{DecodeError, success}
import gleam/int.{to_string}
import gleam/json.{UnableToDecode, UnexpectedEndOfInput}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/result
import snippets/adapter.{adapter}
import snippets/calculator.{calculator}
import snippets/completion_input.{prepare_completion}
import snippets/current_pin.{current_pin}
import snippets/echo_tool.{echo_tool}
import snippets/mapped_turn.{mapped_turn}
import snippets/persist_text.{persist_text}
import snippets/pinned_tools.{pinned_tools}
import snippets/read_text.{read_text}
import snippets/read_typed_output.{read_typed_output}
import snippets/recover_turn.{recover_turn}
import snippets/register_tree.{register_tree}
import snippets/registered.{registered, text_definition}
import snippets/registered_delivery.{listen, prepare_delivery, recipients}
import snippets/registered_provider.{registered_provider}

pub fn tests() -> TestSuite {
  describe("Versioned registrations", [
    it(
      "read a retained producer with its original codec on completion delivery",
      fn() {
        // Arrange
        let #(first, second) = delivery_bindings()
        let source = Branch(first, text_definition(DefinitionVersion("old")))
        let listener =
          Branch(second, text_definition(DefinitionVersion("next")))
        let stored =
          StoredOutput(
            Pin(create_agent_ref(nil), DefinitionVersion("old")),
            "\"triage\"",
          )
        let registry = delivery_registry()

        // Act
        let actual = prepare_completion(stored, source, listener, registry)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(StoredInput(
            Pin(create_agent_ref(max), DefinitionVersion("next")),
            "\"triage\"",
          )),
        )
        |> or_fail_with(
          "Expected to read a retained producer with its original codec",
        )
      },
    ),

    it("refuse a substituted producer on completion delivery", fn() {
      // Arrange
      let #(first, second) = delivery_bindings()
      let source = Branch(first, text_definition(DefinitionVersion("old")))
      let listener = Branch(second, text_definition(DefinitionVersion("next")))
      let stored =
        StoredOutput(
          Pin(create_agent_ref(nil), DefinitionVersion("old")),
          "\"triage\"",
        )
      let registry = delivery_registry()

      // Act
      let actual =
        prepare_completion(
          stored,
          Branch(binding("other", nil), source.definition),
          listener,
          registry,
        )

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("Expected to refuse a substituted producer")
    }),

    it("refuse a substituted recipient on completion delivery", fn() {
      // Arrange
      let #(first, second) = delivery_bindings()
      let source = Branch(first, text_definition(DefinitionVersion("old")))
      let listener = Branch(second, text_definition(DefinitionVersion("next")))
      let stored =
        StoredOutput(
          Pin(create_agent_ref(nil), DefinitionVersion("old")),
          "\"triage\"",
        )
      let registry = delivery_registry()

      // Act
      let actual =
        prepare_completion(
          stored,
          source,
          Branch(binding("second", max), listener.definition),
          registry,
        )

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("Expected to refuse a substituted recipient")
    }),

    it("refuse a historical recipient on completion delivery", fn() {
      // Arrange
      let #(first, second) = delivery_bindings()
      let source = Branch(first, text_definition(DefinitionVersion("old")))
      let listener =
        Branch(second, text_definition(DefinitionVersion("former listener")))
      let stored =
        StoredOutput(
          Pin(create_agent_ref(nil), DefinitionVersion("old")),
          "\"triage\"",
        )
      let registry = delivery_registry()

      // Act
      let actual = prepare_completion(stored, source, listener, registry)

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("Expected to refuse a historical recipient")
    }),

    it(
      "refuse a current listener with another version on completion delivery",
      fn() {
        // Arrange
        let #(first, second) = delivery_bindings()
        let source = Branch(first, text_definition(DefinitionVersion("old")))
        let listener =
          Branch(second, text_definition(DefinitionVersion("next")))
        let stored =
          StoredOutput(
            Pin(create_agent_ref(nil), DefinitionVersion("old")),
            "\"triage\"",
          )
        let registry = delivery_registry()

        // Act
        let actual =
          prepare_completion(
            stored,
            source,
            Branch(
              listener.agent,
              text_definition(DefinitionVersion("changed")),
            ),
            registry,
          )

        // Assert
        actual
        |> should
        |> be_equal(unavailable())
        |> or_fail_with(
          "Expected to refuse a current listener with another version",
        )
      },
    ),

    it("keep distinct active subscribers to the same source", fn() {
      // Arrange
      let channel =
        create_text_topic(name: "alert", version: DefinitionVersion("wire"))
      let version = DefinitionVersion("active")
      let definition = text_definition(version)
      let assert Ok(registry) =
        create_config()
        |> add_provider(adapter())
        |> add_agent(listen(binding("first", nil), channel), definition:)
        |> add_agent(listen(binding("second", max), channel), definition:)
        |> validate_config

      // Act
      let actual = recipients(publication(), registry)

      // Assert
      actual
      |> should
      |> be_equal([
        Pin(create_agent_ref(nil), version),
        Pin(create_agent_ref(max), version),
      ])
      |> or_fail_with("Expected both independent recipients")
    }),

    it("feed a registered result into another typed stage", fn() {
      // Arrange
      let registry = delivery_registry()
      let message = publication()
      let assert [pin] = recipients(message, registry)
      let assert Ok(stored) = prepare_delivery(message, pin, registry)
      let assert Ok(turn) =
        restore_state(stored, registry, reference: "inbound")
      let assert Ok(Produced(output)) = get_plan(finish(turn, "triage"))
      let assert Ok(reply) =
        deserialize_output(
          output,
          binding("first", nil),
          definition: text_definition(DefinitionVersion("active")),
        )
      let channel = create_text_topic(name: "triaged", version: message.version)
      let assert Named(codec) = get_source(channel)
      let next =
        build_message(channel, reply, id: MessageId(max))
        |> serialize_publication(using: codec)
      let assert [target] = recipients(next, registry)

      // Act
      let actual = prepare_delivery(next, target, registry)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(StoredInput(
          Pin(create_agent_ref(max), DefinitionVersion("next")),
          "\"triage\"",
        )),
      )
      |> or_fail_with("Expected the second stage to receive the first result")
    }),
    it(
      "index the active subscriber once despite a historical and repeated declaration",
      fn() {
        // Arrange
        let registry = delivery_registry()

        // Act
        let actual = recipients(publication(), registry)

        // Assert
        actual
        |> should
        |> be_equal([Pin(create_agent_ref(nil), DefinitionVersion("active"))])
        |> or_fail_with("Expected only the active pin")
      },
    ),
    it("index producer completions independently of named messages", fn() {
      // Arrange
      let registry = delivery_registry()

      // Act
      let actual =
        find_subscribers(ProducerSource(create_agent_ref(nil)), registry)

      // Assert
      actual
      |> should
      |> be_equal([Pin(create_agent_ref(max), DefinitionVersion("next"))])
      |> or_fail_with("Expected the registered completion listener")
    }),
    it("ignore an unregistered message version", fn() {
      // Arrange
      let registry = delivery_registry()
      let message =
        Publication(..publication(), version: DefinitionVersion("unknown"))

      // Act
      let actual = recipients(message, registry)

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no recipient for another version")
    }),

    it("refuse a historical subscriber before parsing untrusted input", fn() {
      // Arrange
      let registry = delivery_registry()
      let message = Publication(..publication(), body: "broken")

      // Act
      let actual =
        prepare_delivery(
          message,
          Pin(create_agent_ref(nil), DefinitionVersion("old")),
          registry,
        )

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("Expected to refuse a historical subscriber")
    }),

    it("refuse a different topic before parsing untrusted input", fn() {
      // Arrange
      let registry = delivery_registry()
      let message = Publication(..publication(), body: "broken")

      // Act
      let actual =
        prepare_delivery(
          message,
          Pin(create_agent_ref(max), DefinitionVersion("next")),
          registry,
        )

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("Expected to refuse a different topic")
    }),

    it("install the root alongside a child with a different input type", fn() {
      // Arrange
      let version = DefinitionVersion("two")
      let config =
        create_config()
        |> register_tree(
          binding("lead", max),
          text_definition(version),
          numbers(),
          digits(),
        )
        |> add_provider(adapter())
      let assert Ok(registry) = validate_config(config)

      // Act
      let actual = current_pin(create_agent_ref(max), registry)

      // Assert
      actual
      |> should
      |> be_equal(Ok(version))
      |> or_fail_with(
        "The root was lost when adding an integer child to a text agent",
      )
    }),
    it("recover the typed input and output of a nested integer agent", fn() {
      // Arrange
      let version = DefinitionVersion("two")
      let config =
        create_config()
        |> register_tree(
          binding("lead", max),
          text_definition(version),
          numbers(),
          digits(),
        )
        |> add_provider(adapter())
      let assert Ok(registry) = validate_config(config)
      let stored = serialize_input(21, numbers(), definition: digits())
      let assert Ok(state) = recover_turn(stored, registry, reference: "child")
      let done = finish(state, "42")

      // Act
      let actual = get_plan(done)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(StoredOutput(stored.pin, "42"))))
      |> or_fail_with("The nested child must retain its integer codecs")
    }),
    it("visit grandchildren and return to pending siblings", fn() {
      // Arrange
      let helper =
        branch("helper", v5(nil, "helper")) |> add_child(branch("leaf", max))
      let sibling = branch("sibling", v5(nil, "sibling"))
      let lead = branch("lead", nil) |> add_child(helper) |> add_child(sibling)
      let assert Ok(registry) =
        create_config()
        |> add_registration(lead)
        |> add_provider(adapter())
        |> validate_config

      // Act
      let actual =
        map([nil, v5(nil, "helper"), max, v5(nil, "sibling")], fn(id) {
          current_pin(create_agent_ref(id), registry)
        })

      // Assert
      actual
      |> should
      |> be_equal(
        map(["lead", "helper", "leaf", "sibling"], fn(name) {
          Ok(DefinitionVersion(name))
        }),
      )
      |> or_fail_with(
        "Every node must resolve through its own stable reference",
      )
    }),
    it("reject a duplicate name across separate branches", fn() {
      // Arrange
      let first = branch("left", nil) |> add_child(branch("leaf", max))
      let second =
        branch("right", v5(nil, "right"))
        |> add_child(branch("leaf", v5(nil, "leaf")))
      let root =
        branch("root", v5(nil, "root")) |> add_child(first) |> add_child(second)
      let config =
        create_config() |> add_provider(adapter()) |> add_registration(root)

      // Act
      let actual = validate_config(config)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Duplicate active agent name",
          AgentError(None, None, ConfigInvalid(DuplicateAgentName("leaf"))),
        )),
      )
      |> or_fail_with(
        "A shared active namespace must reject duplicate leaves across branches",
      )
    }),
    it("reject a renamed child that reuses a standalone reference", fn() {
      // Arrange
      let tree = branch("root", max) |> add_child(branch("renamed", nil))
      let config =
        create_config()
        |> add_provider(adapter())
        |> add_agent(
          binding("existing", nil),
          definition: text_definition(DefinitionVersion("old")),
        )
        |> add_registration(tree)

      // Act
      let actual = validate_config(config)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Ambiguous agent registration",
          AgentError(None, None, AmbiguousAgent(create_agent_ref(nil))),
        )),
      )
      |> or_fail_with(
        "The tree cannot replace an existing registration under a new name",
      )
    }),
    it(
      "keep the current child route when its historical version shares the name",
      fn() {
        // Arrange
        let tree = branch("lead", max) |> add_child(branch("double", nil))
        let assert Ok(registry) =
          create_config()
          |> add_registration(tree)
          |> add_historical_agent(numbers(), definition: digits())
          |> add_provider(adapter())
          |> validate_config

        // Act
        let actual = current_pin(create_agent_ref(nil), registry)

        // Assert
        actual
        |> should
        |> be_equal(Ok(DefinitionVersion("double")))
        |> or_fail_with(
          "Historical registration must preserve the active text version",
        )
      },
    ),
    it("decode a historical result of a child with an older contract", fn() {
      // Arrange
      let tree = branch("lead", max) |> add_child(branch("double", nil))
      let assert Ok(registry) =
        create_config()
        |> add_registration(tree)
        |> add_historical_agent(numbers(), definition: digits())
        |> add_provider(adapter())
        |> validate_config
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("one")),
          Finished(Completed(JsonOutput(json.int(42)))),
        )

      // Act
      let actual = read_typed_output(run, registry, numbers(), digits())

      // Assert
      actual
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with(
        "Historical recovery must retain the integer output contract",
      )
    }),
    it(
      "keep a historical name out of active routing after a tree takes over",
      fn() {
        // Arrange
        let tree =
          branch("root", max)
          |> add_child(branch("double", v5(nil, "replacement")))
        let assert Ok(registry) =
          create_config()
          |> add_historical_agent(numbers(), definition: digits())
          |> add_registration(tree)
          |> add_provider(adapter())
          |> validate_config

        // Act
        let actual = find_active_pin(create_agent_ref(nil), registry)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Failed(
            "Unknown agent",
            AgentError(None, None, UnknownAgent(create_agent_ref(nil))),
          )),
        )
        |> or_fail_with("Only the current child may resolve for new work")
      },
    ),
    it("select only the active version after a rename", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let v2 = DefinitionVersion("two")
      let current = binding("current", nil)
      let previous = binding("previous", nil)
      let assert Ok(registry) =
        registered(current, previous, adapter(), current: v2, prior: v1)

      // Act
      let actual = current_pin(create_agent_ref(nil), registry)

      // Assert
      actual
      |> should
      |> be_equal(Ok(v2))
      |> or_fail_with(
        "Expected the operation to select only the active version after a rename",
      )
    }),
    it("find the adapter supplied after its agent", fn() {
      // Arrange
      let registry = mixed_registry()

      // Act
      let actual = registered_provider(selected(), registry)

      // Assert
      actual
      |> should
      |> be_equal(Ok("example"))
      |> or_fail_with(
        "Expected the operation to find the adapter supplied after its agent",
      )
    }),
    it("look up the exact tools on an earlier definition", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let operation = echo_tool()
      let old =
        agent(name: "same")
        |> model(selected())
        |> add_tool(operation)
        |> create_binding(reference: create_agent_ref(nil))
      let assert Ok(registry) =
        registered(
          binding("same", nil),
          old,
          adapter(),
          current: DefinitionVersion("two"),
          prior: v1,
        )
      let key = Pin(create_agent_ref(nil), v1)

      // Act
      let actual = pinned_tools(key, registry)

      // Assert
      actual
      |> should
      |> be_equal(Ok([operation]))
      |> or_fail_with(
        "Expected the operation to look up the exact tools on an earlier definition",
      )
    }),
    it("keep a retired reference out of new work after name reuse", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let assert Ok(registry) =
        registered(
          binding("same", max),
          binding("same", nil),
          adapter(),
          current: v1,
          prior: v1,
        )

      // Act
      let actual = find_active_pin(create_agent_ref(nil), registry)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Unknown agent",
          AgentError(None, None, UnknownAgent(create_agent_ref(nil))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep a retired reference out of new work after name reuse",
      )
    }),
    it("reject ambiguous active names before dispatch", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let v2 = DefinitionVersion("two")
      let config =
        create_config()
        |> add_provider(adapter())
        |> add_agent(binding("same", nil), definition: text_definition(v1))
      let duplicate =
        config
        |> add_agent(binding("same", max), definition: text_definition(v2))

      // Act
      let actual = validate_config(duplicate)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Duplicate active agent name",
          AgentError(None, None, ConfigInvalid(DuplicateAgentName("same"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject ambiguous active names before dispatch",
      )
    }),
    it("reject two active versions even after a rename", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let v2 = DefinitionVersion("two")
      let config =
        create_config()
        |> add_provider(adapter())
        |> add_agent(binding("same", nil), definition: text_definition(v1))
      let duplicate =
        config
        |> add_agent(binding("other", nil), definition: text_definition(v2))

      // Act
      let actual = validate_config(duplicate)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Ambiguous agent registration",
          AgentError(None, None, AmbiguousAgent(create_agent_ref(nil))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject two active versions even after a rename",
      )
    }),
    it("reject the same version registered as historical and active", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let duplicate =
        create_config()
        |> add_provider(adapter())
        |> add_historical_agent(
          binding("first", nil),
          definition: text_definition(v1),
        )
        |> add_agent(binding("later", nil), definition: text_definition(v1))

      // Act
      let actual = validate_config(duplicate)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Ambiguous agent registration",
          AgentError(None, None, AmbiguousAgent(create_agent_ref(nil))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject the same version registered as historical and active",
      )
    }),
    it(
      "reject duplicate historical registrations without any active version",
      fn() {
        // Arrange
        let v1 = DefinitionVersion("one")
        let duplicate =
          create_config()
          |> add_provider(adapter())
          |> add_historical_agent(
            binding("first", nil),
            definition: text_definition(v1),
          )
          |> add_historical_agent(
            binding("later", nil),
            definition: text_definition(v1),
          )

        // Act
        let actual = validate_config(duplicate)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Conflict(
            "Ambiguous agent registration",
            AgentError(None, None, AmbiguousAgent(create_agent_ref(nil))),
          )),
        )
        |> or_fail_with(
          "Expected the operation to reject duplicate historical registrations without any active version",
        )
      },
    ),
    it("reject duplicate providers before resolving any agents", fn() {
      // Arrange
      let duplicate =
        create_config() |> add_provider(adapter()) |> add_provider(adapter())

      // Act
      let actual = validate_config(duplicate)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Duplicate provider name",
          AgentError(None, None, ConfigInvalid(DuplicateProvider("example"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject duplicate providers before resolving any agents",
      )
    }),
    it("fail startup when a model has no registered adapter", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let config =
        create_config()
        |> add_agent(binding("helper", nil), definition: text_definition(v1))

      // Act
      let actual = validate_config(config)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Unknown provider",
          AgentError(None, None, UnknownProvider("example")),
        )),
      )
      |> or_fail_with(
        "Expected the operation to fail startup when a model has no registered adapter",
      )
    }),
    it("validate the retained definition even without an active version", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let invalid =
        create_binding(agent(name: "missing"), reference: create_agent_ref(nil))
      let config =
        create_config()
        |> add_historical_agent(invalid, definition: text_definition(v1))

      // Act
      let actual = validate_config(config)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Agent needs a model or a stage",
          AgentError(None, Some("missing"), ConfigInvalid(MissingExecution)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to validate the retained definition even without an active version",
      )
    }),
    it("leave an independent registry empty", fn() {
      // Arrange
      let _first = mixed_registry()
      let assert Ok(other) = validate_config(create_config())

      // Act
      let actual = find_active_pin(create_agent_ref(nil), other)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Unknown agent",
          AgentError(None, None, UnknownAgent(create_agent_ref(nil))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to leave an independent registry empty",
      )
    }),
    it("encode input with the binding and its definition version", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let subject = binding("text", nil)
      let metadata = text_definition(v1)

      // Act
      let actual = persist_text("hello", subject, metadata)

      // Assert
      actual
      |> should
      |> be_equal(StoredInput(Pin(create_agent_ref(nil), v1), "\"hello\""))
      |> or_fail_with(
        "Expected the operation to encode input with the binding and its definition version",
      )
    }),
    it("recover an integer through its registered input description", fn() {
      // Arrange
      let registry = mixed_registry()
      let stored = serialize_input(21, numbers(), definition: digits())
      let assert Ok(state) = recover_turn(stored, registry, reference: "trial")
      let assert Ok(NeedModel(request)) = get_plan(state)

      // Act
      let actual = get_request_input(request).messages

      // Assert
      actual
      |> should
      |> be_equal([UserMessage([UserText("Double 21")])])
      |> or_fail_with(
        "Expected the operation to recover an integer through its registered input description",
      )
    }),
    it(
      "prepare the pinned integer workflow after the active definition switched to text",
      fn() {
        // Arrange
        let stored = serialize_input(21, numbers(), definition: digits())
        let paused = snapshot(stored.pin, Waiting([ProviderTurn]))
        // Act
        let assert Ok(Applied(state)) =
          resume_fixture(
            paused,
            stored.body,
            mixed_registry(),
            current_authority(paused),
          )
        let actual = get_plan(finish(state, "42"))
        // Assert
        actual
        |> should
        |> be_equal(Ok(Produced(StoredOutput(paused.pin, "42"))))
        |> or_fail_with(
          "Expected the historical integer output under the original version",
        )
      },
    ),
    it("deny a revoked continuation before decoding the paused input", fn() {
      // Arrange
      let stored = serialize_input(21, numbers(), definition: digits())
      let paused = snapshot(stored.pin, Waiting([ProviderTurn]))
      let revoked = Inactive(editor(), paused.organization, None, "withdrawn")
      // Act
      let actual = resume_fixture(paused, "", mixed_registry(), revoked)
      // Assert
      actual
      |> should
      |> be_equal(Ok(AccessDenied("withdrawn")))
      |> or_fail_with("Expected current refusal before any input decoding")
    }),
    it(
      "keep an unavailable pin unresolved when the active codec accepts the data",
      fn() {
        // Arrange
        let pin = Pin(create_agent_ref(nil), DefinitionVersion("missing"))
        let paused = snapshot(pin, Waiting([ProviderTurn]))
        // Act
        let actual =
          resume_fixture(
            paused,
            "\"text\"",
            mixed_registry(),
            current_authority(paused),
          )
        // Assert
        actual
        |> should
        |> be_equal(unavailable())
        |> or_fail_with(
          "Expected a missing historical version instead of a new active binding",
        )
      },
    ),
    it("reject input understood only by the newer binding", fn() {
      // Arrange
      let stored = serialize_input(21, numbers(), definition: digits())
      let paused = snapshot(stored.pin, Waiting([ProviderTurn]))
      let registry = mixed_registry()
      let assert Ok(active) = find_active_pin(paused.pin.agent, registry)
      let body = "\"text\""
      let assert Ok(_) =
        restore_state(StoredInput(active, body), registry, reference: "active")
      // Act
      let actual =
        resume_fixture(paused, body, registry, current_authority(paused))
      // Assert
      let assert Error(Invalid(_, AgentError(_, _, StoredInputInvalid(reason)))) =
        actual
      reason
      |> should
      |> be_equal(UnableToDecode([DecodeError("Int", "String", [])]))
      |> or_fail_with(
        "Expected the pinned integer codec to refuse the new text input",
      )
    }),
    it("encode a recovered turn with the historical result type", fn() {
      // Arrange
      let registry = mixed_registry()
      let stored = serialize_input(21, numbers(), definition: digits())
      let assert Ok(state) = recover_turn(stored, registry, reference: "trial")
      let done = finish(state, "42")

      // Act
      let actual = get_plan(done)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Produced(StoredOutput(
            Pin(create_agent_ref(nil), DefinitionVersion("one")),
            "42",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to encode a recovered turn with the historical result type",
      )
    }),
    it("use the current text codec on the same reference", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let v2 = DefinitionVersion("two")
      let current = binding("current", nil)
      let previous = binding("previous", nil)
      let assert Ok(registry) =
        registered(current, previous, adapter(), current: v2, prior: v1)
      let metadata = text_definition(v2)
      let input = persist_text("hello", current, metadata)
      let assert Ok(state) = restore_state(input, registry, reference: "text")
      let assert Ok(Produced(result)) = get_plan(finish(state, "reply"))

      // Act
      let actual = read_text(result, current, metadata)

      // Assert
      actual
      |> should
      |> be_equal(Ok("reply"))
      |> or_fail_with(
        "Expected the operation to use the current text codec on the same reference",
      )
    }),
    it("read a structured result with the historical output codec", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("one")),
          Finished(Completed(JsonOutput(json.int(42)))),
        )

      // Act
      let actual = read_typed_output(run, registry, numbers(), digits())

      // Assert
      actual
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with(
        "Expected the historical integer even while the active agent produces text",
      )
    }),
    it("preserve JSON-looking text through the active string codec", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("two")),
          Finished(Completed(TextOutput("42"))),
        )

      // Act
      let actual =
        read_typed_output(
          run,
          registry,
          binding("double", nil),
          text_definition(DefinitionVersion("two")),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok("42"))
      |> or_fail_with("Text must remain a string when it looks like a number")
    }),
    it("preserve quotes and newlines when decoding checked text", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("two")),
          Finished(Completed(TextOutput("a\\n\\\"b\\\""))),
        )

      // Act
      let actual =
        read_typed_output(
          run,
          registry,
          binding("double", nil),
          text_definition(DefinitionVersion("two")),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok("a\\n\\\"b\\\""))
      |> or_fail_with("The text must be encoded exactly once")
    }),
    it("reject a new binding under a matching child pin and codec", fn() {
      // Arrange
      let child = branch("helper", nil)
      let tree = branch("lead", max) |> add_child(child)
      let assert Ok(registry) =
        create_config()
        |> add_registration(tree)
        |> add_provider(adapter())
        |> validate_config
      let version = DefinitionVersion("helper")
      let changed =
        agent(name: "helper")
        |> model(selected())
        |> instructions("Changed")
        |> create_binding(reference: create_agent_ref(nil))
      let run =
        snapshot(
          Pin(create_agent_ref(nil), version),
          Finished(Completed(TextOutput("done"))),
        )

      // Act
      let actual =
        read_typed_output(run, registry, changed, text_definition(version))

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with(
        "A changed binding cannot reuse an existing child registration",
      )
    }),
    it("reject a substituted decoder under the correct agent and version", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("one")),
          Finished(Completed(JsonOutput(json.int(42)))),
        )
      let registered = digits()
      let changed =
        Definition(..registered, output: Codec(json.int, success(999)))

      // Act
      let actual = read_typed_output(run, registry, numbers(), changed)

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with(
        "Matching a version string alone cannot authorize a substituted output decoder",
      )
    }),
    it(
      "reject the active binding on an older result with the same agent identity",
      fn() {
        // Arrange
        let registry = mixed_registry()
        let run =
          snapshot(
            Pin(create_agent_ref(nil), DefinitionVersion("one")),
            Finished(Completed(TextOutput("private"))),
          )

        // Act
        let actual =
          read_typed_output(
            run,
            registry,
            binding("double", nil),
            text_definition(DefinitionVersion("two")),
          )

        // Assert
        actual
        |> should
        |> be_equal(unavailable())
        |> or_fail_with("Expected a definition mismatch before decoding")
      },
    ),
    it("reject a different agent with the same registered version", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("two")),
          Finished(Completed(TextOutput("private"))),
        )

      // Act
      let actual =
        read_typed_output(
          run,
          registry,
          binding("double", max),
          text_definition(DefinitionVersion("two")),
        )

      // Assert
      actual
      |> should
      |> be_equal(unavailable())
      |> or_fail_with("A matching display name and version are insufficient")
    }),
    it(
      "refuse an unregistered pin even when the caller supplies matching metadata",
      fn() {
        // Arrange
        let registry = mixed_registry()
        let run =
          snapshot(
            Pin(create_agent_ref(max), DefinitionVersion("two")),
            Finished(Completed(TextOutput("private"))),
          )

        // Act
        let actual =
          read_typed_output(
            run,
            registry,
            binding("double", max),
            text_definition(DefinitionVersion("two")),
          )

        // Assert
        actual
        |> should
        |> be_equal(unavailable())
        |> or_fail_with(
          "A supplied binding cannot install an unknown registration",
        )
      },
    ),
    it(
      "retain the exact typed output error for a mismatched storage representation",
      fn() {
        // Arrange
        let registry = mixed_registry()
        let run =
          snapshot(
            Pin(create_agent_ref(nil), DefinitionVersion("one")),
            Finished(Completed(TextOutput("42"))),
          )
        let failure = UnableToDecode([DecodeError("Int", "String", [])])
        let expected =
          Error(Invalid(
            "Invalid stored output",
            AgentError(None, None, StoredOutputInvalid(failure)),
          ))

        // Act
        let actual = read_typed_output(run, registry, numbers(), digits())

        // Assert
        actual
        |> should
        |> be_equal(expected)
        |> or_fail_with(
          "A text value is not a stored integer and its decoding failure must be preserved",
        )
      },
    ),
    it("report pending output on a ready run", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(Pin(create_agent_ref(nil), DefinitionVersion("one")), Ready)

      // Act
      let actual = read_typed_output(run, registry, numbers(), digits())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Run output pending",
          AgentError(Some(run.id), None, OutputPending),
        )),
      )
      |> or_fail_with(
        "Expected the pending status to be distinct from a decoding failure",
      )
    }),
    it("report pending output on a running run", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(Pin(create_agent_ref(nil), DefinitionVersion("one")), Running)

      // Act
      let actual = read_typed_output(run, registry, numbers(), digits())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Run output pending",
          AgentError(Some(run.id), None, OutputPending),
        )),
      )
      |> or_fail_with(
        "Expected the pending status to be distinct from a decoding failure",
      )
    }),
    it("report pending output on a parked run", fn() {
      // Arrange
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("one")),
          Waiting([ProviderTurn]),
        )

      // Act
      let actual = read_typed_output(run, registry, numbers(), digits())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Run output pending",
          AgentError(Some(run.id), None, OutputPending),
        )),
      )
      |> or_fail_with(
        "Expected the pending status to be distinct from a decoding failure",
      )
    }),
    it("preserve the terminal cause when no output was produced", fn() {
      // Arrange
      let cause = Cancelled("lee", "withdrawn")
      let registry = mixed_registry()
      let run =
        snapshot(
          Pin(create_agent_ref(nil), DefinitionVersion("two")),
          Finished(cause),
        )

      // Act
      let actual =
        read_typed_output(
          run,
          registry,
          binding("double", nil),
          text_definition(DefinitionVersion("two")),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Run already finished",
          AgentError(Some(run.id), None, RunFinished(cause)),
        )),
      )
      |> or_fail_with("The cancellation must survive inspection")
    }),
    it("retain the original numeric contract for an inherited fork input", fn() {
      // Arrange
      let registry = mixed_registry()
      let stored = serialize_input(21, numbers(), definition: digits())
      let session = SessionId(nil)
      let person = Principal("lee", "studio", [])
      let store =
        ForkStore(
          stored,
          fn(_, _, _, _) { Ok(FinishedStep(UserMessageStep)) },
          fn(original, write) {
            let assert ForkWrite(_, 1, _, None) = write
            use state <- result.try(restore_state(
              original,
              registry,
              reference: "branch",
            ))
            let assert Ok(NeedModel(call)) = get_plan(state)
            let assert [UserMessage([UserText("Double 21")])] =
              get_request_input(call).messages
            Ok(SessionId(max))
          },
        )

      // Act
      let actual =
        fork_request(session: session, at: 1) |> create_fork(store, by: person)

      // Assert
      actual
      |> should
      |> be_equal(Ok(SessionId(max)))
      |> or_fail_with(
        "A plain fork must restore the stored input through its original codec",
      )
    }),
    it(
      "resolve a handoff input through the new binding while keeping the source result typed",
      fn() {
        // Arrange
        let registry = mixed_registry()
        let source = serialize_input(21, numbers(), definition: digits())
        let assert Ok(first) =
          restore_state(source, registry, reference: "source")
        let assert Ok(Produced(stored)) = get_plan(finish(first, "42"))
        let assert Ok(number) =
          deserialize_output(stored, numbers(), definition: digits())
        let target = binding("double", nil)
        let next =
          serialize_input(
            "Answer " <> to_string(number),
            target,
            definition: text_definition(DefinitionVersion("two")),
          )
        let assert Ok(second) =
          restore_state(next, registry, reference: "destination")
        let assert Ok(NeedModel(call)) = get_plan(second)

        // Act
        let actual = get_request_input(call).messages

        // Assert
        actual
        |> should
        |> be_equal([UserMessage([UserText("Answer 42")])])
        |> or_fail_with(
          "The handoff must describe the separately serialized text input",
        )
      },
    ),
    it("return a typed result to a recovered caller", fn() {
      // Arrange
      let registry = mixed_registry()
      let stored = serialize_input(21, numbers(), definition: digits())
      let assert Ok(state) = recover_turn(stored, registry, reference: "trial")
      let assert Ok(Produced(output)) = get_plan(finish(state, "42"))

      // Act
      let actual = deserialize_output(output, numbers(), definition: digits())

      // Assert
      actual
      |> should
      |> be_equal(Ok(42))
      |> or_fail_with(
        "Expected the operation to return a typed result to a recovered caller",
      )
    }),
    it("apply a projection after parsing an integer", fn() {
      // Arrange
      let state = mapped_turn(calculator(selected()), 21, reference: "project")
      let done = finish(state, "42")

      // Act
      let actual = get_plan(done)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("42")))
      |> or_fail_with(
        "Expected the operation to apply a projection after parsing an integer",
      )
    }),
    it("reject an unknown version before decoding the input", fn() {
      // Arrange
      let registry = mixed_registry()
      let input =
        StoredInput(Pin(create_agent_ref(nil), DefinitionVersion("absent")), "")

      // Act
      let actual = restore_state(input, registry, reference: "unknown")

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
        "Expected the operation to reject an unknown version before decoding the input",
      )
    }),
    it("reject an unregistered reference even for a known version", fn() {
      // Arrange
      let registry = mixed_registry()
      let input =
        StoredInput(Pin(create_agent_ref(max), DefinitionVersion("one")), "21")

      // Act
      let actual = recover_turn(input, registry, reference: "unknown")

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
        "Expected the operation to reject an unregistered reference even for a known version",
      )
    }),
    it("preserve the input codec failure", fn() {
      // Arrange
      let registry = mixed_registry()
      let input =
        StoredInput(Pin(create_agent_ref(nil), DefinitionVersion("one")), "")

      // Act
      let actual = recover_turn(input, registry, reference: "broken")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid stored input",
          AgentError(None, None, StoredInputInvalid(UnexpectedEndOfInput)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve the input codec failure",
      )
    }),
    it("preserve the output codec failure", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let output = StoredOutput(Pin(create_agent_ref(nil), v1), "")

      // Act
      let actual = deserialize_output(output, numbers(), definition: digits())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid stored output",
          AgentError(None, None, StoredOutputInvalid(UnexpectedEndOfInput)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve the output codec failure",
      )
    }),
    it("reject a newer output codec before decoding the body", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let v2 = DefinitionVersion("two")
      let subject = binding("helper", nil)
      let output = StoredOutput(Pin(create_agent_ref(nil), v1), "")

      // Act
      let actual = read_text(output, subject, text_definition(v2))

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
        "Expected the operation to reject a newer output codec before decoding the body",
      )
    }),
    it("reject another identity before decoding a result", fn() {
      // Arrange
      let v1 = DefinitionVersion("one")
      let subject = binding("helper", max)
      let output = StoredOutput(Pin(create_agent_ref(nil), v1), "")

      // Act
      let actual = read_text(output, subject, text_definition(v1))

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
        "Expected the operation to reject another identity before decoding a result",
      )
    }),
  ])
}

fn branch(name: String, id: Uuid) -> Registration(Nil) {
  create_registration(
    binding(name, id),
    definition: text_definition(DefinitionVersion(name)),
  )
}

fn binding(name: String, id: Uuid) -> AgentBinding(services, String, String) {
  agent(name:)
  |> model(selected())
  |> create_binding(reference: create_agent_ref(id))
}

fn selected() -> Model {
  Model("example", "local", ModelOptions([]))
}

fn numbers() -> AgentBinding(Nil, Int, Int) {
  create_binding(calculator(selected()), reference: create_agent_ref(nil))
}

fn digits() -> Definition(Int, Int) {
  let integer = Codec(json.int, decode.int)
  Definition(DefinitionVersion("one"), integer, integer)
}

fn mixed_registry() -> Registry(Nil) {
  let assert Ok(registry) =
    create_config()
    |> add_historical_agent(numbers(), definition: digits())
    |> add_agent(
      binding("double", nil),
      definition: text_definition(DefinitionVersion("two")),
    )
    |> add_provider(adapter())
    |> validate_config
  registry
}

fn finish(
  state: State(services, output),
  text: String,
) -> State(services, output) {
  let assert Ok(NeedModel(request)) = get_plan(state)
  let answer =
    create_text_reply(
      text,
      message_id: "example",
      usage: Usage(1, 1, 0, 0, 1, 0),
    )
  let assert Ok(done) =
    apply_reply(state, create_reply(request, result: Ok(answer)))
  done
}

fn snapshot(pin: Pin, status: RunStatus) -> Run {
  Run(
    RunId(nil),
    RunVersion(max),
    Automatic,
    SessionId(nil),
    SharedOrder,
    pin,
    "studio",
    status,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId("studio", "lee"), []),
  )
}

fn unavailable() {
  Error(Failed(
    "Definition unavailable",
    AgentError(None, None, DefinitionUnavailable),
  ))
}

fn publication() -> Publication {
  Publication(
    "alert",
    DefinitionVersion("wire"),
    MessageId(nil),
    "key",
    None,
    "\"incident\"",
  )
}

fn delivery_bindings() -> #(
  AgentBinding(Nil, String, String),
  AgentBinding(Nil, String, String),
) {
  let version = DefinitionVersion("wire")
  let channel = create_text_topic(name: "alert", version:)
  let first = binding("first", nil) |> listen(channel) |> listen(channel)
  let second =
    binding("second", max)
    |> listen(create_text_topic(name: "triaged", version:))
    |> listen(get_completion_topic(first))
  #(first, second)
}

fn delivery_registry() -> Registry(Nil) {
  let #(first, second) = delivery_bindings()
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_historical_agent(
      first,
      definition: text_definition(DefinitionVersion("old")),
    )
    |> add_agent(
      first,
      definition: text_definition(DefinitionVersion("active")),
    )
    |> add_historical_agent(
      second,
      definition: text_definition(DefinitionVersion("former listener")),
    )
    |> add_agent(second, definition: text_definition(DefinitionVersion("next")))
    |> validate_config
  registry
}

fn editor() {
  Actor(ForPerson(Principal("lee", "studio", [])), [])
}

fn current_authority(paused: Run) {
  let policy = rules() |> allow(anyone(), to: permission(ResumeRun(paused.id)))
  Current(editor(), paused.organization, None, policy)
}

fn resume_fixture(paused: Run, body, registry, authority) {
  let store =
    ManagedStore(
      paused,
      fn(_, _, _) { Ok(authority) },
      fn(_, _) { Ok(Nil) },
      fn(locked, _) {
        restore_state(
          StoredInput(locked.pin, body),
          registry,
          reference: "resume",
        )
      },
    )
  run_authorized(ResumeRun(paused.id), store, by: editor())
}
