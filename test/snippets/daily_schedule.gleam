import dream_agent/config.{type Config, add_schedule, create_config}
import dream_agent/error.{type AgentError}
import dream_agent/schedule.{
  daily_at, every_organization, one_organization, schedule,
}
import dream_agent/topic.{type Topic}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn build_digest(
  channel: Topic(message),
  digest: fn(Timestamp) -> message,
  load: fn(services) -> Result(List(String), Error(AgentError)),
  tenant: String,
) -> Config(services) {
  let daily =
    schedule(
      name: "digest",
      to: channel,
      message: digest,
      for: every_organization(load),
    )
    |> daily_at(hour: 8, minute: 0)
  let local =
    schedule(
      name: "evening",
      to: channel,
      message: digest,
      for: one_organization(tenant),
    )
    |> daily_at(hour: 21, minute: 0)
  create_config() |> add_schedule(daily) |> add_schedule(local)
}
