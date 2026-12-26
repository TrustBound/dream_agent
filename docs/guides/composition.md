# Choose how to run and combine agents

Start with one agent. Add a stage when you know what comes next, delegate when the choice belongs to the caller or a supervisor, and use a managed run when you need durable history. Each example below is a separate Gleam module.

[One agent](#single) · [Mix stages](#mix) · [Delegate](#delegate) · [Keep history](#history)

<a id="single"></a>

## Run one agent

A translation request needs a model and a sentence. The caller can own the entire loop without a registry, database, supervisor or team.

### Define the translator <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/assistant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent, instructions, model}
import dream_agent/provider.{Model, ModelOptions}

pub fn assistant() -> Agent(Nil, String, String) {
  agent(name: "translator")
  |> model(Model("example", "small", ModelOptions([])))
  |> instructions("Translate the given sentence.")
}
```

Replace the example model with a model your adapter supports. Constructing the definition sends no request.

### Inspect the next operation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/first_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type Plan, create_state, get_plan}
import dream_errors.{type Error}

pub fn first_plan(
  agent: Agent(services, input, output),
  value: input,
  reference reference: String,
) -> Result(Plan(output), Error(AgentError)) {
  create_state(agent, input: value, reference:) |> get_plan
}
```

Pass the translator and the sentence to this function to inspect the plan. In a loop, keep the state returned by `create_state` alongside that plan.

### Choose when to advance <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type Plan, type Reply, type State, apply_reply, get_plan,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn advance(
  current: State(services, output),
  reply: Reply,
) -> Result(Plan(output), Error(AgentError)) {
  use next <- try(apply_reply(current, reply))
  get_plan(next)
}
```

For each plan, check permission before dispatch. Supply the matching reply to the retained state. This example previews the next plan. Retain the new state too when continuing. The harness owns storage, deduplication and the decision to pause.

### Let a managed run keep history <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ReturnWhen, type Run, type RunRequest, type RunStore, run_agent_until,
}
import dream_errors.{type Error}

pub fn observe_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
  return_when choice: ReturnWhen,
) -> Result(Run, Error(AgentError)) {
  run_agent_until(request, commands, by: person, return_when: choice)
}
```

For durable execution, bind the request and store and choose when to return. Returning to the caller does not determine whether the goal was met.

<a id="mix"></a>

## Mix typed stages

Suppose a report starts with several documents. Read each document, then write a single report. Use this shape when the order is known before execution.

### Read many documents and write once <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mix_stages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, add_stage}
import dream_agent/workflow.{add_map_stage}

pub fn summarize(
  read: AgentBinding(services, String, Int),
  reading: Definition(String, Int),
  write: AgentBinding(services, List(Int), String),
  report: Definition(List(Int), String),
) -> Agent(services, List(String), String) {
  agent(name: "summary")
  |> add_map_stage(read, definition: reading)
  |> add_stage(write, definition: report)
}
```

The reader turns one string into one integer. Mapping gives the writer a list of integers. A writer expecting a single integer would fail to compile. Bind each child with its matching versioned definition.

### Process one document in sequence <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_stages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, add_stage}

pub fn typed_stages(
  count: AgentBinding(services, String, Int),
  measure: Definition(String, Int),
  describe: AgentBinding(services, Int, String),
  report: Definition(Int, String),
) -> Agent(services, String, String) {
  agent(name: "summary")
  |> add_stage(count, definition: measure)
  |> add_stage(describe, definition: report)
}
```

For one document, remove the map and pass the single reading directly to the writer.

### Select a destination <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/routed_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Branch, type Definition, add_route}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn routed_stage(
  classifier: AgentBinding(services, input, choice),
  definition: Definition(input, choice),
  select: fn(choice) -> Branch(services, input, output),
) -> Result(Agent(services, input, output), Error(AgentError)) {
  agent(name: "front_desk")
  |> add_route(using: classifier, definition:, to: select)
}
```

When only one specialist should read the input, use a classifier. Persist the chosen branch and version so recovery can reuse the choice.

### Ask different agents about the same draft <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parallel_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/turn.{type ParallelWork, type State}
import dream_agent/workflow.{
  type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
  get_parallel_stage, run_parallel_stage, stop_failed_stage,
}
import dream_errors.{type Error}

pub fn parallel_checks(
  checks: List(
    #(AgentBinding(services, String, String), Definition(String, String)),
  ),
  rule: AssignmentRule,
) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
  agent(name: "checks") |> add_parallel_stage(checks, rule:)
}

pub fn inspect_checks(
  work: ParallelWork,
) -> #(String, AssignmentRule, List(StoredInput)) {
  get_parallel_stage(work)
}

pub fn advance_checks(
  state: State(services, output),
  flow: Workflow(services),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(State(services, output), Error(AgentError)) {
  run_parallel_stage(state, flow, stop:)
}

pub fn close_checks(
  state: State(services, output),
  flow: Workflow(services),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(Nil, Error(AgentError)) {
  stop_failed_stage(state, flow, stop:)
}
```

Each check receives the same input. Pass the success rule explicitly. Use the stop callback to handle unresolved siblings after a failed group.

### Resolve disagreement <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/voting_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_agent/workflow.{
  type VoteOrder, type Voters, type Workflow, add_vote_stage, load_vote_stage,
  run_vote_stage,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn elect(
  panel: Voters(services, input, choice, reason),
  veto: List(choice),
  tie: choice,
) -> Agent(services, input, choice) {
  agent(name: "panel") |> add_vote_stage(panel, veto:, tie:)
}

pub fn inspect_vote(
  state: State(services, output),
  flow: Workflow(services),
  order: VoteOrder,
) -> Result(Option(State(services, output)), Error(AgentError)) {
  load_vote_stage(state, flow, load_order: order)
}

pub fn advance_vote(
  state: State(services, output),
  flow: Workflow(services),
  order: VoteOrder,
) -> Result(State(services, output), Error(AgentError)) {
  run_vote_stage(state, flow, load_order: order)
}
```

Use a vote when a list of answers needs a decision. Supply voters and a rule. Preserve the committed votes for recovery.

### Revise a rejected draft <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/revision_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Branch}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type FeedbackJournal, type Revision, type RevisionResult, type Workflow,
  create_revision_stage, run_revision_stage,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn review_drafts(
  flow: Workflow(services),
  original: Revision(draft),
  writer: Branch(services, verdict, draft),
  reviewer: Branch(services, draft, verdict),
  accepted: fn(verdict) -> Bool,
  rounds: Int,
  journal: FeedbackJournal(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  use stage <- try(create_revision_stage(writer, reviewer:, accepted:, rounds:))
  run_revision_stage(
    flow,
    stage,
    original:,
    writer_key: "writer",
    review_key: "review",
    journal:,
  )
}
```

The reviewer returns feedback for the writer. Every review counts against the supplied allowance, including the first one.

### Handle the review boundary <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_decision.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewJournal, type ReviewResolution, type RevisionResult,
  type RevisionStage, type StepResult, type Workflow, run_review_decision,
}
import dream_errors.{type Error}

pub fn decide_draft(
  flow: Workflow(services),
  stage: RevisionStage(services, draft, verdict),
  boundary: RevisionResult(draft, verdict),
  reviewer: Matcher,
  journal: ReviewJournal(draft, verdict),
) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
  run_review_decision(
    flow,
    stage,
    boundary:,
    review_key: "review",
    answered_by: reviewer,
    journal:,
  )
}
```

Let the harness select eligible reviewers and persist the response. A pause does not authorize another review.

### Inspect the composition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/draw_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent_to_mermaid}

pub fn draw_agent(definition: Agent(services, input, output)) -> String {
  agent_to_mermaid(definition)
}
```

Render the resulting definition to inspect its stages before dispatch.

<a id="delegate"></a>

## Delegate under caller control

A caller can choose an agent at runtime. A supervisor can make the same choice. In both cases the harness controls the available bindings and checks current authority.

### Start and recover a helper <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/subagent.{
  type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
  load_helper, save_report, start_helper,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn ask_helper(
  parent: Parent,
  commands: HelperStore(store, services),
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
  question: String,
) -> Result(RunId, Error(AgentError)) {
  use helper <- try(start_helper(
    parent,
    commands,
    agent:,
    definition:,
    input: question,
  ))
  Ok(get_child(helper).run.id)
}

pub fn recover(
  id: RunId,
  commands: HelperStore(store, services),
  parent: Parent,
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
) -> Result(Helper(services, output), Error(AgentError)) {
  load_helper(id, commands, parent:, agent:, definition:)
}

pub fn deliver(
  helper: Helper(services, output),
  commands: HelperStore(store, services),
  claim: TreeClaim,
) -> Result(output, Error(AgentError)) {
  save_report(helper, commands, claim:)
}
```

Keep the child identity. On recovery, load the original child before considering any new work.

### Require every check <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, run_required_agents,
}
import dream_errors.{type Error}

pub fn drive_agents(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_required_agents(flow, key: "checks", agents:, input: draft, stop:)
}
```

Use the same draft for each registered checker. Keep the group key stable for this logical operation.

### Accept partial success <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/partial_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type SuccessPolicy, type Workflow,
  run_partial_agents,
}
import dream_errors.{type Error}

pub fn partial_agents(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  policy: SuccessPolicy,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_partial_agents(
    flow,
    key: "checks",
    agents:,
    input: draft,
    require: policy,
    stop:,
  )
}
```

Use `AtLeast` with a positive count for a required minimum. Choose `BestEffort` when you can accept an empty set of successes.

### Inspect each branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type BranchReport, type Workflow, run_agent_reports}
import dream_errors.{type Error}

pub fn check_reports(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  run_agent_reports(flow, key: "checks", agents:, input: draft)
}
```

Keep individual reports when the caller needs to decide what to do with failures.

### Give one agent different questions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, run_required_group,
}
import dream_errors.{type Error}

pub fn drive_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_required_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
    stop:,
  )
}
```

Supply a separate input for each item. A different operation needs its own key.

### Register a function as a workflow <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_workflow.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type AgentBinding, create_binding}
import dream_agent/config.{type Definition, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_workflow, workflow}
import dream_errors.{type Error}

pub fn run_report(
  flow: Workflow(services),
  input: StoredInput,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> Result(String, Error(AgentError)) {
  run_workflow(flow, input:, agent: binding, definition:, run: report)
}

pub fn register_report(
  reference: AgentRef,
) -> AgentBinding(services, String, String) {
  workflow(name: "report", run: report)
  |> create_binding(reference:)
}

fn report(_flow: Workflow(services), topic: String) {
  Ok("Report for " <> topic)
}
```

Use a typed function when ordinary code can express the sequence. Keep any external effects behind recorded operations.

### Offer a helper to a Lua workflow <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/script_helper.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/workflow.{type ScriptHelper, create_script_helper}
import gleam/int.{to_string}

pub fn count_helper(
  agent: AgentBinding(services, String, Int),
  definition: Definition(String, Int),
) -> ScriptHelper(services) {
  create_script_helper(agent, definition:, present: to_string)
}
```

For optional scripted control, expose only selected helpers. The presenter converts a checked integer result to script text. Tool permissions still apply.

### Give a lead a team <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/compose_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/team.{type Team, add_member, team}

pub fn compose_team(
  lead: Agent(services, input, output),
  writer: Agent(services, String, String),
  reviewer: Agent(services, String, Int),
) -> Team(services) {
  team(name: "launch", lead:)
  |> add_member(writer)
  |> add_member(reviewer)
}
```

Choose a team when membership matters across tasks. Membership alone does not grant authority.

<a id="history"></a>

## Keep the right history

Use a handoff to change who receives later inputs. Use a fork to explore a different history. Use a publication when subscribers should start independent work.

### Hand off a session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/transfer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/handoff.{
  type HandoffRequest, type HandoffResult, type HandoffStore, run_handoff,
}
import dream_errors.{type Error}

pub fn transfer(
  request: HandoffRequest,
  store: HandoffStore(transaction, caller, services),
  by caller: caller,
  to agent: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  run_handoff(request, store, by: caller, to: agent, definition:)
}
```

Transfer under current authority. The session keeps its existing input order.

### Submit the next message <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/session_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/execution.{type RunRequest, create_session_request, set_input}
import dream_agent/identity.{type SessionId}

pub fn session_input(
  session: SessionId,
  text: String,
) -> RunRequest(services, String, String) {
  create_session_request(session:) |> set_input(text)
}
```

The managed store resolves the active agent at submission.

### Fork with a corrected observation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{ResultText}
import dream_errors.{type Error}

pub fn correct_observation(
  session: SessionId,
  position: Int,
  correction: String,
  store: ForkStore(store),
  editor: Principal,
) -> Result(SessionId, Error(AgentError)) {
  fork_request(session: session, at: position)
  |> set_step_edit(ToolResultEdit([ResultText(correction)]))
  |> create_fork(store, by: editor)
}
```

Keep the original session intact. Editing a result in the branch does not undo an external effect.

### Rebuild a compatible branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_branch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type ForkHistory, type ForkRecovery, restore_fork}
import dream_errors.{type Error}

pub fn recover_branch(
  history: ForkHistory(value),
  registry: Registry(services),
  agent: AgentBinding(services, input, output),
  definition: Definition(input, output),
  person: Principal,
) -> Result(ForkRecovery(input, output, value), Error(AgentError)) {
  restore_fork(history, registry, agent:, definition:, by: person)
}
```

Check current access and the historical definition before continuing.

### Publish a typed result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_count.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_publication, agent, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import dream_agent/topic.{type Topic}

pub fn publish_count(
  provider: Model,
  counts: Topic(Int),
) -> Agent(services, String, Int) {
  agent(name: "counter")
  |> model(provider)
  |> output(integer_schema())
  |> add_publication(to: counts)
}
```

Use a matching topic for subscribers. See [event-driven agents](events.html) for delivery and recovery and [authorization](authorization.html) for access checks.
