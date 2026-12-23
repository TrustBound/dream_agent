//// A minimal harness composes the public model, access and tool contracts.
//// No managed runtime or external application is required.

import dream_access.{
  type Actor, type Rules, Action, Actor, Allow, ForPerson, Principal, allow,
  anyone, authorize_action, create_agent_ref, permission, rules, through,
}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/agent.{
  type Agent, add_tool, agent, create_binding, get_agent_ref, get_tools, model,
  parse_output, validate_agent,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/identity.{RunId}
import dream_agent/message.{
  type ToolResult, AssistantMessage, AssistantText, ResultText, Succeeded,
  ToolResult, ToolResultMessage, ToolUse, UserMessage, UserText,
}
import dream_agent/mock_model.{
  type Script, type ScriptEvent, Closed, Exchange, Received, create_mock_model,
  create_mock_provider, create_text_reply, create_tool_reply, start_script,
  stop_script,
}
import dream_agent/outcome.{InvalidStepReply, WrongExecution}
import dream_agent/provider.{
  type Capabilities, type ModelRequest, type Provider, Capabilities,
  MediumEffort, ModelOptions, ModelRequest, NoCache, ServerContext, run_request,
}
import dream_agent/schema.{integer_schema}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, type ToolOutput, Returned, ToolCall,
  ToolOutput, run_tool, set_read_only, text_output, tool,
}
import dream_agent/turn.{
  type ModelWork, NeedModel, NeedTools, Produced, ToolBatch, ToolBatchResult,
  ToolProposal, apply_reply, create_reply, create_state, get_plan,
  get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever}
import gleam/int
import gleam/json.{type Json, int}
import gleam/list.{append}
import gleam/option.{None}

type Operation {
  Lookup
}

type Trace =
  #(Result(String, Error(AgentError)), ScriptEvent, ScriptEvent, ScriptEvent)

type Fixture {
  Fixture(
    definition: Agent(String, String, String),
    policy: Rules(Operation),
    actor: Actor,
    initial: ModelRequest,
    expected: ModelRequest,
    provider: Provider,
    script: Script,
    observed: Subject(ScriptEvent),
  )
}

pub fn tests() -> TestSuite {
  describe("Scripted agent loop", [
    it("complete an authorized tool exchange and consume the full script", fn() {
      // Arrange
      let fixture = prepare_loop()

      // Act
      let actual = run_loop(fixture)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok("Shipped."),
        Received(fixture.initial),
        Received(fixture.expected),
        Closed([]),
      ))
      |> or_fail_with(
        "Expected the operation to complete an authorized tool exchange and consume the full script",
      )
    }),
    it(
      "complete the same exchange through public steps after a foreign reply",
      fn() {
        // Arrange
        let fixture = prepare_loop()

        // Act
        let actual = run_steps(fixture)

        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok("Shipped."),
          Received(fixture.initial),
          Received(fixture.expected),
          Closed([]),
        ))
        |> or_fail_with(
          "Expected the same requests and final result through the public step API",
        )
      },
    ),
  ])
}

fn prepare_loop() -> Fixture {
  let action =
    tool(
      name: "lookup",
      description: "Read an order",
      input: integer_schema(),
      run: lookup,
    )
    |> set_read_only
  let definition =
    agent(name: "support")
    |> model(create_mock_model(id: "orders", options: ModelOptions([])))
    |> add_tool(action)
  let support =
    create_binding(definition, reference: create_agent_ref(namespace_oid))
  let key = get_agent_ref(support)
  let policy =
    rules()
    |> allow(anyone(), to: permission(Lookup))
    |> allow(through(anyone(), key), to: permission(Lookup))
  let actor = Actor(ForPerson(Principal("lee", "lab", [])), [key])
  let assert Ok(plan) = validate_agent(definition)
  let messages = [UserMessage([UserText("Order 1182?")])]
  let initial =
    ModelRequest(
      "first",
      plan.model,
      [],
      plan.tools,
      messages,
      plan.output,
      MediumEffort,
      50,
      NoCache,
      ServerContext(False, False),
      None,
      "test",
    )
  let usage = Usage(1, 2, 3, 4, 1, 1)
  let proposal =
    create_tool_reply(
      name: "lookup",
      arguments: int(1182),
      call_id: "call",
      message_id: "ask",
      usage:,
    )
  let expected =
    ModelRequest(
      ..initial,
      reference: "second",
      messages: append(messages, [
        AssistantMessage(proposal.parts),
        ToolResultMessage([
          ToolResult("call", "lookup", [ResultText("1182 shipped")], Succeeded),
        ]),
      ]),
    )
  let answer = create_text_reply("Shipped.", message_id: "end", usage:)
  let observed = new_subject()
  let script =
    start_script(
      [Exchange(initial, Ok(proposal)), Exchange(expected, Ok(answer))],
      observed:,
    )
  let provider = create_mock_provider(script, describe: capabilities)

  Fixture(
    definition,
    policy,
    actor,
    initial,
    expected,
    provider,
    script,
    observed,
  )
}

fn capabilities(_id: String) -> Capabilities {
  Capabilities(4000, True, False, True, False, False)
}

fn lookup(
  id: Int,
  _call: ToolCall,
  service: String,
) -> Result(ToolOutput, ToolFailure) {
  Ok(text_output(int.to_string(id) <> " " <> service))
}

fn run_loop(fixture: Fixture) -> Trace {
  let Fixture(definition, policy, actor, initial, _, provider, script, observed) =
    fixture
  let assert Ok(first) = run_request(initial, provider, events: new_subject())
  let assert [ToolUse(call_id, "lookup", arguments)] = first.response.parts
  let result = run_lookup(definition, policy, actor, call_id, arguments)
  let next =
    ModelRequest(
      ..initial,
      reference: "second",
      messages: append(initial.messages, [
        AssistantMessage(first.response.parts),
        ToolResultMessage([result]),
      ]),
    )
  let assert Ok(second) = run_request(next, provider, events: new_subject())
  let assert [AssistantText(text)] = second.response.parts
  finish(parse_output(definition, text), script, observed)
}

fn finish(
  answer: Result(String, Error(AgentError)),
  script: Script,
  observed: Subject(ScriptEvent),
) -> Trace {
  stop_script(script)
  #(
    answer,
    receive_forever(observed),
    receive_forever(observed),
    receive_forever(observed),
  )
}

fn run_lookup(
  definition: Agent(String, String, String),
  policy: Rules(Operation),
  actor: Actor,
  call_id: String,
  arguments: Json,
) -> ToolResult {
  let assert Allow =
    authorize_action(policy, actor, Action(Lookup, "lab", None))
  let call =
    ToolCall(
      RunId(nil),
      call_id,
      ActionRef(namespace_url),
      ActionRevision(max),
      AttemptId(nil),
      actor,
      None,
      "support",
    )
  let assert [selected] = get_tools(definition)
  let assert Ok(Returned(ToolOutput(parts))) =
    run_tool(selected, call, "shipped", arguments: json.to_string(arguments))

  ToolResult(call_id, "lookup", parts, Succeeded)
}

fn create_request(
  template: ModelRequest,
  reference: String,
  work: ModelWork,
) -> ModelRequest {
  ModelRequest(
    ..template,
    reference: reference,
    model: work.model,
    instructions: work.instructions,
    tools: work.tools,
    messages: work.messages,
    output: work.output,
  )
}

fn run_steps(fixture: Fixture) -> Trace {
  let Fixture(definition, policy, actor, initial, _, provider, script, observed) =
    fixture
  let state =
    create_state(definition, input: "Order 1182?", reference: "lookup")
  let assert Ok(NeedModel(request)) = get_plan(state)
  let first = create_request(initial, "first", get_request_input(request))
  let assert Ok(receipt) = run_request(first, provider, events: new_subject())
  let other =
    create_state(definition, input: "Order 1182?", reference: "elsewhere")
  let assert Ok(NeedModel(foreign)) = get_plan(other)
  let misplaced = create_reply(foreign, result: Ok(receipt.response))
  let assert Error(Invalid(
    _,
    AgentError(_, _, InvalidStepReply(WrongExecution)),
  )) = apply_reply(state, misplaced)
  let assert Ok(pending) =
    apply_reply(state, create_reply(request, result: Ok(receipt.response)))
  let assert Ok(NeedTools(batch)) = get_plan(pending)
  let assert ToolBatch([ToolProposal(call_id, "lookup", arguments)], _) =
    get_request_input(batch)
  let result = run_lookup(definition, policy, actor, call_id, arguments)
  let reply = create_reply(batch, result: Ok(ToolBatchResult([result])))
  let assert Ok(next) = apply_reply(pending, reply)
  let assert Ok(NeedModel(request)) = get_plan(next)
  let second = create_request(initial, "second", get_request_input(request))
  let assert Ok(receipt) = run_request(second, provider, events: new_subject())
  let assert Ok(done) =
    apply_reply(next, create_reply(request, result: Ok(receipt.response)))
  let assert Ok(Produced(text)) = get_plan(done)
  finish(Ok(text), script, observed)
}
