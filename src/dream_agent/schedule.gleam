//// Define scheduled messages without starting clocks or loading organizations.
//// A trusted driver checks current authority before committing each tick.

import dream_agent/error.{type AgentError}
import dream_agent/failure.{ScheduleInvalid}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/topic.{
  type MessageId, type PayloadCodec, type Publication, type Topic, Named,
  build_message, get_source, serialize_publication,
}
import dream_errors.{type Error}
import gleam/time/calendar.{type TimeOfDay, TimeOfDay, is_valid_time_of_day}
import gleam/time/timestamp.{type Timestamp}

/// Select organizations at the planned instant, independently of authority.
pub opaque type TargetOrganization(services) {
  /// The loader receives the current runtime services on every tick.
  TargetOrganization(
    load: fn(services) -> Result(List(String), Error(AgentError)),
  )
}

/// Preserve the type of the topic and the state of its time selection.
pub opaque type Timing(services, message, state) {
  /// Only a time setter supplies a clock.
  Timing(
    name: String,
    channel: Topic(message),
    message: fn(Timestamp) -> message,
    audience: TargetOrganization(services),
    clock: state,
  )
}

/// An incomplete definition cannot enter the registry.
pub type ScheduleDraft(services, message) =
  Timing(services, message, Nil)

/// Registration accepts only definitions with a selected time.
pub type Schedule(services, message) =
  Timing(services, message, TimeOfDay)

/// A checked daily plan for a trusted dispatcher. Loading candidates grants no authority.
pub type SchedulePlan(services) {
  /// Use the stored planned time and original message identity on recovery.
  SchedulePlan(
    name: String,
    utc: TimeOfDay,
    load: fn(services) -> Result(List(String), Error(AgentError)),
    build: fn(Timestamp, MessageId) -> Publication,
  )
}

/// Resolve current organizations anew for each occurrence.
///
/// ### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_schedule, create_config}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   daily_at, every_organization, one_organization, schedule,
/// }
/// import dream_agent/topic.{type Topic}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_digest(
///   channel: Topic(message),
///   digest: fn(Timestamp) -> message,
///   load: fn(services) -> Result(List(String), Error(AgentError)),
///   tenant: String,
/// ) -> Config(services) {
///   let daily =
///     schedule(
///       name: "digest",
///       to: channel,
///       message: digest,
///       for: every_organization(load),
///     )
///     |> daily_at(hour: 8, minute: 0)
///   let local =
///     schedule(
///       name: "evening",
///       to: channel,
///       message: digest,
///       for: one_organization(tenant),
///     )
///     |> daily_at(hour: 21, minute: 0)
///   create_config() |> add_schedule(daily) |> add_schedule(local)
/// }
/// ```
pub fn every_organization(
  load: fn(services) -> Result(List(String), Error(AgentError)),
) -> TargetOrganization(services) {
  TargetOrganization(load)
}

/// Select a single organization without inventing a sender.
///
/// ### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_schedule, create_config}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   daily_at, every_organization, one_organization, schedule,
/// }
/// import dream_agent/topic.{type Topic}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_digest(
///   channel: Topic(message),
///   digest: fn(Timestamp) -> message,
///   load: fn(services) -> Result(List(String), Error(AgentError)),
///   tenant: String,
/// ) -> Config(services) {
///   let daily =
///     schedule(
///       name: "digest",
///       to: channel,
///       message: digest,
///       for: every_organization(load),
///     )
///     |> daily_at(hour: 8, minute: 0)
///   let local =
///     schedule(
///       name: "evening",
///       to: channel,
///       message: digest,
///       for: one_organization(tenant),
///     )
///     |> daily_at(hour: 21, minute: 0)
///   create_config() |> add_schedule(daily) |> add_schedule(local)
/// }
/// ```
pub fn one_organization(organization: String) -> TargetOrganization(services) {
  // Retain the explicitly selected organization until the tick.
  TargetOrganization(fn(_) { Ok([organization]) })
}

/// Require both the message constructor and organization selection.
///
/// ### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_schedule, create_config}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   daily_at, every_organization, one_organization, schedule,
/// }
/// import dream_agent/topic.{type Topic}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_digest(
///   channel: Topic(message),
///   digest: fn(Timestamp) -> message,
///   load: fn(services) -> Result(List(String), Error(AgentError)),
///   tenant: String,
/// ) -> Config(services) {
///   let daily =
///     schedule(
///       name: "digest",
///       to: channel,
///       message: digest,
///       for: every_organization(load),
///     )
///     |> daily_at(hour: 8, minute: 0)
///   let local =
///     schedule(
///       name: "evening",
///       to: channel,
///       message: digest,
///       for: one_organization(tenant),
///     )
///     |> daily_at(hour: 21, minute: 0)
///   create_config() |> add_schedule(daily) |> add_schedule(local)
/// }
/// ```
pub fn schedule(
  name name: String,
  to channel: Topic(message),
  message message: fn(Timestamp) -> message,
  for audience: TargetOrganization(services),
) -> ScheduleDraft(services, message) {
  Timing(name, channel, message, audience, Nil)
}

/// Set or replace the UTC time. Validate the final selection at registration.
///
/// ### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_schedule, create_config}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   daily_at, every_organization, one_organization, schedule,
/// }
/// import dream_agent/topic.{type Topic}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_digest(
///   channel: Topic(message),
///   digest: fn(Timestamp) -> message,
///   load: fn(services) -> Result(List(String), Error(AgentError)),
///   tenant: String,
/// ) -> Config(services) {
///   let daily =
///     schedule(
///       name: "digest",
///       to: channel,
///       message: digest,
///       for: every_organization(load),
///     )
///     |> daily_at(hour: 8, minute: 0)
///   let local =
///     schedule(
///       name: "evening",
///       to: channel,
///       message: digest,
///       for: one_organization(tenant),
///     )
///     |> daily_at(hour: 21, minute: 0)
///   create_config() |> add_schedule(daily) |> add_schedule(local)
/// }
/// ```
pub fn daily_at(
  plan: Timing(services, message, state),
  hour hour: Int,
  minute minute: Int,
) -> Schedule(services, message) {
  Timing(..plan, clock: TimeOfDay(hour, minute, 0, 0))
}

/// Check the calendar and reject attempts to manufacture agent completions.
///
/// ### Build a planned message <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schedule.{type Schedule, validate_schedule}
/// import dream_agent/topic.{type MessageId}
/// import gleam/result.{map}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_tick(
///   schedule: Schedule(services, message),
///   planned: Timestamp,
///   id: MessageId,
/// ) {
///   use plan <- map(validate_schedule(schedule))
///   plan.build(planned, id)
/// }
/// ```
pub fn validate_schedule(
  plan: Schedule(services, message),
) -> Result(SchedulePlan(services), Error(AgentError)) {
  case is_valid_time_of_day(plan.clock), get_source(plan.channel) {
    True, Named(codec) -> Ok(build_plan(plan, codec))
    _, _ -> Error(create_error(ConfigInvalid(ScheduleInvalid(plan.name))))
  }
}

fn build_plan(
  plan: Schedule(services, message),
  codec: PayloadCodec(message),
) -> SchedulePlan(services) {
  // Keep each message constructor paired with its original topic codec.
  SchedulePlan(plan.name, plan.clock, plan.audience.load, fn(time, id) {
    build_tick(plan, codec, time, id)
  })
}

fn build_tick(
  plan: Schedule(services, message),
  codec: PayloadCodec(message),
  time: Timestamp,
  id: MessageId,
) -> Publication {
  build_message(plan.channel, plan.message(time), id:)
  |> serialize_publication(using: codec)
}
