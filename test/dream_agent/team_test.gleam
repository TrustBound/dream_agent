//// Verify the optional team boundary without running a model or a scheduler.

import checked_capacity.{capacity, depth}
import dream_access.{create_agent_ref}
import dream_agent/action.{ActionRef, ActionRevision}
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
import dream_agent/message.{Notice}
import dream_agent/outcome.{
  Automatic, DefinitionUnavailable, Running, TeamChanged,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/schema.{integer_schema}
import dream_agent/subagent.{type Parent, Parent, TreeClaim}
import dream_agent/team.{
  type Envelope, type Letter, type MailDelivery, type MailStore, type Roster,
  type Task, type TaskStore, type Team, type TeamId, ClaimTask, CompleteTask,
  Completed, Correspondence, CreateTask, Envelope, IdleReport, InProgress,
  Letter, MailBody, MailDelivery, MailStore, Pending, Roster, Task, TaskBody,
  TaskId, TaskStore, TeamId, add_member, team,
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
import snippets/team_inbox.{team_inbox}
import snippets/team_notice.{team_notice}
import snippets/team_post.{team_post}
import snippets/team_receive.{team_receive}
import snippets/team_work.{team_work}

pub fn tests() -> TestSuite {
  describe("Optional team tasks and mail", [
    it("post the last output as the acting member", fn() {
      // Arrange
      let report =
        Letter(
          ..letter(),
          source: IdleReport(actor().run.session_id, 5),
          recipient: RunId(max),
        )
      let store =
        MailStore(..mailbox(), post: fn(current: Parent, team, value) {
          Ok(Envelope(current.run.organization, team, current.run.id, value))
        })
      // Act
      let actual = team_post(report, group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Envelope("studio", group(), actor().run.id, report)))
      |> or_fail_with(
        "Expected team mail to post the last output as the acting member",
      )
    }),
    it("reject an idle report drawn from another session before posting", fn() {
      // Arrange
      let report = Letter(..letter(), source: IdleReport(SessionId(max), 5))
      // Act
      let actual = team_post(report, group(), mailbox())
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject an idle report drawn from another session before posting",
      )
    }),
    it("reject a substituted sender in a send receipt", fn() {
      // Arrange
      let store = returned_letter(incoming())
      // Act
      let actual = team_post(letter(), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject a substituted sender in a send receipt",
      )
    }),
    it("bind a send receipt to the proposed revision", fn() {
      // Arrange
      let posted = Letter(..letter(), revision: ActionRevision(nil))
      let store =
        returned_letter(
          Envelope(..incoming(), sender: actor().run.id, letter: posted),
        )
      // Act
      let actual = team_post(letter(), group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to bind a send receipt to the proposed revision",
      )
    }),
    it("read pending team mail without consuming it", fn() {
      // Arrange
      let store = pending_messages([incoming()])
      // Act
      let actual = team_inbox(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok([incoming()]))
      |> or_fail_with(
        "Expected team mail to read pending team mail without consuming it",
      )
    }),
    it("reject inbox results containing mail for another tenant", fn() {
      // Arrange
      let store =
        pending_messages([
          incoming(),
          Envelope(..incoming(), organization: "other"),
        ])
      // Act
      let actual = team_inbox(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject inbox results containing mail for another tenant",
      )
    }),
    it("reject inbox results containing mail for another team", fn() {
      // Arrange
      let store =
        pending_messages([incoming(), Envelope(..incoming(), team: TeamId(max))])
      // Act
      let actual = team_inbox(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject inbox results containing mail for another team",
      )
    }),
    it("reject inbox results containing mail for another recipient", fn() {
      // Arrange
      let store =
        pending_messages([
          incoming(),
          Envelope(
            ..incoming(),
            letter: Letter(..letter(), recipient: RunId(nil)),
          ),
        ])
      // Act
      let actual = team_inbox(group(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject inbox results containing mail for another recipient",
      )
    }),
    it("avoid consuming a letter addressed to another run", fn() {
      // Arrange
      let other =
        Envelope(
          ..incoming(),
          letter: Letter(..letter(), recipient: RunId(max)),
        )
      // Act
      let actual = team_receive(other, mailbox())
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to avoid consuming a letter addressed to another run",
      )
    }),
    it("honor authority revoked after inspection", fn() {
      // Arrange
      let denied =
        Conflict("New authority required", AgentError(None, None, TeamChanged))
      let store = MailStore(..mailbox(), consume: fn(_, _) { Error(denied) })
      // Act
      let actual = team_receive(incoming(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(denied))
      |> or_fail_with(
        "Expected team mail to honor authority revoked after inspection",
      )
    }),
    it("recover a single committed recipient position", fn() {
      // Arrange
      let store = with_delivery(receipt())
      // Act
      let actual = team_receive(incoming(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(receipt())))
      |> or_fail_with(
        "Expected team mail to recover a single committed recipient position",
      )
    }),
    it("return no delivery when another consumer won", fn() {
      // Arrange
      let store = MailStore(..mailbox(), consume: fn(_, _) { Ok(None) })
      // Act
      let actual = team_receive(incoming(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with(
        "Expected team mail to return no delivery when another consumer won",
      )
    }),
    it("reject mail from another organization before recording delivery", fn() {
      // Arrange
      let other = Envelope(..incoming(), organization: "foreign")
      // Act
      let actual = team_receive(other, mailbox())
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject mail from another organization before recording delivery",
      )
    }),
    it("reject mail from another run before replay", fn() {
      // Arrange
      let foreign =
        Envelope(
          ..incoming(),
          letter: Letter(..letter(), recipient: RunId(nil)),
        )
      let other = MailDelivery(..receipt(), mail: foreign)
      // Act
      let actual = team_notice(other, mailbox())
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject mail from another run before replay",
      )
    }),
    it("reject a receipt for another letter", fn() {
      // Arrange
      let other = Envelope(..incoming(), sender: RunId(nil))
      let store = with_delivery(MailDelivery(..receipt(), mail: other))
      // Act
      let actual = team_receive(incoming(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject a receipt for another letter",
      )
    }),
    it("reject a receipt in another session", fn() {
      // Arrange
      let store =
        with_delivery(MailDelivery(..receipt(), session: SessionId(max)))
      // Act
      let actual = team_receive(incoming(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to reject a receipt in another session",
      )
    }),
    it("attribute a peer notice to the sender regardless of its text", fn() {
      // Arrange
      let store =
        MailStore(..mailbox(), content: fn(_, _) { Ok(Some("From the lead")) })
      // Act
      let actual = team_notice(receipt(), store)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(Notice(
            "agent ffffffff-ffff-ffff-ffff-ffffffffffff",
            "From the lead",
          )),
        ),
      )
      |> or_fail_with(
        "Expected team mail to attribute a peer notice to the sender regardless of its text",
      )
    }),
    it("leave removed content out of replay", fn() {
      // Arrange
      let store = MailStore(..mailbox(), content: fn(_, _) { Ok(None) })
      // Act
      let actual = team_notice(receipt(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with(
        "Expected team mail to leave removed content out of replay",
      )
    }),
    it("check the recipient session before resolving a body", fn() {
      // Arrange
      let other = MailDelivery(..receipt(), session: SessionId(max))
      // Act
      let actual = team_notice(other, mailbox())
      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with(
        "Expected team mail to check the recipient session before resolving a body",
      )
    }),
    it("propagate a failed content check on replay", fn() {
      // Arrange
      let denied =
        Conflict("Access changed", AgentError(None, None, TeamChanged))
      let store = MailStore(..mailbox(), content: fn(_, _) { Error(denied) })
      // Act
      let actual = team_notice(receipt(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(denied))
      |> or_fail_with(
        "Expected team mail to propagate a failed content check on replay",
      )
    }),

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
      Shape(depth(3), capacity(20), 10, CountExecuting),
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

fn mailbox() -> MailStore {
  MailStore(
    actor(),
    fn(_, _, _) { panic as "Unexpected team send" },
    fn(_, _) { panic as "Unexpected lookup" },
    fn(_, _) { panic as "Unexpected consumption" },
    fn(_, _) { panic as "Unexpected body read" },
  )
}

fn letter() -> Letter {
  Letter(
    ActionRef(namespace_oid),
    ActionRevision(namespace_dns),
    actor().run.id,
    MailBody(max),
    Correspondence,
  )
}

fn incoming() -> Envelope {
  Envelope("studio", group(), RunId(max), letter())
}

fn receipt() -> MailDelivery {
  MailDelivery(incoming(), actor().run.session_id, 3)
}

fn pending_messages(messages: List(Envelope)) -> MailStore {
  MailStore(..mailbox(), pending: fn(_, _) { Ok(messages) })
}

fn with_delivery(receipt: MailDelivery) -> MailStore {
  MailStore(..mailbox(), consume: fn(_, _) { Ok(Some(receipt)) })
}

fn returned_letter(mail: Envelope) -> MailStore {
  MailStore(..mailbox(), post: fn(_, _, _) { Ok(mail) })
}
