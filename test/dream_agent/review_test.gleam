import dream_access.{
  type Authority, type Principal, type ReviewPolicyRef, Actor, AsItself,
  ForPerson, GrantId, Principal, ReviewPolicyRef, StandingInFor,
  create_agent_ref,
}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/config.{type Registry, create_config, validate_config}
import dream_agent/error.{
  type AgentError, type Reason, AgentError, agent_error_to_dream_error,
}
import dream_agent/event.{ContentRef}
import dream_agent/failure.{DuplicateReviewPolicy}
import dream_agent/identity.{DecisionId}
import dream_agent/outcome.{
  AnswerRefused, ConfigInvalid, DecisionChanged, DecisionNotFound,
  DefinitionUnavailable, WrongOrganization,
}
import dream_agent/review.{
  type AuthorityVersion, type ReviewCheck, type ReviewContext, AuthorityVersion,
  Operation, Proposal, ReviewContext, ReviewDenied, ReviewEvidenceRef,
  ReviewPending, ReviewSatisfied, ReviewVersion,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/option.{None}
import snippets/review_policy.{evaluate, register}

type Answer =
  Result(ReviewCheck, Error(AgentError))

type Facts =
  #(ReviewContext, Answer)

pub fn tests() -> TestSuite {
  describe("Application review checks", [
    it(
      "check each inserted or rerouted review against the exact original evidence",
      fn() {
        // Arrange
        let original = context()
        let inserted = ReviewContext(..original, decision: DecisionId(max))
        let rerouted =
          ReviewContext(
            ..original,
            subject: Operation(
              ContentRef("red", max),
              ActionRef(namespace_dns),
              ActionRevision(nil),
            ),
          )
        let assert Ok(registry) =
          create_config()
          |> register(reference(), check_exact)
          |> validate_config
        // Act
        let actual = #(
          evaluate(registry, reference(), original, current(), original),
          evaluate(registry, reference(), inserted, current(), original),
          evaluate(registry, reference(), rerouted, current(), original),
          evaluate(
            registry,
            reference(),
            original,
            AuthorityVersion(nil),
            original,
          ),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(ReviewSatisfied(ReviewEvidenceRef(max))),
          Ok(ReviewPending),
          Ok(ReviewPending),
          Error(problem(DecisionChanged)),
        ))
        |> or_fail_with(
          "Expected current authority and a matching decision and revision",
        )
      },
    ),
    it("return attributable evidence for the exact policy", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewSatisfied(ReviewEvidenceRef(max)))
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with(
        "Expected to return attributable evidence for the exact policy",
      )
    }),
    it("keep an unresolved application review pending", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with(
        "Expected to keep an unresolved application review pending",
      )
    }),
    it("return the supplied rejection evidence", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewDenied(ReviewEvidenceRef(nil)))
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with("Expected to return the supplied rejection evidence")
    }),
    it("propagate a check failure without approval", fn() {
      // Arrange
      let request = context()
      let answer = Error(problem(DecisionNotFound))
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with("Expected to propagate a check failure without approval")
    }),
    it("reject an unknown policy version", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, ReviewPolicyRef("case", "v3"), request, current(), #(
          request,
          answer,
        ))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(DefinitionUnavailable)))
      |> or_fail_with("Expected to reject an unknown policy version")
    }),
    it("never substitute a different registered version", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, ReviewPolicyRef("case", "v1"), request, current(), #(
          request,
          answer,
        ))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(DecisionChanged)))
      |> or_fail_with(
        "Expected to never substitute a different registered version",
      )
    }),
    it("reject an outdated authority snapshot", fn() {
      // Arrange
      let request = context()
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, AuthorityVersion(nil), #(
          request,
          answer,
        ))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(DecisionChanged)))
      |> or_fail_with("Expected to reject an outdated authority snapshot")
    }),
    it("reject a foreign reviewer", fn() {
      // Arrange
      let request = ReviewContext(..context(), caller: person("blue"))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected to reject a foreign reviewer")
    }),
    it("reject an out of scope delegate", fn() {
      // Arrange
      let request = acting(StandingInFor(person("blue"), GrantId("grant")))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected to reject an out of scope delegate")
    }),
    it("allow a checked delegate inside the caller scope", fn() {
      // Arrange
      let request = acting(StandingInFor(person("red"), GrantId("grant")))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with(
        "Expected to allow a checked delegate inside the caller scope",
      )
    }),
    it("reject an independent agent in another organization", fn() {
      // Arrange
      let request = acting(AsItself(create_agent_ref(max), "blue", []))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with(
        "Expected to reject an independent agent in another organization",
      )
    }),
    it("reject an unrelated sponsor", fn() {
      // Arrange
      let request =
        acting(AsItself(create_agent_ref(max), "red", [person("blue")]))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected to reject an unrelated sponsor")
    }),
    it("keep a scoped independent agent pending", fn() {
      // Arrange
      let request =
        acting(AsItself(create_agent_ref(max), "red", [person("red")]))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(answer)
      |> or_fail_with("Expected to keep a scoped independent agent pending")
    }),
    it("refuse foreign decision details", fn() {
      // Arrange
      let request =
        ReviewContext(..context(), subject: Proposal(ContentRef("blue", max)))
      let answer = Ok(ReviewPending)
      let registry = policies()

      // Act
      let actual =
        evaluate(registry, reference(), request, current(), #(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(denied())
      |> or_fail_with("Expected to refuse foreign decision details")
    }),
    it("refuse duplicate policy registration", fn() {
      // Arrange
      let config =
        create_config()
        |> register(reference(), check)
        |> register(reference(), check)

      // Act
      let actual = validate_config(config)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(ConfigInvalid(DuplicateReviewPolicy(reference())))),
      )
      |> or_fail_with("Expected a single implementation per version")
    }),
  ])
}

fn reference() -> ReviewPolicyRef {
  ReviewPolicyRef("case", "v2")
}

fn current() -> AuthorityVersion {
  AuthorityVersion(max)
}

fn person(scope: String) -> Principal {
  Principal("lee", scope, [])
}

fn context() -> ReviewContext {
  acting(ForPerson(person("red")))
}

fn acting(authority: Authority) -> ReviewContext {
  ReviewContext(
    reference(),
    person("red"),
    Actor(authority, []),
    DecisionId(nil),
    ReviewVersion(nil),
    ReviewVersion(max),
    Operation(
      ContentRef("red", max),
      ActionRef(namespace_dns),
      ActionRevision(namespace_url),
    ),
    current(),
  )
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn denied() -> Answer {
  Error(problem(AnswerRefused(WrongOrganization)))
}

fn policies() -> Registry(Facts) {
  let assert Ok(value) =
    create_config()
    |> register(reference(), check)
    |> register(ReviewPolicyRef("case", "v1"), check)
    |> validate_config
  value
}

fn check(request: ReviewContext, facts: Facts) -> Answer {
  let assert True = request == facts.0
  facts.1
}

fn check_exact(request: ReviewContext, approved: ReviewContext) -> Answer {
  case request == approved {
    True -> Ok(ReviewSatisfied(ReviewEvidenceRef(max)))
    False -> Ok(ReviewPending)
  }
}
