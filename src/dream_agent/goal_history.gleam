//// Read immutable execution snapshots and the judgments available at each snapshot.

import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{type ContentRef}
import dream_agent/execution.{type Run}
import dream_agent/goal.{type GoalRef, Assessment, NotAssessed}
import dream_agent/identity.{type RunId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{HistoryDenied}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{all, contains}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/time/timestamp.{type Timestamp}

/// Select a single run or the independently authorized runs sharing a goal.
pub type Query {
  /// Include only this run's own committed history.
  RunHistory(goal: GoalRef, run: RunId)
  /// Keep judgments from distinct runs separate.
  SharedHistory(goal: GoalRef)
}

/// Pointers to the decision and its basis. Resolving content requires fresh access.
pub type Judgment {
  /// Identify the evaluator and contributing runs as recorded for this version.
  Judgment(
    id: Uuid,
    evaluator: Uuid,
    assessed_at: Timestamp,
    basis: ContentRef,
    contributors: List(RunId),
  )
}

/// An execution snapshot paired with the decision that supports its assessment.
pub type Entry {
  /// The run carries the status, requirements and evidence as of this snapshot.
  Entry(run: Run, goal_version: Uuid, judgment: Option(Judgment))
}

/// Bind a store that authorizes all returned snapshots, evidence and contributing
/// references for the current principal in one consistent read.
pub type Reader {
  /// Return committed history in store order. Check the exact goal version,
  /// assessment identity and run association before projecting each entry.
  Reader(read: fn(Query, Principal) -> Result(List(Entry), Error(AgentError)))
}

/// Read the requested history. Fail the entire read on a scope mismatch.
/// Never infer a judgment from execution or replace it with a later result.
///
/// ### Inspect the history of a goal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_goal_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/goal_history.{
///   type Entry, type Query, type Reader, load_goal_history,
/// }
/// import dream_errors.{type Error}
///
/// pub fn read_goal_history(
///   query: Query,
///   reader: Reader,
///   person: Principal,
/// ) -> Result(List(Entry), Error(AgentError)) {
///   load_goal_history(query, using: reader, by: person)
/// }
/// ```
pub fn load_goal_history(
  query: Query,
  using reader: Reader,
  by person: Principal,
) -> Result(List(Entry), Error(AgentError)) {
  use entries <- try(reader.read(query, person))
  case all(entries, is_scoped(_, query, person.organization)) {
    True -> Ok(entries)
    False -> Error(create_error(HistoryDenied("Goal history mismatch")))
  }
}

fn is_scoped(entry: Entry, query: Query, organization: String) -> Bool {
  case
    entry.run.organization == organization,
    entry.run.goal == Some(query.goal)
  {
    True, True -> is_requested(entry, query)
    _, _ -> False
  }
}

fn is_requested(entry: Entry, query: Query) -> Bool {
  case query {
    RunHistory(_, id) if id != entry.run.id -> False
    _ -> has_basis(entry.run, entry.judgment)
  }
}

fn has_basis(run: Run, judgment: Option(Judgment)) -> Bool {
  case judgment {
    None -> run.assessment == Assessment(NotAssessed, [], [])
    Some(record) -> is_linked(run, record)
  }
}

fn is_linked(run: Run, record: Judgment) -> Bool {
  record.basis.organization == run.organization
  && contains(record.contributors, run.id)
}
