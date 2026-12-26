//// Shared execution and decision values. Finishing execution says nothing
//// about whether an evaluator has checked the goal or judged it achieved.

import dream_access.{type AgentRef, type Approval, type RuleFault}
import dream_agent/failure.{
  type ConfigFault, type EmbeddingFailure, type IsolationFault, type McpFailure,
  type MigrationFault, type ProviderFailure, type RemoteAgentFailure,
  type SandboxFailure, type SchemaFault, type WorkflowFailure,
}
import dream_agent/identity.{type DecisionId, type RuleId, type RunId}
import dream_agent/limit.{type BudgetScope, type Limit}
import dream_uuid.{type ParseError}
import gleam/dynamic.{type Dynamic}
import gleam/json.{type DecodeError, type Json}
import gleam/otp/actor.{type StartError}
import gleam/time/timestamp.{type Timestamp}

/// Who advances the run.
pub type Driver {
  /// A caller requests each advance.
  Manual
  /// The runtime drives available work.
  Automatic
}

/// The current state of execution.
pub type RunStatus {
  /// Created before the first step.
  Ready
  /// Processing an execution unit.
  Running
  /// Waiting for external work.
  Waiting(on: List(Wait))
  /// A terminal execution disposition.
  Finished(Outcome)
}

/// Work that can unblock a parked run.
pub type Wait {
  /// A decision must be resolved.
  WaitingForDecision(DecisionId)
  /// A child run is active.
  WaitingForAgent(RunId)
  /// A scheduled time has not yet arrived.
  WaitingForTimer(until: Timestamp)
  /// An external task is active.
  WaitingForTask(server: String, task_id: String)
  /// Waiting for provider capacity.
  ProviderTurn
}

/// A completed execution’s output.
pub type Output {
  /// Textual result.
  TextOutput(text: String)
  /// Structured result.
  JsonOutput(value: Json)
}

/// A terminal execution result, independent of any goal assessment.
pub type Outcome {
  /// Execution finished and produced output.
  Completed(output: Output)
  /// The model declined the request.
  Refused(message: String)
  /// A recorded constraint stopped execution.
  StoppedAtLimit(Limit)
  /// Output validation did not succeed.
  OutputInvalid(attempts: Int)
  /// A guardrail stopped the run.
  TrippedGuardrail(name: String, reason: String)
  /// An identified party cancelled the run.
  Cancelled(by: String, reason: String)
  /// Execution failed for a typed reason.
  Failed(Reason)
}

/// A disposition without output, actor details or developer diagnostics.
pub type ExecutionSummary {
  /// Execution finished and produced output.
  ExecutionCompleted
  /// The model declined the request.
  ExecutionRefused
  /// A recorded constraint stopped execution.
  ExecutionStoppedAtLimit
  /// Output validation did not succeed.
  ExecutionOutputInvalid
  /// A guardrail stopped the run.
  ExecutionTrippedGuardrail
  /// An identified party cancelled the run.
  ExecutionCancelled
  /// Execution failed for a typed reason.
  ExecutionFailed
}

/// How the decision closed.
pub type DecisionOutcome {
  /// Approved without edits.
  DecisionApproved
  /// Approved after revision.
  DecisionApprovedEdited
  /// The reviewer refused.
  DecisionDenied
  /// A question received an answer.
  DecisionAnswered
  /// An explicit policy supplied the answer.
  DecisionDefaulted
  /// The decision expired.
  DecisionTimedOut
  /// The decision was cancelled.
  DecisionCancelled
}

/// The kind of event in a run history.
pub type StepKind {
  /// Input arrived.
  UserMessageStep
  /// A provider call.
  ModelCallStep
  /// A tool invocation.
  ToolCallStep
  /// A decision event.
  DecisionStep
  /// A child started.
  AgentSpawnedStep
  /// An agent reported a result.
  AgentReportStep
  /// A notice arrived.
  NoticeStep
  /// Context was compacted.
  CompactionStep
  /// A workflow transition.
  WorkflowStep
  /// A timer event.
  TimerStep
  /// A cancellation.
  CancelStep
  /// Execution finished.
  RunFinishedStep
}

/// Why a step reply could not be applied.
pub type ReplyMismatch {
  /// The reply belongs to another execution.
  WrongExecution
  /// The requested step differs.
  WrongStep
  /// The reply belongs to another branch.
  WrongBranch
  /// Tool results do not match the request.
  InvalidToolResults
  /// The reply has the wrong answer shape.
  IncompatibleAnswer
}

/// Why the actor cannot answer the decision.
pub type AnswerRefusal {
  /// The actor belongs to another organization.
  WrongOrganization
  /// Current membership lacks a required role.
  RoleMissing(needed: String)
  /// The actor is not the current assignee.
  NotAssignee
}

/// The typed cause retained when an operation fails.
pub type Reason {
  /// A named check rejected the effective input or output. Keep the reason private.
  GuardrailRejected(name: String, reason: String)
  /// Preserve a check failure for authorized diagnostics only.
  GuardrailCrashed(name: String, cause: Dynamic)
  /// A recognized rate header could not be decoded.
  InvalidRateHeader(scope: String, name: String)
  /// The adapter supplied conflicting occurrences of a single-valued header.
  RepeatedRateHeader(scope: String, name: String)
  /// A stated request or token allowance was negative.
  InvalidAllowance
  /// The quota identity is not registered here.
  ProviderGateMissing
  /// The process coordinating provider turns has exited.
  ProviderGateStopped
  /// The turn has already closed or its caller exited.
  ProviderTurnClosed
  /// The private adapter failure and the request it belongs to.
  ProviderFailed(reference: String, failure: ProviderFailure)
  /// A scoped sandbox or backend failure.
  SandboxFailed(SandboxFailure)
  /// A connection, protocol or remote error from an MCP server.
  McpFailed(server: String, failure: McpFailure)
  /// A failed agent-to-agent exchange.
  RemoteAgentFailed(RemoteAgentFailure)
  /// A response did not match the embedding request.
  EmbeddingFailed(EmbeddingFailure)
  /// A workflow journal or replay failure.
  WorkflowFailed(WorkflowFailure)
  /// Invalid schema definition.
  ConfigInvalid(ConfigFault)
  /// Invalid schema input.
  AnswerInvalid(SchemaFault)
  /// The pinned input decoder refused the stored body.
  StoredInputInvalid(DecodeError)
  /// The pinned result decoder refused the stored body.
  StoredOutputInvalid(DecodeError)
  /// Invalid journal message.
  MessageInvalid(DecodeError)
  /// A rule could not be encoded or restored with the trusted names.
  InvalidRule(RuleId, RuleFault)
  /// An existing name resolved to a different typed operation or matcher.
  RuleBindingChanged(RuleId)
  /// A loaded editor or rule came from a different scope.
  RuleScopeMismatch
  /// A requested edit requires an existing scoped entry.
  RuleNotFound(RuleId)
  /// Run not found.
  RunNotFound
  /// The proposed helper ID was not a UUID.
  InvalidHelperId(reason: ParseError)
  /// Decision not found.
  DecisionNotFound
  /// The run has yet to produce a terminal result.
  OutputPending
  /// Run already finished.
  RunFinished(outcome: Outcome)
  /// Run state changed.
  RunChanged
  /// An enrollment or task receipt does not match the acting team.
  TeamChanged
  /// Decision already closed.
  DecisionClosed(outcome: DecisionOutcome)
  /// Decision changed.
  DecisionChanged
  /// Definition migration conflicted with current state.
  MigrationConflict
  /// The affected run reached its configured number of unexpected deaths.
  CrashThresholdReached(count: Int)
  /// Run ownership changed.
  OwnershipLost
  /// The delegated owner, grant or committed change differs.
  StandInChanged
  /// No live grant is visible to this caller.
  StandInUnavailable
  /// An independent start did not have current sponsorship or permission.
  StartRefused(reason: String)
  /// The application must resolve this requirement before a new start.
  StartReviewRequired(approval: Approval)
  /// No supervisor is registered for this name on this node.
  RuntimeNotFound
  /// Keep the original OTP failure for diagnostics.
  RuntimeStartFailed(cause: StartError)
  /// The selected supervisor exited before acknowledging the stop.
  RuntimeStopFailed(reason: Dynamic)
  /// Decision answer refused.
  AnswerRefused(AnswerRefusal)
  /// Step reply does not match the request.
  InvalidStepReply(ReplyMismatch)
  /// Edit does not match the recorded step.
  EditDoesNotFit(sequence: Int, kind: StepKind)
  /// Budget not set.
  BudgetNotSet
  /// Price not set.
  PriceNotSet(provider: String, model: String)
  /// No active registration in the requested scope.
  UnknownAgent(reference: AgentRef)
  /// Multiple bindings match the selected scope and definition version.
  AmbiguousAgent(reference: AgentRef)
  /// Unknown provider.
  UnknownProvider(name: String)
  /// The application migration copy could not be completed.
  CopyFailed(MigrationFault)
  /// A scoped startup check failed before the runtime registered.
  IsolationFailed(fault: IsolationFault)
  /// Storage schema is out of date.
  SchemaOutOfDate(found: Int, needed: Int)
  /// Definition unavailable.
  DefinitionUnavailable
  /// The current audience cannot read the journal. Keep the reason private.
  HistoryDenied(reason: String)
  /// A reply contains more than one call with the same provider ID.
  AmbiguousToolCalls
  /// Content removed.
  ContentRemoved
  /// The resolved declaration, run or provider call differs from the proposal.
  ToolBindingMismatch
  /// The task coordinator stopped without reporting a complete batch.
  ToolRunnerFailed(cause: Dynamic)
  /// The entry belongs to a different timeline from this subscription.
  FeedMismatch
  /// A named subscriber disappeared or changed process.
  SubscriberUnavailable
  /// The journal or receipt does not describe this exact model step.
  ModelStepMismatch
  /// The transition is waiting for something other than a model reply.
  ModelStepUnavailable
  /// The coordinator stopped the model worker. Check the original journal.
  ModelTaskInterrupted
  /// A local worker or coordinator failed without a trusted result.
  ModelTaskFailed
  /// The organization or its authorized budget set differs from the requested scope.
  BudgetScopeMismatch
  /// A scoped cap prevented dispatch.
  BudgetReached(scope: BudgetScope, limit: Limit)
  /// One scope supplied incompatible terms during accounting.
  BudgetChanged(scope: BudgetScope)
  /// An attempt identity has already been committed.
  AttemptConflict
  /// No model dispatch corresponds to this receipt.
  AttemptNotFound
  /// The receipt changed or belongs to another attempt.
  ReceiptConflict
  /// A negative usage count cannot reconcile a dispatch.
  InvalidUsage
  /// Cost or token exposure has no trustworthy bound.
  ExposureUnbounded
  /// Execution reached a limit.
  LimitReached(Limit)
  /// Real model call refused.
  RealModelCallRefused
  /// No further recorded exchange is available.
  PlaybackExhausted
  /// The recorder stopped before returning the requested exchange.
  PlaybackStopped
  /// Two protected fields in a request share a key.
  PlaybackKeyConflict
  /// Recording does not match the request.
  RecordingMismatch(expected: String, nearest: String)
}

/// Summarize execution without exposing the result, evidence or fault.
///
/// ### Separate execution from assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/outcome.{
///   type ExecutionSummary, Completed, TextOutput, outcome_to_summary,
/// }
///
/// pub fn summary() -> ExecutionSummary {
///   outcome_to_summary(Completed(TextOutput("private")))
/// }
/// ```
pub fn outcome_to_summary(outcome: Outcome) -> ExecutionSummary {
  case outcome {
    Completed(_) -> ExecutionCompleted
    Refused(_) -> ExecutionRefused
    StoppedAtLimit(_) -> ExecutionStoppedAtLimit
    OutputInvalid(_) -> ExecutionOutputInvalid
    TrippedGuardrail(_, _) -> ExecutionTrippedGuardrail
    Cancelled(_, _) -> ExecutionCancelled
    Failed(_) -> ExecutionFailed
  }
}
