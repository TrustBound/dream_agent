//// Exercise typed reviews at the Dream Access boundary.

import dream_access.{
  Action, Actor, Allow, Ask, ByPolicy, Deny, ForPerson, Outstanding, Principal,
  ReviewPolicyRef, add_approval, add_review_policy, allow, anyone, ask,
  authorize_action, create_rule_names, deny, deserialize_rules, permission, role,
  rules, serialize_rules,
}
import dream_agent/error.{AgentError}
import dream_agent/failure.{DuplicateReviewSchedule}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/permission.{
  CheckPolicy, DenyReview, Escalate, MatchReviewer, PendingReviews, Remind,
  ReviewTimer, ScheduledReview, add_reminder, build_review_plan,
  create_review_schedule, get_requirement,
} as _
import dream_errors.{Conflict}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/option.{None}
import gleam/time/duration.{hours, minutes}
import gleam/time/timestamp.{add, from_unix_seconds}
import snippets/review_plan.{review_plan}
import snippets/review_rule.{review_rule}
import snippets/review_schedule.{review_schedule}

type Operation {
  Publish
  Preview
}

pub fn tests() -> TestSuite {
  describe("Review plans", [
    it("leave ordinary access in the same rule list", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "press", [])), [])
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let policy =
        rules()
        |> allow(anyone(), to: permission(Preview))
        |> review_rule(anyone(), Publish, schedule)

      // Act
      let actual =
        authorize_action(policy, actor, Action(Preview, "press", None))

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "Expected the operation to leave ordinary access in the same rule list",
      )
    }),
    it("request the scheduled review by its exact reference", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "press", [])), [])
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let policy =
        rules()
        |> allow(anyone(), to: permission(Preview))
        |> review_rule(anyone(), Publish, schedule)

      // Act
      let actual =
        authorize_action(policy, actor, Action(Publish, "press", None))

      // Assert
      actual
      |> should
      |> be_equal(Ask(ByPolicy(reference)))
      |> or_fail_with(
        "Expected the operation to request the scheduled review by its exact reference",
      )
    }),
    it("preserve explicit denial over ordinary and scheduled permissions", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "press", [])), [])
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let policy =
        rules()
        |> allow(anyone(), to: permission(Preview))
        |> review_rule(anyone(), Publish, schedule)
      let restricted =
        policy
        |> deny(anyone(), to: permission(Publish))
        |> allow(anyone(), to: permission(Publish))

      // Act
      let actual =
        authorize_action(restricted, actor, Action(Publish, "press", None))

      // Assert
      actual
      |> should
      |> be_equal(Deny("An explicit deny rule applies."))
      |> or_fail_with(
        "Expected the operation to preserve explicit denial over ordinary and scheduled permissions",
      )
    }),
    it("preserve a plain role and a policy when both apply", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "press", [])), [])
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let policy =
        rules()
        |> allow(anyone(), to: permission(Preview))
        |> review_rule(anyone(), Publish, schedule)
      let plain =
        permission(Publish) |> add_approval(ask(answered_by: role("author")))
      let both = policy |> allow(anyone(), to: plain)

      // Act
      let actual = authorize_action(both, actor, Action(Publish, "press", None))

      // Assert
      actual
      |> should
      |> be_equal(
        Ask(Outstanding(ByPolicy(reference), ask(answered_by: role("author")))),
      )
      |> or_fail_with(
        "Expected the operation to preserve a plain role and a policy when both apply",
      )
    }),
    it("restore the same requirement from serialized rules", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "press", [])), [])
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let policy =
        rules()
        |> allow(anyone(), to: permission(Preview))
        |> review_rule(anyone(), Publish, schedule)
      let assert Ok(names) =
        create_rule_names(
          operations: [#("publish", Publish), #("preview", Preview)],
          matchers: [#("all", anyone())],
        )
      let registry = names |> add_review_policy(reference)
      let assert Ok(saved) = serialize_rules(policy, using: registry)
      let assert Ok(restored) = deserialize_rules(saved, using: registry)

      // Act
      let actual =
        authorize_action(restored, actor, Action(Publish, "press", None))

      // Assert
      actual
      |> should
      |> be_equal(Ask(ByPolicy(reference)))
      |> or_fail_with(
        "Expected the operation to restore the same requirement from serialized rules",
      )
    }),
    it("keep a plain role pending without a timeline", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let opened = from_unix_seconds(1234)

      // Act
      let actual =
        build_review_plan(
          ask(answered_by: editor),
          [schedule],
          opened_at: opened,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(MatchReviewer(editor)))
      |> or_fail_with(
        "Expected the operation to keep a plain role pending without a timeline",
      )
    }),
    it("supply no timers when none are requested", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let opened = from_unix_seconds(1234)

      // Act
      let actual = review_plan(get_requirement(schedule), [schedule], opened)

      // Assert
      actual
      |> should
      |> be_equal(Ok(ScheduledReview(reference, editor, [])))
      |> or_fail_with(
        "Expected the operation to supply no timers when none are requested",
      )
    }),
    it("calculate every delay from the original opening instant", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let opened = from_unix_seconds(1234)
      let next = role("publisher")
      let plan =
        review_schedule(
          reference,
          editor,
          next,
          minutes(30),
          hours(4),
          hours(24),
        )

      // Act
      let actual = review_plan(get_requirement(plan), [plan], opened)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          ScheduledReview(reference, editor, [
            ReviewTimer(add(opened, minutes(30)), Remind),
            ReviewTimer(add(opened, hours(4)), Escalate(next)),
            ReviewTimer(add(opened, hours(24)), DenyReview("Review expired")),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to calculate every delay from the original opening instant",
      )
    }),
    it("retain repeated callbacks in declaration order", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let opened = from_unix_seconds(1234)
      let plan =
        schedule
        |> add_reminder(after: hours(4))
        |> add_reminder(after: minutes(30))

      // Act
      let actual =
        build_review_plan(get_requirement(plan), [plan], opened_at: opened)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          ScheduledReview(reference, editor, [
            ReviewTimer(add(opened, hours(4)), Remind),
            ReviewTimer(add(opened, minutes(30)), Remind),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain repeated callbacks in declaration order",
      )
    }),
    it(
      "keep an unknown version pending even when the policy has a newer schedule",
      fn() {
        // Arrange
        let reference = ReviewPolicyRef("release", "v1")
        let editor = role("editor")
        let schedule = create_review_schedule(reference, answered_by: editor)
        let opened = from_unix_seconds(1234)
        let original = ReviewPolicyRef(reference.id, "original")

        // Act
        let actual =
          build_review_plan(ByPolicy(original), [schedule], opened_at: opened)

        // Assert
        actual
        |> should
        |> be_equal(Ok(CheckPolicy(original)))
        |> or_fail_with(
          "Expected the operation to keep an unknown version pending even when the policy has a newer schedule",
        )
      },
    ),
    it("retain nested requirements for the application to combine", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let opened = from_unix_seconds(1234)
      let second = ReviewPolicyRef("release", "v2")
      let other =
        create_review_schedule(second, answered_by: editor)
        |> add_reminder(after: hours(4))
      let external = ReviewPolicyRef("custom", "v1")
      let approval =
        Outstanding(
          get_requirement(schedule),
          Outstanding(ByPolicy(external), get_requirement(other)),
        )

      // Act
      let actual =
        build_review_plan(approval, [other, schedule], opened_at: opened)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(PendingReviews(
          ScheduledReview(reference, editor, []),
          PendingReviews(
            CheckPolicy(external),
            ScheduledReview(second, editor, [
              ReviewTimer(add(opened, hours(4)), Remind),
            ]),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain nested requirements for the application to combine",
      )
    }),
    it("reject ambiguous definitions for a single policy version", fn() {
      // Arrange
      let reference = ReviewPolicyRef("release", "v1")
      let editor = role("editor")
      let schedule = create_review_schedule(reference, answered_by: editor)
      let opened = from_unix_seconds(1234)
      let duplicate =
        create_review_schedule(reference, answered_by: role("publisher"))

      // Act
      let actual =
        build_review_plan(
          get_requirement(schedule),
          [schedule, duplicate],
          opened_at: opened,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Duplicate review schedule",
          AgentError(
            None,
            None,
            ConfigInvalid(DuplicateReviewSchedule(reference)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject ambiguous definitions for a single policy version",
      )
    }),
  ])
}
