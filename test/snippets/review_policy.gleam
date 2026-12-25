import dream_access.{type ReviewPolicyRef}
import dream_agent/config.{
  type Config, type Registry, add_review_policy, run_review_policy,
}
import dream_agent/error.{type AgentError}
import dream_agent/review.{
  type AuthorityVersion, type ReviewCheck, type ReviewContext,
  create_review_policy,
}
import dream_errors.{type Error}

pub fn register(
  config: Config(services),
  reference: ReviewPolicyRef,
  check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
) -> Config(services) {
  config |> add_review_policy(create_review_policy(reference, check:))
}

pub fn evaluate(
  registry: Registry(services),
  requirement: ReviewPolicyRef,
  context: ReviewContext,
  current: AuthorityVersion,
  services: services,
) -> Result(ReviewCheck, Error(AgentError)) {
  run_review_policy(
    requirement,
    context,
    current:,
    using: registry,
    with: services,
  )
}
