//// Copy packaged SQL for the host to review and deploy. Startup only
//// validates the version the host has installed. It never applies SQL.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type MigrationFault, FutureMigration, InvalidCopyCommand, TimestampInUse,
}
import dream_agent/outcome.{CopyFailed, SchemaOutOfDate}
import dream_errors.{type Error}
import gleam/bool.{guard}
import gleam/int.{max, parse, to_string}
import gleam/list.{drop_while, filter_map, fold, map_fold, try_map}
import gleam/option.{None}
import gleam/order.{Eq, Gt}
import gleam/result.{map_error, try, unwrap}
import gleam/string.{compare, ends_with, length, replace, slice, split_once}
import gleam/time/calendar.{utc_offset}
import gleam/time/duration.{seconds}
import gleam/time/timestamp.{
  type Timestamp, add, parse_rfc3339, system_time, to_rfc3339,
}

/// A file in the package and its name in the application's migration folder.
pub type Copy {
  /// Both names are relative to their respective folders.
  Copy(source: String, destination: String)
}

type Existing {
  Existing(stamp: String, number: Int)
}

/// The exact version required by this build.
pub const schema_version = 99

const files = [
  #(1, "sessions_runs_steps.sql"),
  #(2, "decisions_timers.sql"),
  #(3, "usage_audit_outbox.sql"),
  #(4, "journal_transactions.sql"),
  #(5, "run_ancestry.sql"),
  #(6, "fork_sources.sql"),
  #(7, "driver_state.sql"),
  #(8, "review_evidence.sql"),
  #(9, "topic_delivery.sql"),
  #(10, "journal_batches.sql"),
  #(11, "provider_state.sql"),
  #(12, "fork_edits.sql"),
  #(13, "wakeup_listener.sql"),
  #(14, "wakeup_identity.sql"),
  #(15, "exposure_terms.sql"),
  #(16, "helper_journals.sql"),
  #(17, "background_reports.sql"),
  #(18, "run_recovery.sql"),
  #(19, "open_decisions.sql"),
  #(20, "save_answers.sql"),
  #(21, "consume_answers.sql"),
  #(22, "decision_timers.sql"),
  #(23, "reassign_decisions.sql"),
  #(24, "lease_renewal.sql"),
  #(25, "store_predicates.sql"),
  #(26, "transaction_scope.sql"),
  #(27, "startup_isolation.sql"),
  #(28, "tree_audiences.sql"),
  #(29, "organization_rules.sql"),
  #(30, "workflow_children.sql"),
  #(31, "definition_history.sql"),
  #(32, "helper_messages.sql"),
  #(33, "workflow_routes.sql"),
  #(34, "workflow_observations.sql"),
  #(35, "team_tasks.sql"),
  #(36, "team_mail.sql"),
  #(37, "runtime_drain.sql"),
  #(38, "process_recovery.sql"),
  #(39, "stand_in_grants.sql"),
  #(40, "run_control.sql"),
  #(41, "session_order.sql"),
  #(42, "live_evaluation.sql"),
  #(43, "atomic_publication.sql"),
  #(44, "claim_tree.sql"),
  #(45, "input_positions.sql"),
  #(46, "complete_run.sql"),
  #(47, "dispatch_fence.sql"),
  #(48, "session_request.sql"),
  #(49, "park_tree.sql"),
  #(50, "eligible_work.sql"),
  #(51, "shared_budget.sql"),
  #(52, "wait_history.sql"),
  #(53, "delivery_order.sql"),
  #(54, "review_feedback.sql"),
  #(55, "writer_revision.sql"),
  #(56, "work_receipts.sql"),
  #(57, "model_switches.sql"),
  #(58, "mcp_credentials.sql"),
  #(59, "mcp_sign_ins.sql"),
  #(60, "usage_settlement.sql"),
  #(61, "claim_lookup.sql"),
  #(62, "required_groups.sql"),
  #(63, "standing_rules.sql"),
  #(64, "message_windows.sql"),
  #(65, "schedule_ticks.sql"),
  #(66, "content_records.sql"),
  #(67, "claimed_work.sql"),
  #(68, "action_attempts.sql"),
  #(69, "content_restore.sql"),
  #(70, "action_evidence.sql"),
  #(71, "approval_history.sql"),
  #(72, "goal_judgments.sql"),
  #(73, "approval_revision.sql"),
  #(74, "approved_dispatch.sql"),
  #(75, "dispatch_reviews.sql"),
  #(76, "publication_stages.sql"),
  #(77, "positive_tree_capacity.sql"),
  #(78, "delivery_binding.sql"),
  #(79, "tree_depth.sql"),
  #(80, "delivery_tree.sql"),
  #(81, "message_caps.sql"),
  #(82, "subject_resolution.sql"),
  #(83, "delivery_recovery.sql"),
  #(84, "completion_topics.sql"),
  #(85, "message_audit.sql"),
  #(86, "ordered_input.sql"),
  #(87, "start_wake.sql"),
  #(88, "capacity_reservations.sql"),
  #(89, "reserved_start.sql"),
  #(90, "manual_step.sql"),
  #(91, "schedule_times.sql"),
  #(92, "mcp_inputs.sql"),
  #(93, "sponsor_status.sql"),
  #(94, "mcp_tasks.sql"),
  #(95, "script_notes.sql"),
  #(96, "run_memory.sql"),
  #(97, "procedure_publications.sql"),
  #(98, "workflow_migration.sql"),
  #(99, "content_copies.sql"),
]

/// Validate the single value read from agent_schema_version before starting
/// workers. Reading the installed version is the storage adapter's job.
///
/// ### Check the installed schema <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/installed.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/migration.{validate_schema}
/// import dream_errors.{type Error}
///
/// pub fn installed(version: Int) -> Result(Nil, Error(AgentError)) {
///   validate_schema(version)
/// }
/// ```
pub fn validate_schema(found: Int) -> Result(Nil, Error(AgentError)) {
  case found == schema_version {
    True -> Ok(Nil)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          SchemaOutOfDate(found, schema_version),
        )),
      )
  }
}

/// Preview names for a directory listing at the supplied UTC instant.
/// The first new stamp must be distinct from, and later than, the last
/// existing migration. A previously copied number keeps its original name.
///
/// ### Preview the UTC migration names <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/planned.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/migration.{type Copy, build_copies}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn planned(
///   names: List(String),
///   at now: Timestamp,
/// ) -> Result(List(Copy), Error(AgentError)) {
///   build_copies(names, at: now)
/// }
/// ```
pub fn build_copies(
  names: List(String),
  at now: Timestamp,
) -> Result(List(Copy), Error(AgentError)) {
  let existing =
    names |> filter_map(parse_existing) |> fold(Existing("", 0), add_existing)
  let pending = drop_while(files, is_existing(_, existing.number))
  validate_stamps(pending, existing.stamp, format_stamp(now), now)
}

/// Copy new migrations to an existing application folder, preserving bytes.
/// Only the host applies the resulting files. No connection is opened.
///
/// ### Copy into an application folder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/copied.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/migration.{copy_migrations}
/// import dream_errors.{type Error}
///
/// pub fn copied(folder: String) -> Result(List(String), Error(AgentError)) {
///   copy_migrations(folder)
/// }
/// ```
pub fn copy_migrations(
  folder: String,
) -> Result(List(String), Error(AgentError)) {
  use names <- try(load_names(folder) |> map_error(create_failure))
  use plan <- try(build_copies(names, at: system_time()))
  try_map(plan, copy_file(_, folder))
}

/// Run the migration subcommand from a host CLI. Returns the paths it wrote.
///
/// ### Call the copy command from a host CLI <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/command_copy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/migration.{run_command}
/// import dream_errors.{type Error}
///
/// pub fn command_copy(folder: String) -> Result(List(String), Error(AgentError)) {
///   run_command(["copy", "--to", folder])
/// }
/// ```
pub fn run_command(
  arguments: List(String),
) -> Result(List(String), Error(AgentError)) {
  case arguments {
    ["copy", "--to", folder] if folder != "" -> copy_migrations(folder)
    _ -> Error(create_failure(InvalidCopyCommand))
  }
}

/// Command line entry point. Prints copied paths, or a diagnostic on failure.
///
/// ### Call the copy command from a host CLI <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/command_copy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/migration.{run_command}
/// import dream_errors.{type Error}
///
/// pub fn command_copy(folder: String) -> Result(List(String), Error(AgentError)) {
///   run_command(["copy", "--to", folder])
/// }
/// ```
@external(erlang, "dream_agent_migration_ffi", "main")
pub fn main() -> Nil

fn validate_stamps(
  pending: List(#(Int, String)),
  existing: String,
  stamp: String,
  now: Timestamp,
) -> Result(List(Copy), Error(AgentError)) {
  case compare(existing, stamp), pending {
    Gt, _ -> Error(create_failure(FutureMigration(existing, stamp)))
    Eq, [_, ..] -> Error(create_failure(TimestampInUse(stamp)))
    _, _ -> Ok(map_fold(pending, now, create_copy).1)
  }
}

fn create_failure(reason: MigrationFault) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, CopyFailed(reason)))
}

fn create_copy(at: Timestamp, file: #(Int, String)) -> #(Timestamp, Copy) {
  let name = to_string(file.0) <> "_" <> file.1
  #(
    add(at, seconds(1)),
    Copy(name, format_stamp(at) <> "-dream_agent_" <> name),
  )
}

fn is_existing(file: #(Int, String), number: Int) -> Bool {
  file.0 <= number
}

fn add_existing(previous: Existing, next: Existing) -> Existing {
  let stamp = case compare(previous.stamp, next.stamp) {
    Gt -> previous.stamp
    _ -> next.stamp
  }
  Existing(stamp, max(previous.number, next.number))
}

fn parse_existing(name: String) -> Result(Existing, Nil) {
  use #(stamp, rest) <- try(split_once(name, "-"))
  use <- guard(length(stamp) != 14 || !ends_with(rest, ".sql"), Error(Nil))
  use _ <- try(parse_rfc3339(format_date(stamp)))
  Ok(Existing(stamp, parse_number(rest)))
}

fn parse_number(name: String) -> Int {
  case name {
    "dream_agent_" <> rest ->
      rest |> split_once("_") |> try(parse_prefix) |> unwrap(0)
    _ -> 0
  }
}

fn parse_prefix(parts: #(String, String)) -> Result(Int, Nil) {
  parse(parts.0)
}

fn format_date(stamp: String) -> String {
  slice(stamp, 0, 4)
  <> "-"
  <> slice(stamp, 4, 2)
  <> "-"
  <> slice(stamp, 6, 2)
  <> "T"
  <> slice(stamp, 8, 2)
  <> ":"
  <> slice(stamp, 10, 2)
  <> ":"
  <> slice(stamp, 12, 2)
  <> "Z"
}

fn format_stamp(at: Timestamp) -> String {
  to_rfc3339(at, utc_offset)
  |> slice(0, 19)
  |> replace("-", "")
  |> replace("T", "")
  |> replace(":", "")
}

fn copy_file(copy: Copy, folder: String) -> Result(String, Error(AgentError)) {
  let destination = folder <> "/" <> copy.destination
  use _ <- try(save_copy(copy.source, destination) |> map_error(create_failure))
  Ok(destination)
}

@external(erlang, "dream_agent_migration_ffi", "load_names")
fn load_names(folder: String) -> Result(List(String), MigrationFault)

@external(erlang, "dream_agent_migration_ffi", "save_copy")
fn save_copy(source: String, destination: String) -> Result(Nil, MigrationFault)
