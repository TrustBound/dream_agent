import dream_access.{type Matcher, type Rules, add_approval, allow, permission}
import dream_agent/permission.{type ReviewSchedule, get_requirement}

pub fn review_rule(
  rules: Rules(operation),
  subject: Matcher,
  action: operation,
  schedule: ReviewSchedule,
) -> Rules(operation) {
  let required = permission(action) |> add_approval(get_requirement(schedule))
  allow(rules, subject, to: required)
}
