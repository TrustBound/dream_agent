//// Verify the optional team boundary without running a model or a scheduler.

import dream_access.{create_agent_ref}
import dream_agent/agent.{
  type Agent, agent, create_binding, instructions, model, output,
}
import dream_agent/config.{
  type Config, type Pin, type TeamPlan, Codec, Definition, Pin, TeamPlan,
  add_agent, add_historical_agent, add_provider, add_team, create_config,
  validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/limit.{
  CountExecuting, RequestCap, ResolvedControls, Shape, create_budget,
}
import dream_agent/outcome.{
  Automatic, DefinitionUnavailable, Running, TeamChanged,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/schema.{integer_schema}
import dream_agent/subagent.{type Parent, Parent, TreeClaim}
import dream_agent/team.{
  type Roster, type Task, type TaskStore, type Team, type TeamId, ClaimTask,
  CompleteTask, Completed, CreateTask, InProgress, Pending, Roster, Task,
  TaskBody, TaskId, TaskStore, TeamId, add_member, team,
}
import dream_errors.{type Error, Conflict}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/dynamic/decode
import gleam/json
import gleam/option.{None, Some}
import snippets/activate_team.{activate_team, for_lead}
import snippets/adapter.{adapter}
import snippets/compose_team.{compose_team}
import snippets/register_team.{register_team}
import snippets/registered.{text_definition}
import snippets/team_change.{team_change}
import snippets/team_work.{team_work}

pub fn tests() -> TestSuite {
  describe("Optional team tasks", [
    it("resolve a team registered before the lead binding", fn() {
      // Arrange
      let lead = supervisor()
      let request = team(name: "review", lead:)
      let config =
        create_config()
        |> add_team(request)
        |> add_agent(
          create_binding(lead, reference: lead_pin().agent),
          definition: text_definition(lead_pin().version),
        )
        |> add_provider(adapter())
      let assert Ok(registry) = validate_config(config)
      // Act
      let actual = for_lead(lead_pin(), registry)
      // Assert
      actual
      |> should
      |> be_equal([TeamPlan("review", lead_pin(), [])])
      |> or_fail_with(
        "Expected typed teams to resolve a team registered before the lead binding",
      )
    }),
    it("keep team plans isolated across registries with identical pins", fn() {
      // Arrange
      let assert Ok(active) = activate_team(definitions(), launch())
      let assert Ok(other) = validate_config(definitions())
      // Act
      let actual = #(for_lead(lead_pin(), active), for_lead(lead_pin(), other))
      // Assert
      actual
      |> should
      |> be_equal(#([launch_plan()], []))
      |> or_fail_with(
        "Expected typed teams to keep team plans isolated across registries with identical pins",
      )
    }),
    it(
      "resolve concrete members of different output types in declaration order",
      fn() {
        // Arrange
        let assert Ok(registry) = activate_team(definitions(), launch())
        // Act
        let actual = for_lead(lead_pin(), registry)
        // Assert
        actual
        |> should
        |> be_equal([launch_plan()])
        |> or_fail_with(
          "Expected typed teams to resolve concrete members of different output types in declaration order",
        )
      },
    ),
    it("keep an ordinary lead independent without team registration", fn() {
      // Arrange
      let assert Ok(registry) = validate_config(definitions())
      // Act
      let actual = for_lead(lead_pin(), registry)
      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected typed teams to keep an ordinary lead independent without team registration",
      )
    }),
    it("avoid activating a team for a member alone", fn() {
      // Arrange
      let assert Ok(registry) = activate_team(definitions(), launch())
      // Act
      let actual = for_lead(author_pin(), registry)
      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected typed teams to avoid activating a team for a member alone",
      )
    }),
    it("avoid activating a team for a different lead version", fn() {
      // Arrange
      let assert Ok(registry) = activate_team(definitions(), launch())
      let changed = Pin(lead_pin().agent, DefinitionVersion("old"))
      // Act
      let actual = for_lead(changed, registry)
      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected typed teams to avoid activating a team for a different lead version",
      )
    }),
    it(
      "retain the declared order when a lead has several registered teams",
      fn() {
        // Arrange
        let second =
          team(name: "editing", lead: supervisor()) |> add_member(author())
        let config = definitions() |> add_team(launch())
        let assert Ok(registry) = activate_team(config, second)
        // Act
        let actual = for_lead(lead_pin(), registry)
        // Assert
        actual
        |> should
        |> be_equal([
          launch_plan(),
          TeamPlan("editing", lead_pin(), [author_pin()]),
        ])
        |> or_fail_with(
          "Expected typed teams to retain the declared order when a lead has several registered teams",
        )
      },
    ),
    it("support a registered lead without participants", fn() {
      // Arrange
      let solo = team(name: "solo", lead: supervisor())
      let assert Ok(registry) = activate_team(definitions(), solo)
      // Act
      let actual = for_lead(lead_pin(), registry)
      // Assert
      actual
      |> should
      |> be_equal([TeamPlan("solo", lead_pin(), [])])
      |> or_fail_with(
        "Expected typed teams to support a registered lead without participants",
      )
    }),
    it("refuse an unregistered lead", fn() {
      // Arrange
      let config = definitions()
      let group = team(name: "missing", lead: participant("other"))
      // Act
      let actual = activate_team(config, group)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with("Expected typed teams to refuse an unregistered lead")
    }),
    it("refuse a substituted member with an identical display name", fn() {
      // Arrange
      let config = definitions()
      let replacement = author() |> instructions("changed")
      let group =
        team(name: "desk", lead: supervisor()) |> add_member(replacement)
      // Act
      let actual = activate_team(config, group)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected typed teams to refuse a substituted member with an identical display name",
      )
    }),
    it("exclude a historical member even when its reference is active", fn() {
      // Arrange
      let old = author() |> instructions("historical")
      let binding = create_binding(old, reference: author_pin().agent)
      let config =
        definitions()
        |> add_historical_agent(
          binding,
          definition: text_definition(DefinitionVersion("writer-v1")),
        )
      let group = team(name: "desk", lead: supervisor()) |> add_member(old)
      // Act
      let actual = activate_team(config, group)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected typed teams to exclude a historical member even when its reference is active",
      )
    }),

    it("register the acting lead and the exact set of member runs", fn() {
      // Arrange
      let store =
        TaskStore(..commands(), enroll: fn(lead: Parent, id, members) {
          Ok(
            Roster(lead.run.organization, id, lead.claim.root, lead.run.id, [
              lead.run.id,
              ..members
            ]),
          )
        })
      let expected =
        Roster(..enrollment(), members: [actor().run.id, RunId(max)])
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Expected the team list to register the acting lead and the exact set of member runs",
      )
    }),
    it("reject a substituted membership", fn() {
      // Arrange
      let store =
        with_roster(
          Roster(..enrollment(), members: [actor().run.id, RunId(nil)]),
        )
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a substituted membership",
      )
    }),
    it("reject a different lead", fn() {
      // Arrange
      let store = with_roster(Roster(..enrollment(), lead: RunId(max)))
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected the team list to reject a different lead")
    }),
    it("reject a foreign organization", fn() {
      // Arrange
      let store = with_roster(Roster(..enrollment(), organization: "other"))
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected the team list to reject a foreign organization")
    }),
    it("reject another enrollment with the same members", fn() {
      // Arrange
      let store = with_roster(Roster(..enrollment(), team: TeamId(max)))
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject another enrollment with the same members",
      )
    }),
    it("reject another root", fn() {
      // Arrange
      let store = with_roster(Roster(..enrollment(), root: RunId(max)))
      // Act
      let actual = register_team(group(), [RunId(max)], store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected the team list to reject another root")
    }),
    it("report a losing claim without handing out work", fn() {
      // Arrange
      let store = TaskStore(..commands(), save: fn(_, _, _) { Ok(None) })
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with(
        "Expected the team list to report a losing claim without handing out work",
      )
    }),
    it("identify the run that won the atomic claim", fn() {
      // Arrange
      let claimed = Task(..pending(), status: InProgress(actor().run.id))
      let store =
        TaskStore(..commands(), save: fn(worker: Parent, team, change) {
          let assert ClaimTask(id) = change
          Ok(Some(
            Task(..claimed, team:, id:, status: InProgress(worker.run.id)),
          ))
        })
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(claimed)))
      |> or_fail_with(
        "Expected the team list to identify the run that won the atomic claim",
      )
    }),
    it("reject a claim returned for another member", fn() {
      // Arrange
      let store =
        with_saved_task(Task(..pending(), status: InProgress(RunId(max))))
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a claim returned for another member",
      )
    }),
    it("reject another team task receipt", fn() {
      // Arrange
      let store =
        with_saved_task(
          Task(
            ..pending(),
            team: TeamId(nil),
            status: InProgress(actor().run.id),
          ),
        )
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject another team task receipt",
      )
    }),
    it("reject a substituted task identifier", fn() {
      // Arrange
      let store =
        with_saved_task(
          Task(..pending(), id: TaskId(max), status: InProgress(actor().run.id)),
        )
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a substituted task identifier",
      )
    }),
    it("reject a receipt from another tenant", fn() {
      // Arrange
      let store =
        with_saved_task(
          Task(
            ..pending(),
            organization: "other",
            status: InProgress(actor().run.id),
          ),
        )
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a receipt from another tenant",
      )
    }),
    it("reject a completion returned as a claim", fn() {
      // Arrange
      let store =
        with_saved_task(Task(..pending(), status: Completed(actor().run.id)))
      // Act
      let actual = team_change(ClaimTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a completion returned as a claim",
      )
    }),
    it("preserve only the outstanding prerequisites on creation", fn() {
      // Arrange
      let store = with_saved_task(pending())
      // Act
      let actual =
        team_change(
          CreateTask(TaskId(nil), pending().body, [
            TaskId(namespace_url),
            TaskId(max),
          ]),
          group(),
          store,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(pending())))
      |> or_fail_with(
        "Expected the team list to preserve only the outstanding prerequisites on creation",
      )
    }),
    it("reject a body reference from another request", fn() {
      // Arrange
      let store = with_saved_task(Task(..pending(), body: TaskBody(max)))
      // Act
      let actual =
        team_change(
          CreateTask(TaskId(nil), pending().body, [
            TaskId(namespace_url),
            TaskId(max),
          ]),
          group(),
          store,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to reject a body reference from another request",
      )
    }),
    it("reject an undeclared blocker", fn() {
      // Arrange
      let store =
        with_saved_task(
          Task(..pending(), status: Pending([TaskId(namespace_oid)])),
        )
      // Act
      let actual =
        team_change(
          CreateTask(TaskId(nil), pending().body, [
            TaskId(namespace_url),
            TaskId(max),
          ]),
          group(),
          store,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected the team list to reject an undeclared blocker")
    }),
    it("reject a different creator", fn() {
      // Arrange
      let store = with_saved_task(Task(..pending(), created_by: RunId(max)))
      // Act
      let actual =
        team_change(
          CreateTask(TaskId(nil), pending().body, [
            TaskId(namespace_url),
            TaskId(max),
          ]),
          group(),
          store,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected the team list to reject a different creator")
    }),
    it("keep attribution after completion", fn() {
      // Arrange
      let done = Task(..pending(), status: Completed(actor().run.id))
      let store = with_saved_task(done)
      // Act
      let actual = team_change(CompleteTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(done)))
      |> or_fail_with(
        "Expected the team list to keep attribution after completion",
      )
    }),
    it("refuse completion attributed to a different claimant", fn() {
      // Arrange
      let store =
        with_saved_task(Task(..pending(), status: Completed(RunId(nil))))
      // Act
      let actual = team_change(CompleteTask(TaskId(nil)), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to refuse completion attributed to a different claimant",
      )
    }),
    it("list an authorized pending task with its blockers", fn() {
      // Arrange
      let store = with_tasks([pending()])
      // Act
      let actual = team_work(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok([pending()]))
      |> or_fail_with(
        "Expected the team list to list an authorized pending task with its blockers",
      )
    }),
    it("accept an empty list without creating tasks", fn() {
      // Arrange
      let store = with_tasks([])
      // Act
      let actual = team_work(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the team list to accept an empty list without creating tasks",
      )
    }),
    it("withhold a mixed list containing a foreign task", fn() {
      // Arrange
      let store = with_tasks([pending(), Task(..pending(), team: TeamId(max))])
      // Act
      let actual = team_work(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected the team list to withhold a mixed list containing a foreign task",
      )
    }),
  ])
}

fn actor() -> Parent {
  let run =
    Run(
      RunId(namespace_dns),
      RunVersion(nil),
      Automatic,
      SessionId(nil),
      SharedOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("lead-v1")),
      "studio",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("studio", "lee"), []),
    )
  let controls =
    ResolvedControls(
      Shape(3, 20, 10, CountExecuting),
      create_budget(RequestCap(4)),
      [],
    )
  Parent(run, TreeClaim(run.id, nil, 1), controls)
}

fn group() -> TeamId {
  TeamId(namespace_url)
}

fn enrollment() -> Roster {
  Roster("studio", group(), actor().run.id, actor().run.id, [
    RunId(max),
    actor().run.id,
  ])
}

fn pending() -> Task {
  Task(
    "studio",
    group(),
    TaskId(nil),
    actor().run.id,
    TaskBody(namespace_oid),
    Pending([TaskId(namespace_url)]),
  )
}

fn changed() -> Error(AgentError) {
  Conflict(
    "Team state changed",
    AgentError(Some(actor().run.id), None, TeamChanged),
  )
}

fn commands() -> TaskStore {
  TaskStore(
    actor(),
    fn(_, _, _) { panic as "Unexpected enrollment" },
    fn(_, _, _) { panic as "Unexpected task change" },
    fn(_, _) { panic as "Unexpected task read" },
  )
}

fn with_roster(roster: Roster) -> TaskStore {
  TaskStore(..commands(), enroll: fn(_, _, _) { Ok(roster) })
}

fn with_saved_task(task: Task) -> TaskStore {
  TaskStore(..commands(), save: fn(_, _, _) { Ok(Some(task)) })
}

fn with_tasks(tasks: List(Task)) -> TaskStore {
  TaskStore(..commands(), load: fn(_, _) { Ok(tasks) })
}

fn participant(name: String) -> Agent(Nil, String, String) {
  agent(name:) |> model(Model("example", "local", ModelOptions([])))
}

fn supervisor() -> Agent(Nil, String, String) {
  participant("supervisor")
}

fn author() -> Agent(Nil, String, String) {
  participant("author")
}

fn reviewer() -> Agent(Nil, String, Int) {
  participant("reviewer") |> output(integer_schema())
}

fn lead_pin() -> Pin {
  Pin(create_agent_ref(nil), DefinitionVersion("v1"))
}

fn author_pin() -> Pin {
  Pin(create_agent_ref(max), DefinitionVersion("writer-v2"))
}

fn reviewer_pin() -> Pin {
  Pin(create_agent_ref(namespace_url), DefinitionVersion("reviewer-v3"))
}

fn definitions() -> Config(Nil) {
  let report =
    Definition(
      reviewer_pin().version,
      Codec(json.string, decode.string),
      Codec(json.int, decode.int),
    )
  create_config()
  |> add_provider(adapter())
  |> add_agent(
    create_binding(supervisor(), reference: lead_pin().agent),
    definition: text_definition(lead_pin().version),
  )
  |> add_agent(
    create_binding(author(), reference: author_pin().agent),
    definition: text_definition(author_pin().version),
  )
  |> add_agent(
    create_binding(reviewer(), reference: reviewer_pin().agent),
    definition: report,
  )
}

fn launch() -> Team(Nil) {
  compose_team(supervisor(), author(), reviewer())
}

fn launch_plan() -> TeamPlan {
  TeamPlan("launch", lead_pin(), [author_pin(), reviewer_pin()])
}
