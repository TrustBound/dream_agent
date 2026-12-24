//// Describe the run mode and turn a Dream Access review into pending work.
//// Only the harness can combine requirements or grant permission to act.

import dream_access.{
  type Approval, type Matcher, type ReviewPolicyRef, AnsweredBy, ByPolicy,
  Outstanding, create_review_requirement,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{DuplicateReviewSchedule}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/provider.{type Model}
import dream_errors.{type Error}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/list.{map, reverse, try_fold}
import gleam/option.{None}
import gleam/result.{try}
import gleam/time/duration.{type Duration}
import gleam/time/timestamp.{type Timestamp, add}

/// A driver setting. It cannot override a denial or confer authority.
pub type Mode {
  /// Preserve the access decision.
  Standard
  /// Refuse operations that need review.
  DenyInsteadOfAsking
  /// Permit planning and read-only work subject to the access rules.
  PlanOnly
  /// Name a classifier for the driver to consult without bypassing the rules.
  ModelReviewed(model: Model)
}

/// A resolved plan decision. The trusted adapter reads the approved mode
/// or denial message from the authorized answer for this plan version.
pub type PlanAnswer {
  /// Switch only to the mode explicitly selected by the reviewer.
  PlanApproved(mode: Mode)
  /// Keep planning and return the permitted feedback to the model.
  PlanDenied(message: String)
}

/// A named reviewer and the timeline supplied by the harness.
pub opaque type ReviewSchedule {
  /// An exact policy version distinguishes schedules for the same reviewer.
  ReviewSchedule(
    reference: ReviewPolicyRef,
    reviewer: Matcher,
    entries: List(Entry),
  )
}

/// A pending requirement. No constructor represents a successful review.
pub type ReviewPlan {
  /// An ordinary Dream Access reviewer with no scheduled events.
  MatchReviewer(reviewer: Matcher)
  /// Resolve the exact policy with the harness. Keep it pending if unavailable.
  CheckPolicy(reference: ReviewPolicyRef)
  /// Keep this version with the reviewer and each scheduled action.
  ScheduledReview(
    reference: ReviewPolicyRef,
    reviewer: Matcher,
    timers: List(ReviewTimer),
  )
  /// Preserve the Access tree for application-defined composition.
  PendingReviews(first: ReviewPlan, second: ReviewPlan)
}

/// Relative delays are resolved against the decision opening time.
pub type ReviewTimer {
  /// This is a proposed timer. Persist it with the active decision version.
  ReviewTimer(fire_at: Timestamp, action: ReviewAction)
}

/// The only timeline actions for an approval.
pub type ReviewAction {
  /// Notify the current reviewer.
  Remind
  /// Request a new reviewer under a fresh version.
  Escalate(to: Matcher)
  /// Refuse the operation with the supplied message if review is still open.
  DenyReview(message: String)
}

type Entry {
  Entry(delay: Duration, action: ReviewAction)
}

type Schedules =
  Dict(ReviewPolicyRef, ReviewSchedule)

/// Create a versioned review with no timers. The caller chooses the matcher.
///
/// ### Plan reviewer changes using caller-supplied delays <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher, type ReviewPolicyRef}
/// import dream_agent/permission.{
///   type ReviewSchedule, add_denial, add_escalation, add_reminder,
///   create_review_schedule,
/// }
/// import gleam/time/duration.{type Duration}
///
/// pub fn review_schedule(
///   reference: ReviewPolicyRef,
///   initial: Matcher,
///   next: Matcher,
///   remind: Duration,
///   escalate: Duration,
///   deny: Duration,
/// ) -> ReviewSchedule {
///   create_review_schedule(reference, answered_by: initial)
///   |> add_reminder(after: remind)
///   |> add_escalation(after: escalate, to: next)
///   |> add_denial(after: deny, message: "Review expired")
/// }
/// ```
pub fn create_review_schedule(
  reference: ReviewPolicyRef,
  answered_by reviewer: Matcher,
) -> ReviewSchedule {
  ReviewSchedule(reference, reviewer, [])
}

/// Add a reminder relative to the opening time.
///
/// ### Plan reviewer changes using caller-supplied delays <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher, type ReviewPolicyRef}
/// import dream_agent/permission.{
///   type ReviewSchedule, add_denial, add_escalation, add_reminder,
///   create_review_schedule,
/// }
/// import gleam/time/duration.{type Duration}
///
/// pub fn review_schedule(
///   reference: ReviewPolicyRef,
///   initial: Matcher,
///   next: Matcher,
///   remind: Duration,
///   escalate: Duration,
///   deny: Duration,
/// ) -> ReviewSchedule {
///   create_review_schedule(reference, answered_by: initial)
///   |> add_reminder(after: remind)
///   |> add_escalation(after: escalate, to: next)
///   |> add_denial(after: deny, message: "Review expired")
/// }
/// ```
pub fn add_reminder(
  schedule: ReviewSchedule,
  after delay: Duration,
) -> ReviewSchedule {
  add_entry(schedule, Entry(delay, Remind))
}

/// Request a change of reviewer after the given delay from opening.
///
/// ### Plan reviewer changes using caller-supplied delays <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher, type ReviewPolicyRef}
/// import dream_agent/permission.{
///   type ReviewSchedule, add_denial, add_escalation, add_reminder,
///   create_review_schedule,
/// }
/// import gleam/time/duration.{type Duration}
///
/// pub fn review_schedule(
///   reference: ReviewPolicyRef,
///   initial: Matcher,
///   next: Matcher,
///   remind: Duration,
///   escalate: Duration,
///   deny: Duration,
/// ) -> ReviewSchedule {
///   create_review_schedule(reference, answered_by: initial)
///   |> add_reminder(after: remind)
///   |> add_escalation(after: escalate, to: next)
///   |> add_denial(after: deny, message: "Review expired")
/// }
/// ```
pub fn add_escalation(
  schedule: ReviewSchedule,
  after delay: Duration,
  to next: Matcher,
) -> ReviewSchedule {
  add_entry(schedule, Entry(delay, Escalate(next)))
}

/// Request denial if this review is still open after the supplied duration.
///
/// ### Plan reviewer changes using caller-supplied delays <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher, type ReviewPolicyRef}
/// import dream_agent/permission.{
///   type ReviewSchedule, add_denial, add_escalation, add_reminder,
///   create_review_schedule,
/// }
/// import gleam/time/duration.{type Duration}
///
/// pub fn review_schedule(
///   reference: ReviewPolicyRef,
///   initial: Matcher,
///   next: Matcher,
///   remind: Duration,
///   escalate: Duration,
///   deny: Duration,
/// ) -> ReviewSchedule {
///   create_review_schedule(reference, answered_by: initial)
///   |> add_reminder(after: remind)
///   |> add_escalation(after: escalate, to: next)
///   |> add_denial(after: deny, message: "Review expired")
/// }
/// ```
pub fn add_denial(
  schedule: ReviewSchedule,
  after delay: Duration,
  message message: String,
) -> ReviewSchedule {
  add_entry(schedule, Entry(delay, DenyReview(message)))
}

/// Attach this exact schedule to an ordinary Dream Access permission.
///
/// ### Use the same rule list for scheduled reviews <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_rule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher, type Rules, add_approval, allow, permission}
/// import dream_agent/permission.{type ReviewSchedule, get_requirement}
///
/// pub fn review_rule(
///   rules: Rules(operation),
///   subject: Matcher,
///   action: operation,
///   schedule: ReviewSchedule,
/// ) -> Rules(operation) {
///   let required = permission(action) |> add_approval(get_requirement(schedule))
///   allow(rules, subject, to: required)
/// }
/// ```
pub fn get_requirement(schedule: ReviewSchedule) -> Approval {
  create_review_requirement(policy: schedule.reference)
}

/// Resolve each applicable requirement without choosing how to combine them.
/// Use the authenticated scope's definitions and the original opening time.
/// Unresolved policies still require a check. This performs no I/O.
///
/// ### Plan a pending review without starting a worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Approval}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/permission.{
///   type ReviewPlan, type ReviewSchedule, build_review_plan,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn review_plan(
///   approval: Approval,
///   schedules: List(ReviewSchedule),
///   opened: Timestamp,
/// ) -> Result(ReviewPlan, Error(AgentError)) {
///   build_review_plan(approval, schedules, opened_at: opened)
/// }
/// ```
pub fn build_review_plan(
  approval: Approval,
  schedules: List(ReviewSchedule),
  opened_at opened: Timestamp,
) -> Result(ReviewPlan, Error(AgentError)) {
  use index <- try(try_fold(schedules, new(), add_schedule))
  Ok(build_plan(approval, index, opened))
}

fn add_entry(schedule: ReviewSchedule, entry: Entry) -> ReviewSchedule {
  ReviewSchedule(..schedule, entries: [entry, ..schedule.entries])
}

fn add_schedule(
  index: Schedules,
  schedule: ReviewSchedule,
) -> Result(Schedules, Error(AgentError)) {
  case has_key(index, schedule.reference) {
    True ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ConfigInvalid(DuplicateReviewSchedule(schedule.reference)),
        )),
      )
    False -> Ok(insert(index, schedule.reference, schedule))
  }
}

fn build_plan(
  approval: Approval,
  index: Schedules,
  opened: Timestamp,
) -> ReviewPlan {
  case approval {
    AnsweredBy(reviewer) -> MatchReviewer(reviewer)
    ByPolicy(reference) -> find_schedule(reference, index, opened)
    Outstanding(first, second) ->
      PendingReviews(
        build_plan(first, index, opened),
        build_plan(second, index, opened),
      )
  }
}

fn find_schedule(
  reference: ReviewPolicyRef,
  index: Schedules,
  opened: Timestamp,
) -> ReviewPlan {
  case get(index, reference) {
    Error(Nil) -> CheckPolicy(reference)
    Ok(schedule) ->
      ScheduledReview(
        reference,
        schedule.reviewer,
        map(reverse(schedule.entries), entry_to_timer(_, opened)),
      )
  }
}

fn entry_to_timer(entry: Entry, opened: Timestamp) -> ReviewTimer {
  ReviewTimer(add(opened, entry.delay), entry.action)
}
