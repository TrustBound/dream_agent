//// Optional shared task list and mailbox for a registered group of managed runs.
//// The application owns enrollment and policy. A task ID conveys no rights.

import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/agent.{type Agent}
import dream_agent/config.{add_team_member, create_team}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{create_run_error}
import dream_agent/identity.{type RunId, type SessionId, RunId}
import dream_agent/message.{type UserPart, Notice}
import dream_agent/outcome.{TeamChanged}
import dream_agent/subagent.{type Parent}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, to_string}
import gleam/list.{all}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/set.{contains, from_list, insert}

/// Compose agent values with one common type of application services.
pub type Team(services) =
  config.Team(services)

/// A particular registered team, independent of its name.
pub type TeamId {
  /// The harness supplies the stable identity of this enrollment.
  TeamId(Uuid)
}

/// A task within one team.
pub type TaskId {
  /// Reuse this identity on redelivery of the same task.
  TaskId(Uuid)
}

/// Reference to separately authorized, removable task content.
pub type TaskBody {
  /// Never put the actual description in an identity.
  TaskBody(Uuid)
}

/// The committed team membership at registration.
pub type Roster {
  /// Include the lead in the enrolled runs.
  Roster(
    organization: String,
    team: TeamId,
    root: RunId,
    lead: RunId,
    members: List(RunId),
  )
}

/// Current progress. Only pending tasks can have outstanding prerequisites.
pub type TaskStatus {
  /// Reconstruct these blockers from the original dependencies.
  Pending(blocked_by: List(TaskId))
  /// A successful atomic claim selected one run.
  InProgress(claimed_by: RunId)
  /// Retain the successful claimant after completion.
  Completed(claimed_by: RunId)
}

/// The authorized projection of one durable team task.
pub type Task {
  /// A body reference alone cannot retrieve content.
  Task(
    organization: String,
    team: TeamId,
    id: TaskId,
    created_by: RunId,
    body: TaskBody,
    status: TaskStatus,
  )
}

/// The actor is always derived from the current run.
pub type TaskChange {
  /// Save the original body reference and dependency links together.
  CreateTask(id: TaskId, body: TaskBody, prerequisites: List(TaskId))
  /// Only pending work with no outstanding dependencies can be claimed.
  ClaimTask(id: TaskId)
  /// Only the claimant can finish this task.
  CompleteTask(id: TaskId)
}

/// Supply this adapter only to a harness using the shared task list.
pub type TaskStore {
  /// Check the current actor and application policy in each transaction.
  /// Return None when a conditional update made no change.
  TaskStore(
    actor: Parent,
    enroll: fn(Parent, TeamId, List(RunId)) -> Result(Roster, Error(AgentError)),
    save: fn(Parent, TeamId, TaskChange) ->
      Result(Option(Task), Error(AgentError)),
    load: fn(Parent, TeamId) -> Result(List(Task), Error(AgentError)),
  )
}

/// Reference to a removable message or original output.
pub type MailBody {
  /// This identifier conveys no authority to read the source.
  MailBody(Uuid)
}

/// The origin of content sent to another team participant.
pub type MailSource {
  /// An ordinary message addressed to a registered member.
  Correspondence
  /// The member's last output, bound to its original journal position.
  IdleReport(session: SessionId, sequence: Int)
}

/// A proposed message. Only the authenticated member can be the sender.
pub type Letter {
  /// Keep the same action and revision for redelivery of this exact letter.
  Letter(
    action: ActionRef,
    revision: ActionRevision,
    recipient: RunId,
    body: MailBody,
    source: MailSource,
  )
}

/// The durable sender and destination of a letter.
pub type Envelope {
  /// No message text belongs in this record.
  Envelope(organization: String, team: TeamId, sender: RunId, letter: Letter)
}

/// A committed notice in the recipient's journal.
pub type MailDelivery {
  /// The position points to the authorized envelope even after deletion.
  MailDelivery(mail: Envelope, session: SessionId, sequence: Int)
}

/// Optional mailbox adapter. Every callback must check current authority.
/// Bind each operation to its exact actor, action, revision and sources.
pub type MailStore {
  /// Commit a wake-up with each new send and a notice with consumption.
  /// On replay verify the stored delivery and current access to the body.
  MailStore(
    actor: Parent,
    post: fn(Parent, TeamId, Letter) -> Result(Envelope, Error(AgentError)),
    pending: fn(Parent, TeamId) -> Result(List(Envelope), Error(AgentError)),
    consume: fn(Parent, Envelope) ->
      Result(Option(MailDelivery), Error(AgentError)),
    content: fn(Parent, MailDelivery) ->
      Result(Option(String), Error(AgentError)),
  )
}

/// Declare an optional team with a concrete lead. The name is for display.
///
/// ### Compose a typed team <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/compose_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/team.{type Team, add_member, team}
///
/// pub fn compose_team(
///   lead: Agent(services, input, output),
///   writer: Agent(services, String, String),
///   reviewer: Agent(services, String, Int),
/// ) -> Team(services) {
///   team(name: "launch", lead:)
///   |> add_member(writer)
///   |> add_member(reviewer)
/// }
/// ```
pub fn team(
  name name: String,
  lead lead: Agent(services, input, output),
) -> Team(services) {
  create_team(name, lead)
}

/// Add a member with its own input and output types.
///
/// ### Compose a typed team <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/compose_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/team.{type Team, add_member, team}
///
/// pub fn compose_team(
///   lead: Agent(services, input, output),
///   writer: Agent(services, String, String),
///   reviewer: Agent(services, String, Int),
/// ) -> Team(services) {
///   team(name: "launch", lead:)
///   |> add_member(writer)
///   |> add_member(reviewer)
/// }
/// ```
pub fn add_member(
  team: Team(services),
  member: Agent(services, input, output),
) -> Team(services) {
  add_team_member(team, member)
}

/// Enroll the acting lead and the specified member runs in one transaction.
/// Check the returned scope and membership against the requested enrollment.
///
/// ### Register the lead and team members <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/team.{type Roster, type TaskStore, type TeamId, save_team}
/// import dream_errors.{type Error}
///
/// pub fn register_team(
///   team: TeamId,
///   members: List(RunId),
///   store: TaskStore,
/// ) -> Result(Roster, Error(AgentError)) {
///   save_team(team, store, members:)
/// }
/// ```
pub fn save_team(
  team: TeamId,
  store: TaskStore,
  members members: List(RunId),
) -> Result(Roster, Error(AgentError)) {
  let actor = store.actor
  use roster <- try(store.enroll(actor, team, members))
  let expected = #(
    actor.run.organization,
    team,
    actor.claim.root,
    actor.run.id,
    insert(from_list(members), actor.run.id),
  )
  let actual = #(
    roster.organization,
    roster.team,
    roster.root,
    roster.lead,
    from_list(roster.members),
  )
  case actual == expected {
    True -> Ok(roster)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

/// Save a task or apply a conditional transition. Only a returned claim
/// for this run indicates that work was acquired.
///
/// ### Change a team task <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_change.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{
///   type Task, type TaskChange, type TaskStore, type TeamId, save_task,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn team_change(
///   change: TaskChange,
///   team: TeamId,
///   store: TaskStore,
/// ) -> Result(Option(Task), Error(AgentError)) {
///   save_task(change, store, team:)
/// }
/// ```
pub fn save_task(
  change: TaskChange,
  store: TaskStore,
  team team: TeamId,
) -> Result(Option(Task), Error(AgentError)) {
  let actor = store.actor
  use saved <- try(store.save(actor, team, change))
  case saved {
    None -> Ok(None)
    Some(task) -> validate_change(task, actor, team, change)
  }
}

/// Return the authorized list with its outstanding dependencies.
///
/// ### Read team work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{type Task, type TaskStore, type TeamId, load_tasks}
/// import dream_errors.{type Error}
///
/// pub fn team_work(
///   team: TeamId,
///   store: TaskStore,
/// ) -> Result(List(Task), Error(AgentError)) {
///   load_tasks(team, store)
/// }
/// ```
pub fn load_tasks(
  team: TeamId,
  store: TaskStore,
) -> Result(List(Task), Error(AgentError)) {
  let actor = store.actor
  use tasks <- try(store.load(actor, team))
  case all(tasks, match_team(_, actor, team)) {
    True -> Ok(tasks)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

/// Save a message as the current member. For an idle report the store
/// must verify the last output and the registered lead before committing.
///
/// ### Post a team letter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{
///   type Envelope, type Letter, type MailStore, type TeamId, save_message,
/// }
/// import dream_errors.{type Error}
///
/// pub fn team_post(
///   letter: Letter,
///   team: TeamId,
///   store: MailStore,
/// ) -> Result(Envelope, Error(AgentError)) {
///   save_message(letter, store, team:)
/// }
/// ```
pub fn save_message(
  letter: Letter,
  store: MailStore,
  team team: TeamId,
) -> Result(Envelope, Error(AgentError)) {
  let actor = store.actor
  use Nil <- try(require_source(letter.source, actor))
  use saved <- try(store.post(actor, team, letter))
  case saved == Envelope(actor.run.organization, team, actor.run.id, letter) {
    True -> Ok(saved)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

/// Inspect pending messages authorized for this member without consuming them.
///
/// ### Read pending team mail <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_inbox.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{
///   type Envelope, type MailStore, type TeamId, load_messages,
/// }
/// import dream_errors.{type Error}
///
/// pub fn team_inbox(
///   team: TeamId,
///   store: MailStore,
/// ) -> Result(List(Envelope), Error(AgentError)) {
///   load_messages(team, store)
/// }
/// ```
pub fn load_messages(
  team: TeamId,
  store: MailStore,
) -> Result(List(Envelope), Error(AgentError)) {
  let actor = store.actor
  use messages <- try(store.pending(actor, team))
  case all(messages, match_recipient(_, actor, team)) {
    True -> Ok(messages)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

/// Recheck authority and consume a pending message exactly once. None
/// means no pending entry was taken. Recover committed notices by position.
///
/// ### Record a team delivery <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_receive.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{
///   type Envelope, type MailDelivery, type MailStore, save_delivery,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn team_receive(
///   mail: Envelope,
///   store: MailStore,
/// ) -> Result(Option(MailDelivery), Error(AgentError)) {
///   save_delivery(mail, store)
/// }
/// ```
pub fn save_delivery(
  mail: Envelope,
  store: MailStore,
) -> Result(Option(MailDelivery), Error(AgentError)) {
  let actor = store.actor
  use Nil <- try(require_recipient(mail, actor))
  use taken <- try(store.consume(actor, mail))
  case taken {
    None -> Ok(None)
    Some(receipt) -> validate_delivery(receipt, actor, mail)
  }
}

/// Resolve content for a committed notice under current permissions.
/// The sender label comes from the enrolled run. Removed content gives None.
///
/// ### Read an authorized team notice <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_notice.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/team.{type MailDelivery, type MailStore, load_notice}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn team_notice(
///   receipt: MailDelivery,
///   store: MailStore,
/// ) -> Result(Option(UserPart), Error(AgentError)) {
///   load_notice(receipt, store)
/// }
/// ```
pub fn load_notice(
  receipt: MailDelivery,
  store: MailStore,
) -> Result(Option(UserPart), Error(AgentError)) {
  let actor = store.actor
  use Nil <- try(require_recipient(receipt.mail, actor))
  use Nil <- try(require_session(receipt.session, actor))
  use content <- try(store.content(actor, receipt))
  let RunId(sender) = receipt.mail.sender
  case content {
    None -> Ok(None)
    Some(text) -> Ok(Some(Notice("agent " <> to_string(sender), text)))
  }
}

fn require_source(
  source: MailSource,
  actor: Parent,
) -> Result(Nil, Error(AgentError)) {
  case source {
    IdleReport(session, _) -> require_session(session, actor)
    Correspondence -> Ok(Nil)
  }
}

fn require_session(
  session: SessionId,
  actor: Parent,
) -> Result(Nil, Error(AgentError)) {
  case session == actor.run.session_id {
    True -> Ok(Nil)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

fn match_recipient(mail: Envelope, actor: Parent, team: TeamId) -> Bool {
  mail.team == team && is_addressed(mail, actor)
}

fn require_recipient(
  mail: Envelope,
  actor: Parent,
) -> Result(Nil, Error(AgentError)) {
  case is_addressed(mail, actor) {
    True -> Ok(Nil)
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

fn validate_delivery(
  receipt: MailDelivery,
  actor: Parent,
  mail: Envelope,
) -> Result(Option(MailDelivery), Error(AgentError)) {
  use Nil <- try(require_session(receipt.session, actor))
  case receipt.mail == mail {
    True -> Ok(Some(receipt))
    False -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

fn is_addressed(mail: Envelope, actor: Parent) -> Bool {
  #(mail.organization, mail.letter.recipient)
  == #(actor.run.organization, actor.run.id)
}

fn match_team(task: Task, actor: Parent, team: TeamId) -> Bool {
  #(task.organization, task.team) == #(actor.run.organization, team)
}

fn validate_change(
  task: Task,
  actor: Parent,
  team: TeamId,
  change: TaskChange,
) -> Result(Option(Task), Error(AgentError)) {
  case
    match_team(task, actor, team),
    task.id == change.id,
    match_status(task, change, actor.run.id)
  {
    True, True, True -> Ok(Some(task))
    _, _, _ -> Error(create_run_error(actor.run.id, TeamChanged))
  }
}

fn match_status(task: Task, change: TaskChange, actor: RunId) -> Bool {
  case change, task.status {
    CreateTask(_, body, requirements), Pending(blockers) ->
      match_creation(task, actor, body, requirements, blockers)
    ClaimTask(_), InProgress(owner) | CompleteTask(_), Completed(owner) ->
      actor == owner
    _, _ -> False
  }
}

fn match_creation(
  task: Task,
  actor: RunId,
  body: TaskBody,
  requirements: List(TaskId),
  blockers: List(TaskId),
) -> Bool {
  let dependencies = from_list(requirements)
  case #(task.created_by, task.body) == #(actor, body) {
    True -> all(blockers, contains(dependencies, _))
    False -> False
  }
}
