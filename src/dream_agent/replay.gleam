//// Plan recovery from one authorized journal entry. The planner has no
//// executor, model, store or clock. Its result never grants write authority.

import dream_access.{type AgentRef}
import dream_agent/action.{
  type ActionRef, type ActionRevision, type AttemptId, type Lookup,
}
import dream_agent/goal.{type EvidenceRef}
import dream_agent/identity.{type DecisionId, type DefinitionVersion, type RunId}

/// The binding recorded with a step. A workflow key includes its iteration.
pub type Binding {
  /// An ordinary agent step.
  AgentDefinition(agent: AgentRef, version: DefinitionVersion)
  /// An invocation in a pinned workflow definition.
  WorkflowInvocation(agent: AgentRef, version: DefinitionVersion, key: String)
  /// A positional child in a typed sequence. Keep separate from named steps.
  StageInvocation(agent: AgentRef, version: DefinitionVersion, key: String)
}

/// Result of the host checking the current run and audience. Supply this
/// from trusted state, independently of what was authorized at dispatch.
pub type Access {
  /// Current authority or source access is insufficient.
  AccessDenied
  /// An ended run may collect evidence but cannot restart through replay.
  RunClosed
  /// The historical definition cannot be loaded.
  MissingDefinition
  /// The authorized definition and invocation resolved for this step.
  Authorized(binding: Binding)
}

/// Availability of the content required to interpret a recorded result.
pub type Content(output) {
  /// The checked output, including Nil when the step has no body.
  Available(output)
  /// A required body is gone. The fact of completion remains.
  Removed
}

/// Stable business identity and the exact action revision.
pub type Effect {
  /// Neither a provider call ID nor an attempt can replace this identity.
  Effect(action: ActionRef, revision: ActionRevision)
}

/// Evidence retrieved independently of the journal. The integration verifies
/// authenticity and scope before supplying a confirmed receipt.
pub type Evidence(output) {
  /// Read-only status has not been requested.
  Unchecked
  /// A lookup alone does not establish success, even for Observed.
  Checked(lookup: Lookup)
  /// An independently confirmed outcome for the stated revision.
  Confirmed(effect: Effect, receipt: EvidenceRef, content: Content(output))
  /// The integration previously persisted a remote task handle.
  RemoteTask(task_id: String)
}

/// A durable fact to reconcile under its original binding.
pub type Entry(output) {
  /// A committed result. Its referenced content can have been removed.
  Finished(content: Content(output))
  /// A call may have incurred charges before the response was recorded.
  PendingModel(attempts: List(AttemptId))
  /// A tool or workflow effect may have been applied.
  PendingEffect(effect: Effect, evidence: Evidence(output))
  /// The original question or review remains open.
  PendingDecision(id: DecisionId)
  /// A committed answer has not been consumed yet.
  AnswerReady(id: DecisionId)
  /// The original child may already have completed.
  PendingChild(id: RunId)
}

/// A recovery instruction. There is deliberately no dispatch operation.
pub type Replay(output) {
  /// Reuse the authorized completed step.
  UseRecorded(output)
  /// Restore the confirmed outcome without repeating the operation.
  UseReceipt(effect: Effect, receipt: EvidenceRef, output: output)
  /// A completed fact survives, but the required body is unavailable.
  ContentUnavailable
  /// Retain the receipt even when the result body has been removed.
  ReceiptWithoutContent(effect: Effect, receipt: EvidenceRef)
  /// Stop before disclosing history to the wrong audience.
  Withhold
  /// Keep a terminal run closed.
  KeepClosed
  /// Require the pinned definition and exact invocation.
  RequireDefinition
  /// Check charges, correlation and outstanding exposure before admission.
  ReconcileModel(attempts: List(AttemptId))
  /// Seek independently authorized read-only status for this exact intent.
  CheckStatus(effect: Effect)
  /// Preserve unsupported, inconclusive or observed evidence for evaluation.
  Unresolved(effect: Effect, lookup: Lookup)
  /// A receipt is bound to another action or revision.
  EvidenceMismatch
  /// Resume observation of an existing task.
  PollTask(effect: Effect, task_id: String)
  /// Restore the same question, review policy and scheduled timers.
  RestoreDecision(id: DecisionId)
  /// Resolve once through the durable wake-up transaction.
  ReconcileAnswer(id: DecisionId)
  /// Reconcile the original child before considering any further work.
  ReconcileChild(id: RunId)
}

/// Check the pinned binding before planning any recovery. The host must
/// recheck live authority and ownership before applying a plan.
///
/// ### Plan recovery for an unfinished effect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_effect.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/replay.{
///   type Access, type Binding, type Effect, type Evidence, type Replay,
///   PendingEffect, build_replay,
/// }
///
/// pub fn recover_effect(
///   effect: Effect,
///   evidence: Evidence(output),
///   pinned binding: Binding,
///   under access: Access,
/// ) -> Replay(output) {
///   build_replay(PendingEffect(effect, evidence), pinned: binding, under: access)
/// }
/// ```
pub fn build_replay(
  entry: Entry(output),
  pinned binding: Binding,
  under access: Access,
) -> Replay(output) {
  case access {
    AccessDenied -> Withhold
    RunClosed -> KeepClosed
    MissingDefinition -> RequireDefinition
    Authorized(resolved) -> validate_binding(entry, binding, resolved)
  }
}

fn validate_binding(
  entry: Entry(output),
  recorded: Binding,
  resolved: Binding,
) -> Replay(output) {
  case recorded == resolved {
    False -> RequireDefinition
    True -> route_entry(entry)
  }
}

fn route_entry(entry: Entry(output)) -> Replay(output) {
  case entry {
    Finished(Available(output)) -> UseRecorded(output)
    Finished(Removed) -> ContentUnavailable
    PendingModel(attempts) -> ReconcileModel(attempts)
    PendingEffect(effect, evidence) -> route_effect(effect, evidence)
    PendingDecision(id) -> RestoreDecision(id)
    AnswerReady(id) -> ReconcileAnswer(id)
    PendingChild(id) -> ReconcileChild(id)
  }
}

fn route_effect(effect: Effect, evidence: Evidence(output)) -> Replay(output) {
  case evidence {
    Unchecked -> CheckStatus(effect)
    Checked(lookup) -> Unresolved(effect, lookup)
    RemoteTask(task_id) -> PollTask(effect, task_id)
    Confirmed(actual, _, _) if actual != effect -> EvidenceMismatch
    Confirmed(_, receipt, Available(output)) ->
      UseReceipt(effect, receipt, output)
    Confirmed(_, receipt, Removed) -> ReceiptWithoutContent(effect, receipt)
  }
}
