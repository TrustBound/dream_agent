//// Define scheduled messages without starting clocks or loading organizations.
//// A trusted driver checks current authority before committing each tick.

import dream_agent/error.{type AgentError}
import dream_agent/failure.{ScheduleInvalid}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/timer.{
  type DecisionTimer, type TimerKeeper, type TimerOutcome, DecisionTimer,
  TimerKeeper,
}
import dream_agent/topic.{
  type MessageId, type PayloadCodec, type Publication, type Topic, Named,
  build_message, get_source, serialize_publication,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{contains, map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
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

/// One trusted occurrence loaded from the durable schedule registry.
pub type Tick {
  /// Bind the definition, tenant and planned time to the stored timer.
  Tick(
    schedule: String,
    organization: String,
    timer: Uuid,
    planned: Timestamp,
    message: MessageId,
  )
}

/// Clock and transaction adapter for registered scheduled messages.
pub type ScheduleClock {
  /// Load pending occurrences for the named plan. Recheck the original
  /// definition, current permissions and due time under lock in commit.
  /// None requests a recorded skip when the tenant left the audience.
  ScheduleClock(
    load: fn(String) -> Result(List(Tick), Error(AgentError)),
    now: fn() -> Timestamp,
    arm: fn(Tick) -> Result(Nil, Error(AgentError)),
    commit: fn(Tick, Timestamp, Option(Publication)) ->
      Result(TimerOutcome, Error(AgentError)),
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

/// Bind stored occurrences to the existing timer scheduler. Call restore_timers
/// on startup and reconnect. Deliver hints through handle_timer using the
/// original planned instant. The trusted store checks eligibility at commit.
///
/// ### Restore scheduled messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/schedule_clock.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   type ScheduleClock, type SchedulePlan, type Tick, create_schedule_keeper,
/// }
/// import dream_agent/timer.{type TimerUpdate, restore_timers}
/// import dream_errors.{type Error}
///
/// pub fn restore_schedule(
///   plan: SchedulePlan(services),
///   services: services,
///   clock: ScheduleClock,
/// ) -> Result(List(TimerUpdate(Tick, Error(AgentError))), Error(AgentError)) {
///   create_schedule_keeper(plan, services, clock) |> restore_timers
/// }
/// ```
pub fn create_schedule_keeper(
  plan: SchedulePlan(services),
  services: services,
  clock: ScheduleClock,
) -> TimerKeeper(Tick, Error(AgentError)) {
  TimerKeeper(
    load: fn() { load_ticks(plan.name, clock) },
    now: clock.now,
    arm: fn(timer) { start_tick_timer(plan.name, clock, timer) },
    fire: fn(tick, observed) {
      save_tick(plan, services, clock, tick, observed)
    },
  )
}

fn load_ticks(
  name: String,
  clock: ScheduleClock,
) -> Result(List(DecisionTimer(Tick)), Error(AgentError)) {
  use ticks <- try(clock.load(name))
  Ok(map(ticks, create_tick_timer))
}

fn create_tick_timer(tick: Tick) -> DecisionTimer(Tick) {
  DecisionTimer(tick, tick.planned)
}

fn start_tick_timer(
  name: String,
  clock: ScheduleClock,
  timer: DecisionTimer(Tick),
) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(validate_tick(name, timer.key))
  clock.arm(timer.key)
}

fn validate_tick(name: String, tick: Tick) -> Result(Nil, Error(AgentError)) {
  case tick.schedule == name {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(ScheduleInvalid(name))))
  }
}

fn save_tick(
  plan: SchedulePlan(services),
  services: services,
  clock: ScheduleClock,
  tick: Tick,
  observed: Timestamp,
) -> Result(TimerOutcome, Error(AgentError)) {
  use Nil <- try(validate_tick(plan.name, tick))
  use organizations <- try(plan.load(services))
  let publication = case contains(organizations, tick.organization) {
    True -> Some(plan.build(tick.planned, tick.message))
    False -> None
  }
  clock.commit(tick, observed, publication)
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
