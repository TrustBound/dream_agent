//// Typed inputs to managed execution. Constructing a command grants no
//// authority. The runtime must resolve the current binding and check the principal before dispatch.

import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{type ResultPart, type UserPart}
import dream_agent/outcome.{
  type Output, type StepKind, EditDoesNotFit, ModelCallStep, ToolCallStep,
  UserMessageStep, WorkflowStep,
}
import dream_errors.{type Error}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A request to start an agent with the authenticated principal of the harness.
/// A pure agent definition has no organization or caller.
pub type StartCommand(services, input, output) {
  /// The input must match the agent. Supply current membership in by.
  StartCommand(
    agent: AgentBinding(services, input, output),
    input: input,
    by: Principal,
  )
}

/// A new branch can change a displayed value but never an effect or approval.
pub type StepEdit {
  /// Replace the user input at the cut.
  UserMessageEdit(parts: List(UserPart))
  /// Keep the call, its outcome and all recorded effect evidence.
  ToolResultEdit(parts: List(ResultPart))
  /// Supply a new value for a stage or workflow output.
  StageOutputEdit(output: Output)
  /// Replace the whole response. Its old reasoning and signatures cannot follow it.
  AssistantTextEdit(text: String)
}

/// A source session and an inclusive position in its authorized history.
pub opaque type ForkRequest {
  /// The authenticated editor is supplied separately at execution time.
  ForkRequest(session: SessionId, sequence: Int, edit: Option(StepEdit))
}

/// The store reads the actual recorded kind at the original position.
pub type ForkPoint {
  /// An inherited start cannot acquire a later completion.
  StartedStep(kind: StepKind)
  /// A completed step can accept an edit of the corresponding kind.
  FinishedStep(kind: StepKind)
}

/// The complete operation passed to the transactional writer.
pub type ForkWrite {
  /// Derive organization and editor identity from the same principal.
  ForkWrite(
    session: SessionId,
    sequence: Int,
    by: Principal,
    edit: Option(StepEdit),
  )
}

/// Supply a trusted store with a scoped read and an atomic write. At write
/// time recheck authority, content availability and the pinned definition.
pub type ForkStore(store) {
  /// The writer must commit the new session, edit body, links and audit together.
  ForkStore(
    store: store,
    read: fn(store, SessionId, Int, Principal) ->
      Result(ForkPoint, Error(AgentError)),
    save: fn(store, ForkWrite) -> Result(SessionId, Error(AgentError)),
  )
}

/// Select an inclusive cut. Without an edit this creates a plain branch.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn fork_request(
  session session: SessionId,
  at sequence: Int,
) -> ForkRequest {
  ForkRequest(session, sequence, None)
}

/// Set the replacement at the selected position.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn set_step_edit(request: ForkRequest, edit: StepEdit) -> ForkRequest {
  ForkRequest(..request, edit: Some(edit))
}

/// Create a branch through the harness's store. This never runs a tool or
/// authorizes a subsequent continuation.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn create_fork(
  request: ForkRequest,
  store: ForkStore(store),
  by editor: Principal,
) -> Result(SessionId, Error(AgentError)) {
  use point <- try(store.read(
    store.store,
    request.session,
    request.sequence,
    editor,
  ))
  use Nil <- try(validate_edit(request, point))
  store.save(
    store.store,
    ForkWrite(request.session, request.sequence, editor, request.edit),
  )
}

fn validate_edit(
  request: ForkRequest,
  point: ForkPoint,
) -> Result(Nil, Error(AgentError)) {
  case request.edit, point {
    None, _ -> Ok(Nil)
    Some(_), StartedStep(kind) -> create_edit_error(request.sequence, kind)
    Some(edit), FinishedStep(kind) -> match_edit(request.sequence, kind, edit)
  }
}

fn match_edit(
  sequence: Int,
  kind: StepKind,
  edit: StepEdit,
) -> Result(Nil, Error(AgentError)) {
  case kind, edit {
    UserMessageStep, UserMessageEdit(_)
    | ToolCallStep, ToolResultEdit(_)
    | WorkflowStep, StageOutputEdit(_)
    | ModelCallStep, AssistantTextEdit(_)
    -> Ok(Nil)
    _, _ -> create_edit_error(sequence, kind)
  }
}

fn create_edit_error(
  sequence: Int,
  kind: StepKind,
) -> Result(Nil, Error(AgentError)) {
  Error(
    agent_error_to_dream_error(AgentError(
      None,
      None,
      EditDoesNotFit(sequence, kind),
    )),
  )
}
