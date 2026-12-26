//// Define scheduled messages without starting clocks or loading organizations.
//// A trusted driver checks current authority before committing each tick.

import dream_agent/error.{type AgentError}
import dream_agent/failure.{ScheduleInvalid, SchedulePrecisionLoss}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{ConfigInvalid, RuleScopeMismatch}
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
import gleam/order.{Gt}
import gleam/result.{try}
import gleam/time/calendar.{
  type TimeOfDay, TimeOfDay, is_valid_time_of_day, utc_offset,
}
import gleam/time/duration.{type Duration, hours, to_seconds_and_nanoseconds}
import gleam/time/timestamp.{
  type Timestamp, add, compare, from_calendar, to_calendar,
  to_unix_seconds_and_nanoseconds,
}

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
  Timing(services, message, Cadence)

/// The final clock selection, with no implicit interval or starting point.
pub type Cadence {
  /// Repeat at this time in UTC.
  DailyAt(utc: TimeOfDay)
  /// Advance by an exact positive duration from the supplied anchor.
  Every(period: Duration)
}

/// A checked plan for a trusted dispatcher. Loading candidates grants no authority.
pub type SchedulePlan(services) {
  /// Use the stored planned time and original message identity on recovery.
  SchedulePlan(
    name: String,
    cadence: Cadence,
    load: fn(services) -> Result(List(String), Error(AgentError)),
    build: fn(Timestamp, MessageId) -> Publication,
  )
}

/// One saved cadence. Resolve the registered name from the durable reference.
pub type StoredTime {
  /// No message data or executable configuration comes from storage.
  StoredTime(organization: String, name: String, cadence: Cadence)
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
  Timing(..plan, clock: DailyAt(TimeOfDay(hour, minute, 0, 0)))
}

/// Set or replace the period. Validate the final selection at registration.
/// The storage adapter checks precision before scheduling.
///
/// ### Calculate an occurrence for the selected clock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/interval_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   type ScheduleDraft, type SchedulePlan, every, get_next_occurrence,
///   get_postgres_occurrence, validate_schedule,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn recurring(
///   draft: ScheduleDraft(services, message),
///   period: Duration,
/// ) -> Result(SchedulePlan(services), Error(AgentError)) {
///   draft |> every(period) |> validate_schedule
/// }
///
/// pub fn advance_clock(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_next_occurrence(plan, after: anchor)
/// }
///
/// pub fn plan_stored_tick(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_postgres_occurrence(plan, after: anchor)
/// }
/// ```
pub fn every(
  plan: Timing(services, message, state),
  period: Duration,
) -> Schedule(services, message) {
  Timing(..plan, clock: Every(period))
}

/// Calculate the occurrence strictly after the supplied anchor. For an
/// interval, use the prior planned time for a fixed rate or the prior
/// completion for a delay. This operation reads no clock or stored state.
///
/// ### Calculate an occurrence for the selected clock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/interval_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   type ScheduleDraft, type SchedulePlan, every, get_next_occurrence,
///   get_postgres_occurrence, validate_schedule,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn recurring(
///   draft: ScheduleDraft(services, message),
///   period: Duration,
/// ) -> Result(SchedulePlan(services), Error(AgentError)) {
///   draft |> every(period) |> validate_schedule
/// }
///
/// pub fn advance_clock(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_next_occurrence(plan, after: anchor)
/// }
///
/// pub fn plan_stored_tick(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_postgres_occurrence(plan, after: anchor)
/// }
/// ```
pub fn get_next_occurrence(
  plan: SchedulePlan(services),
  after anchor: Timestamp,
) -> Result(Timestamp, Error(AgentError)) {
  use Nil <- try(validate_cadence(plan.name, plan.cadence))
  case plan.cadence {
    DailyAt(time) -> Ok(get_next_daily(time, anchor))
    Every(period) -> Ok(add(anchor, period))
  }
}

/// Check both the period and planned instant before calling agent_plan_tick.
/// PostgreSQL timestamps store whole microseconds. Never round an occurrence.
/// The adapter must also propagate any storage error from the transaction.
///
/// ### Calculate an occurrence for the selected clock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/interval_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   type ScheduleDraft, type SchedulePlan, every, get_next_occurrence,
///   get_postgres_occurrence, validate_schedule,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn recurring(
///   draft: ScheduleDraft(services, message),
///   period: Duration,
/// ) -> Result(SchedulePlan(services), Error(AgentError)) {
///   draft |> every(period) |> validate_schedule
/// }
///
/// pub fn advance_clock(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_next_occurrence(plan, after: anchor)
/// }
///
/// pub fn plan_stored_tick(
///   plan: SchedulePlan(services),
///   anchor: Timestamp,
/// ) -> Result(Timestamp, Error(AgentError)) {
///   get_postgres_occurrence(plan, after: anchor)
/// }
/// ```
pub fn get_postgres_occurrence(
  plan: SchedulePlan(services),
  after anchor: Timestamp,
) -> Result(Timestamp, Error(AgentError)) {
  use tick <- try(get_next_occurrence(plan, after: anchor))
  validate_tick_precision(plan, tick)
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
  use Nil <- try(validate_cadence(plan.name, plan.clock))
  case get_source(plan.channel) {
    Named(codec) -> Ok(build_plan(plan, codec))
    _ -> Error(create_error(ConfigInvalid(ScheduleInvalid(plan.name))))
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

@internal
pub fn get_timing_name(plan: Timing(services, message, state)) -> String {
  plan.name
}

/// Resolve a registered plan for one authorized organization before planning
/// an occurrence. Read under the tenant lock. Only an absent row restores
/// the code cadence. A failed or inconsistent read must stop planning.
///
/// ### Resolve a registered clock for one organization <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tenant_time.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   type SchedulePlan, type StoredTime, load_schedule_time,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn effective_time(
///   plan: SchedulePlan(services),
///   tenant: String,
///   read: fn(String, String) -> Result(Option(StoredTime), Error(AgentError)),
/// ) -> Result(SchedulePlan(services), Error(AgentError)) {
///   load_schedule_time(plan, for: tenant, read: read)
/// }
/// ```
pub fn load_schedule_time(
  plan: SchedulePlan(services),
  for organization: String,
  read read: fn(String, String) -> Result(Option(StoredTime), Error(AgentError)),
) -> Result(SchedulePlan(services), Error(AgentError)) {
  use row <- try(read(organization, plan.name))
  case row {
    None -> Ok(plan)
    Some(time) -> apply_stored_time(plan, organization, time)
  }
}

fn apply_stored_time(
  plan: SchedulePlan(services),
  organization: String,
  time: StoredTime,
) -> Result(SchedulePlan(services), Error(AgentError)) {
  use Nil <- try(validate_cadence(plan.name, time.cadence))
  case #(time.organization, time.name) == #(organization, plan.name) {
    True -> Ok(SchedulePlan(..plan, cadence: time.cadence))
    False -> Error(create_error(RuleScopeMismatch))
  }
}

fn validate_cadence(
  name: String,
  cadence: Cadence,
) -> Result(Nil, Error(AgentError)) {
  case is_valid_cadence(cadence) {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(ScheduleInvalid(name))))
  }
}

fn is_valid_cadence(cadence: Cadence) -> Bool {
  case cadence {
    DailyAt(time) -> is_valid_time_of_day(time)
    Every(period) -> {
      // Compare the signed components without truncation to milliseconds.
      let #(seconds, nanos) = to_seconds_and_nanoseconds(period)
      seconds * 1_000_000_000 + nanos > 0
    }
  }
}

fn validate_tick_precision(
  plan: SchedulePlan(services),
  tick: Timestamp,
) -> Result(Timestamp, Error(AgentError)) {
  let #(_, nanos) = to_unix_seconds_and_nanoseconds(tick)
  case is_exact_period(plan.cadence), nanos % 1000 {
    True, 0 -> Ok(tick)
    _, _ -> Error(create_error(ConfigInvalid(SchedulePrecisionLoss(plan.name))))
  }
}

fn is_exact_period(cadence: Cadence) -> Bool {
  case cadence {
    DailyAt(_) -> True
    Every(period) -> {
      let #(_, nanos) = to_seconds_and_nanoseconds(period)
      nanos % 1000 == 0
    }
  }
}

fn get_next_daily(time: TimeOfDay, anchor: Timestamp) -> Timestamp {
  let #(date, _) = to_calendar(anchor, utc_offset)
  let candidate = from_calendar(date:, time:, offset: utc_offset)
  case compare(candidate, anchor) {
    Gt -> candidate
    _ -> add(candidate, hours(24))
  }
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
