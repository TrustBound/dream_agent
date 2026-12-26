//// Exercise scoped permissions without running a tool or a dispatcher.

import dream_access.{
  type Actor, type Rules, type Verdict, Action, Actor, AllRows, Allow, AsItself,
  Deny, ForPerson, GrantId, OwnedRows, Principal, SharedAccess, StandingInFor,
  allow, anyone, authorize_action, create_agent_ref, deny, owner, permission,
  role, rules,
}
import dream_agent/access.{
  type Operation, AnswerDecision, ApproveAction, AssessGoal, CallServer,
  CallTool, CancelRun, ChangeRules, ChangeSchedule, Dispatch, Handoff, MemoryRef,
  MigrateRun, NoRows, Operate, ProcedureRef, ProcedureVersion, PublishCompletion,
  PublishMessage, PublishProcedure, ReadConversation, ReadDiagnostics,
  ReadEvidence, ReadMemory, ReadRuns, ReaderColumns, ReplayRun, RequireAll,
  ResumeRun, ServerRef, Start, WriteMemory, audience_to_predicate,
  create_publish_action, create_tool_ref,
}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/agent.{type Agent, agent, create_binding, get_tools}
import dream_agent/config.{Pin}
import dream_agent/goal.{EvidenceRef, GoalRef}
import dream_agent/identity.{DecisionId, DefinitionVersion, RunId, SessionId}
import dream_agent/memory.{Store}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, type ToolOutput, get_contract, text_output,
  tool,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/list.{filter, map}
import gleam/option.{None, Some}
import snippets/completion_channel.{completion_channel}
import snippets/echo_tool.{echo_tool}
import snippets/memory_predicate.{memory_predicate}
import snippets/offer_memory.{offer_memory}
import snippets/publication_access.{publication_access}
import snippets/registered_tool.{inspect_tool, register_tool}
import snippets/skill_tools.{skill_tools}
import snippets/text_channel.{text_channel}
import snippets/tool_access.{tool_access}
import snippets/typed_memory.{notes}

pub fn tests() -> TestSuite {
  describe("Managed operation permissions", [
    it("keep independent role memberships in a shared query", fn() {
      // Arrange
      let collection = MemoryRef(nil)
      let operation = permission(ReadMemory(collection))
      let policy =
        rules()
        |> allow(role("support"), to: operation)
        |> allow(role("finance"), to: operation)
      let lee = Actor(ForPerson(Principal("lee", "red", ["support"])), [])
      let kim = Actor(ForPerson(Principal("kim", "red", ["finance"])), [])
      let expected =
        RequireAll(ReaderColumns("red", Some("lee"), ["support"], False), [
          ReaderColumns("red", Some("kim"), ["finance"], False),
        ])

      // Act
      let actual =
        memory_predicate(collection, policy, by: lee, readers: [Some(kim)])

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected independent role checks in a single predicate")
    }),
    it(
      "require both ownership and the owner's actual audience membership",
      fn() {
        // Arrange
        let collection = MemoryRef(nil)
        let policy =
          rules() |> allow(owner(), to: permission(ReadMemory(collection)))
        let lee = Actor(ForPerson(Principal("lee", "red", ["support"])), [])
        let expected =
          RequireAll(ReaderColumns("red", Some("lee"), ["support"], True), [])

        // Act
        let actual = memory_predicate(collection, policy, by: lee, readers: [])

        // Assert
        actual
        |> should
        |> be_equal(expected)
        |> or_fail_with(
          "Expected the actor's current roles even for an owner scope",
        )
      },
    ),
    it("deny the complete query when a reader cannot be resolved", fn() {
      // Arrange
      let collection = MemoryRef(nil)
      let policy = permit(ReadMemory(collection))

      // Act
      let actual =
        memory_predicate(collection, policy, by: person(), readers: [None])

      // Assert
      actual
      |> should
      |> be_equal(NoRows("Supply a current identity for every reader."))
      |> or_fail_with("Expected a missing actor to deny the operation")
    }),
    it("refuse an audience with a member from another organization", fn() {
      // Arrange
      let collection = MemoryRef(nil)
      let policy = permit(ReadMemory(collection))
      let foreign = Actor(ForPerson(Principal("alex", "other", [])), [])

      // Act
      let actual =
        memory_predicate(collection, policy, by: person(), readers: [
          Some(foreign),
        ])

      // Assert
      actual
      |> should
      |> be_equal(NoRows("Every reader must belong to the same organization."))
      |> or_fail_with("Expected the organization boundary to hold")
    }),
    it("keep the represented owner separate from an agent's sponsors", fn() {
      // Arrange
      let worker = create_agent_ref(max)
      let lee = Principal("lee", "red", ["support"])
      let service = Actor(AsItself(worker, "red", [lee]), [])
      let stand_in = Actor(StandingInFor(lee, GrantId("current")), [worker])
      let audience = SharedAccess(AllRows(service), [OwnedRows(stand_in)])
      let expected =
        RequireAll(ReaderColumns("red", None, [], False), [
          ReaderColumns("red", Some("lee"), ["support"], True),
        ])

      // Act
      let actual = audience_to_predicate(audience)

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Expected no borrowed owner or roles for the independent agent",
      )
    }),
    it(
      "match only the exact operation across all managed action families",
      fn() {
        // Arrange
        let operations = operations()
        let expected = map(operations, fn(operation) { [operation] })

        // Act
        let actual =
          map(operations, fn(operation) { admitted(operations, operation) })

        // Assert
        actual
        |> should
        |> be_equal(expected)
        |> or_fail_with("Each permission must grant only its own operation")
      },
    ),
    it("preserve a tool identity when its public name changes", fn() {
      // Arrange
      let policy = permit(CallTool(create_tool_ref(nil)))
      let renamed =
        tool(
          name: "welcome",
          description: "Greet a person",
          input: string_schema(),
          run: greet,
        )
      let binding = register_tool(renamed, nil)

      // Act
      let actual = tool_access(binding, policy, person(), "studio")

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "The trusted registration keeps its authority after a rename",
      )
    }),
    it(
      "keep skill bindings in offered order despite repeated declarations",
      fn() {
        // Arrange
        let first = register_tool(echo_tool(), nil)
        let second = register_tool(echo_tool(), max)

        let selected = [
          create_tool_ref(max),
          create_tool_ref(nil),
          create_tool_ref(max),
        ]
        // Act
        let actual =
          skill_tools([first, second], selected)
          |> map(fn(binding) { inspect_tool(binding).0 })
        // Assert
        actual
        |> should
        |> be_equal([nil, max])
        |> or_fail_with(
          "Expected to keep skill bindings in offered order despite repeated declarations",
        )
      },
    ),
    it("exclude a same-name replacement from a skill", fn() {
      // Arrange
      let second = register_tool(echo_tool(), max)

      let selected = [create_tool_ref(nil)]
      // Act
      let actual =
        skill_tools([second], selected)
        |> map(fn(binding) { inspect_tool(binding).0 })
      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected to exclude a same-name replacement from a skill",
      )
    }),
    it("omit a requested tool missing from the current offer", fn() {
      // Arrange
      let first = register_tool(echo_tool(), nil)

      let selected = [create_tool_ref(nil), create_tool_ref(max)]
      // Act
      let actual =
        skill_tools([first], selected)
        |> map(fn(binding) { inspect_tool(binding).0 })
      // Assert
      actual
      |> should
      |> be_equal([nil])
      |> or_fail_with(
        "Expected to omit a requested tool missing from the current offer",
      )
    }),
    it("offer no skill tools for an empty selection", fn() {
      // Arrange
      let first = register_tool(echo_tool(), nil)

      let selected = []
      // Act
      let actual =
        skill_tools([first], selected)
        |> map(fn(binding) { inspect_tool(binding).0 })
      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with("Expected to offer no skill tools for an empty selection")
    }),
    it(
      "separate tool permission, memory access and instruction publication",
      fn() {
        // Arrange
        let store =
          Store(
            fn(_, _) { panic as "read" },
            fn(_, _, _) { panic as "save" },
            fn(_, _) { panic as "forget" },
            fn() { [echo_tool()] },
          )
        let assert [offered] =
          agent(name: "notes") |> offer_memory(notes(store)) |> get_tools
        let binding = register_tool(offered, max)
        let collection = WriteMemory(MemoryRef(nil))
        let ordinary = permit(collection)
        let tool_only = permit(CallTool(create_tool_ref(max)))
        let permission =
          PublishProcedure(ProcedureRef(nil), ProcedureVersion("r1"))
        // Act
        let actual = #(
          tool_access(binding, ordinary, person(), "studio"),
          tool_access(binding, tool_only, person(), "studio"),
          verdict(tool_only, collection),
          verdict(ordinary, permission),
          verdict(tool_only, permission),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(unmatched(), Allow, unmatched(), unmatched(), unmatched()))
        |> or_fail_with("Expected no implicit grant across access boundaries")
      },
    ),
    it("require permission even for a selected skill tool", fn() {
      // Arrange
      let offered = register_tool(echo_tool(), max)
      let policy = permit(CallTool(create_tool_ref(nil)))
      let assert [binding] = skill_tools([offered], [create_tool_ref(max)])
      // Act
      let actual = tool_access(binding, policy, person(), "studio")
      // Assert
      actual
      |> should
      |> be_equal(unmatched())
      |> or_fail_with("A skill must not grant a call")
    }),
    it("refuse a replacement with the same model name and schema", fn() {
      // Arrange
      let policy = permit(CallTool(create_tool_ref(nil)))
      let replacement = register_tool(echo_tool(), max)

      // Act
      let actual = tool_access(replacement, policy, person(), "studio")

      // Assert
      actual
      |> should
      |> be_equal(unmatched())
      |> or_fail_with(
        "Reusing a label or schema must not transfer the original permission",
      )
    }),
    it(
      "keep the registered identifier with its original service contract",
      fn() {
        // Arrange
        let operation = echo_tool()
        let binding = register_tool(operation, max)

        // Act
        let actual = inspect_tool(binding)

        // Assert
        actual
        |> should
        |> be_equal(#(max, get_contract(operation)))
        |> or_fail_with(
          "A managed binding must preserve the tool and its stable ID",
        )
      },
    ),
    it("reject an old approval scope for a changed action revision", fn() {
      // Arrange
      let policy = permit(ApproveAction(ActionRef(nil), ActionRevision(nil)))

      // Act
      let actual =
        verdict(policy, ApproveAction(ActionRef(nil), ActionRevision(max)))

      // Assert
      actual
      |> should
      |> be_equal(unmatched())
      |> or_fail_with(
        "An approval for the original details cannot cover a new revision",
      )
    }),
    it(
      "keep ordinary memory and another procedure version out of publication",
      fn() {
        // Arrange
        let original =
          PublishProcedure(ProcedureRef(nil), ProcedureVersion("one"))
        let changed =
          PublishProcedure(ProcedureRef(nil), ProcedureVersion("two"))
        let policy =
          permit(original)
          |> allow(anyone(), to: permission(WriteMemory(MemoryRef(nil))))

        // Act
        let actual = verdict(policy, changed)

        // Assert
        actual
        |> should
        |> be_equal(unmatched())
        |> or_fail_with(
          "A memory write and earlier publication cannot grant trust in another version",
        )
      },
    ),
    it("preserve an explicit denial of diagnostics", fn() {
      // Arrange
      let producer = create_agent_ref(nil)
      let policy =
        permit(ReadRuns(producer))
        |> allow(anyone(), to: permission(ReadDiagnostics(producer)))
        |> deny(anyone(), to: permission(ReadDiagnostics(producer)))

      // Act
      let actual = verdict(policy, ReadDiagnostics(producer))

      // Assert
      actual
      |> should
      |> be_equal(Deny("An explicit deny rule applies."))
      |> or_fail_with(
        "An ordinary run reader cannot bypass a diagnostic denial",
      )
    }),
    it("derive named publication permission from its exact version", fn() {
      // Arrange
      let channel = text_channel(DefinitionVersion("one"))
      let policy = rules() |> allow(anyone(), to: publication_access(channel))
      let different = text_channel(DefinitionVersion("two"))

      // Act
      let actual = #(
        verdict(policy, create_publish_action(channel)),
        verdict(policy, create_publish_action(different)),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(Allow, unmatched()))
      |> or_fail_with("A new topic version requires a matching rule")
    }),
    it("distinguish completion permission from a named topic", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "notes")
      let binding = create_binding(definition, reference: create_agent_ref(nil))
      let channel = completion_channel(binding)
      let policy = rules() |> allow(anyone(), to: publication_access(channel))

      // Act
      let actual = #(
        verdict(policy, PublishCompletion(create_agent_ref(nil))),
        verdict(policy, PublishMessage("notes", DefinitionVersion("v1"))),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(Allow, unmatched()))
      |> or_fail_with(
        "The publication operation must retain the kind of source",
      )
    }),
    it("reject a matching operation in another organization", fn() {
      // Arrange
      let policy = permit(CallTool(create_tool_ref(nil)))
      let binding = register_tool(echo_tool(), nil)

      // Act
      let actual = tool_access(binding, policy, person(), "other")

      // Assert
      actual
      |> should
      |> be_equal(Deny("Supply current authority for this organization."))
      |> or_fail_with(
        "Operation equality does not grant cross-organization access",
      )
    }),
  ])
}

pub fn operations() -> List(Operation) {
  let producer = create_agent_ref(nil)
  let run = RunId(nil)
  let pin = Pin(producer, DefinitionVersion("v1"))
  let intent = ActionRef(nil)
  let revision = ActionRevision(nil)
  let collection = MemoryRef(nil)
  [
    Start(producer),
    ReadRuns(producer),
    ReadConversation(SessionId(nil)),
    ReadDiagnostics(producer),
    CancelRun(run),
    ResumeRun(run),
    ReplayRun(run),
    Handoff(run, pin),
    MigrateRun(run, pin),
    CallTool(create_tool_ref(nil)),
    CallServer(ServerRef(nil)),
    Dispatch(intent, revision),
    AnswerDecision(DecisionId(nil)),
    ApproveAction(intent, revision),
    ReadMemory(collection),
    WriteMemory(collection),
    PublishProcedure(ProcedureRef(nil), ProcedureVersion("one")),
    PublishMessage("notes", DefinitionVersion("v1")),
    PublishCompletion(producer),
    ReadEvidence(EvidenceRef(nil)),
    AssessGoal(GoalRef(nil)),
    Operate,
    ChangeRules,
    ChangeSchedule,
  ]
}

fn admitted(
  operations: List(Operation),
  operation: Operation,
) -> List(Operation) {
  let policy = permit(operation)
  filter(operations, fn(candidate) { verdict(policy, candidate) == Allow })
}

fn permit(operation: Operation) -> Rules(Operation) {
  rules() |> allow(anyone(), to: permission(operation))
}

fn person() -> Actor {
  Actor(ForPerson(Principal("alex", "studio", [])), [])
}

fn verdict(policy: Rules(Operation), operation: Operation) -> Verdict {
  authorize_action(policy, person(), Action(operation, "studio", None))
}

fn unmatched() -> Verdict {
  Deny("Add an allow rule for this authority and operation.")
}

fn greet(
  name: String,
  _call: ToolCall,
  greeting: String,
) -> Result(ToolOutput, ToolFailure) {
  Ok(text_output(greeting <> name))
}
