//// Validate a proposed workflow migration without running a step or writing
//// to storage. Resolve both descriptors and the full authorized inventory
//// from trusted storage before calling this module.

import dream_agent/access.{type ToolRef}
import dream_agent/action.{type AttemptId}
import dream_agent/config.{type Pin}
import dream_agent/identity.{type DecisionId, type RunId, type SessionId}
import dream_agent/replay.{type Effect}
import dream_agent/workflow.{type StepKey}
import dream_uuid.{type Uuid}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/list.{try_fold, try_map}
import gleam/result.{try}
import gleam/set.{type Set, contains, insert as add, new as empty}
import gleam/time/timestamp.{type Timestamp}

/// A registered codec identity. Change it when the representation changes.
pub type CodecRef {
  /// Resolve against the authorized version catalog.
  CodecRef(Uuid)
}

/// The part of a step that must retain its meaning across a rename.
pub type Operation {
  /// Stable registered operation and argument binding.
  Named(Uuid)
  /// Preserve the selected child definition.
  Child(Pin)
  /// Preserve the reducer as well as the ordered input links.
  Join(Uuid)
  /// Preserve the decision identity. Authority is checked again at commit.
  AwaitDecision(DecisionId)
  /// Keep the original timer and absolute due time.
  Timer(Uuid, Timestamp)
  /// Preserve both the stable tool and exact approved action revision.
  Write(ToolRef, Effect)
}

/// A target explicitly carries forward the original work and receipts.
pub type Progress {
  /// No dispatch has been committed.
  Pending
  /// The original attempt remains outstanding. Do not dispatch again.
  InFlight(AttemptId)
  /// Original journal position, even if the body was removed.
  Completed(SessionId, sequence: Int)
  /// A resolution is required before a move.
  Unresolved
}

/// A trusted descriptor for a single invocation including loop position.
pub type Invocation {
  /// List dependencies in their consuming order.
  Invocation(
    step: StepKey,
    input: CodecRef,
    output: CodecRef,
    operation: Operation,
    progress: Progress,
    dependencies: List(StepKey),
  )
}

/// Include only completed and outstanding invocations. Future steps that
/// have never been scheduled can be inserted in the new definition.
pub type History {
  /// Both sides must identify the same tenant and paused run.
  History(
    organization: String,
    run: RunId,
    workflow: Pin,
    steps: List(Invocation),
  )
}

/// An explicit source and target, independent of list order.
pub type Mapping {
  /// A stored step can be carried to only one target.
  Mapping(source: StepKey, target: StepKey)
}

/// A failed check names the affected identity without disclosing payloads.
pub type Conflict {
  /// The run or pinned definition does not match the inventory.
  WrongScope
  /// The same invocation was specified more than once.
  Ambiguous
  /// A required invocation or mapping is absent.
  Missing
  /// A binding, codec, progress fact or ordered dependency changed.
  Incompatible
  /// An uncertain outcome must be reconciled separately.
  NeedsResolution
}

/// Validation is evidence only. It grants no authority to resume.
pub type Validation {
  /// Both definition snapshots and the mapping agree.
  Compatible
  /// Preserve the paused version and report the relevant step.
  Rejected(StepKey, Conflict)
  /// Even empty histories must belong to the same tenant and run.
  DifferentRun
}

type Index {
  Index(links: Dict(StepKey, StepKey), used: Set(StepKey))
}

type Problem {
  Problem(StepKey, Conflict)
}

/// Compare versioned invocation inventories without trusting list order.
/// Supply original receipt coordinates even for completed external effects.
///
/// ### Check the proposed migration <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_mapping.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/transition.{
///   type History, type Mapping, type Validation, validate_mapping,
/// }
///
/// pub fn check_transition(
///   recorded: History,
///   proposed: History,
///   mapping: List(Mapping),
/// ) -> Validation {
///   validate_mapping(recorded, target: proposed, mapping:)
/// }
/// ```
pub fn validate_mapping(
  original: History,
  target target: History,
  mapping mapping: List(Mapping),
) -> Validation {
  case
    #(original.organization, original.run) == #(target.organization, target.run)
  {
    False -> DifferentRun
    True -> get_validation(check_mapping(original, target, mapping))
  }
}

fn get_validation(result) {
  case result {
    Ok(Nil) -> Compatible
    Error(Problem(step, reason)) -> Rejected(step, reason)
  }
}

fn check_mapping(original: History, target: History, mapping) {
  use sources <- try(build_inventory(original))
  use destinations <- try(build_inventory(target))
  let initial = Index(new(), empty())
  use index <- try(
    try_fold(mapping, initial, fn(index, item) {
      add_mapping(index, item, sources, destinations)
    }),
  )
  use Nil <- try(
    try_fold(original.steps, Nil, fn(_checked, item) {
      check_step(item, index.links, destinations)
    }),
  )
  try_fold(target.steps, Nil, fn(_checked, item) {
    check_target(item, index.used)
  })
}

fn build_inventory(history: History) {
  try_fold(history.steps, new(), fn(index, item) {
    add_step(index, item, history)
  })
}

fn add_step(steps, step: Invocation, history: History) {
  let key = step.step
  let scope = #(history.organization, history.run, history.workflow)
  check_scope(steps, step, key, scope)
}

fn check_scope(steps, step, key: StepKey, scope) {
  case
    #(key.organization, key.run, key.workflow) == scope,
    has_key(steps, key)
  {
    False, _ -> Error(Problem(key, WrongScope))
    _, True -> Error(Problem(key, Ambiguous))
    True, False -> Ok(insert(steps, key, step))
  }
}

fn add_mapping(index: Index, link: Mapping, sources, targets) {
  use Nil <- try(check_link(
    link.source,
    has_key(sources, link.source),
    has_key(index.links, link.source),
  ))
  use Nil <- try(check_link(
    link.target,
    has_key(targets, link.target),
    contains(index.used, link.target),
  ))
  Ok(Index(
    insert(index.links, link.source, link.target),
    add(index.used, link.target),
  ))
}

fn check_link(key, exists, duplicate) {
  case exists, duplicate {
    False, _ -> Error(Problem(key, Missing))
    _, True -> Error(Problem(key, Ambiguous))
    True, False -> Ok(Nil)
  }
}

fn check_target(step: Invocation, used) {
  check_link(step.step, contains(used, step.step), False)
}

fn check_step(step: Invocation, links, targets) {
  use key <- try(find_key(step.step, links))
  use dependencies <- try(try_map(step.dependencies, find_key(_, links)))
  use target <- try(find_key(key, targets))
  let carried = Invocation(..step, step: key, dependencies:)
  check_progress(step, carried, target)
}

fn check_progress(step: Invocation, carried, target) {
  case step.progress, carried == target {
    Unresolved, _ -> Error(Problem(step.step, NeedsResolution))
    _, False -> Error(Problem(step.step, Incompatible))
    _, True -> Ok(Nil)
  }
}

fn find_key(key, links) {
  case get(links, key) {
    Error(Nil) -> Error(Problem(key, Missing))
    Ok(target) -> Ok(target)
  }
}
