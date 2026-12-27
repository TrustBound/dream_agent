//// Verify stable workflow keys, authorized replay and partial group recovery.

import checked_capacity.{capacity, depth}
import dream_access.{anyone, create_agent_ref, role}
import dream_agent/access.{create_tool_ref}
import dream_agent/action.{ActionRef, ActionRevision, Inconclusive}
import dream_agent/agent.{
  type Agent, type AgentBinding, add_guardrail, add_handoff, add_publication,
  add_subscription, agent, create_binding, get_completion_topic, input, model,
  output,
}
import dream_agent/config.{
  type Branch, type Config, type Definition, type Pin, type Registry,
  type StoredOutput, Branch, Codec, Definition, Pin, StoredInput, StoredOutput,
  add_agent, add_historical_agent, add_provider, add_stage, create_config,
  find_active_pin, find_subscribers, restore_state, validate_config,
}
import dream_agent/decision.{Decision, DecisionVersion}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  InputKey, InputSource, ReaderId, Run, RunAudience, SharedOrder,
}
import dream_agent/failure.{
  type WorkflowFailure, AgentNotAllowed, ExpectedRouteChoices, HeapLimit,
  InterpreterFailed, InvalidLua, InvalidReviewCount, InvalidScriptCall,
  InvalidScriptDuration, InvalidScriptHeap, InvalidScriptResult,
  InvalidScriptWork, InvalidStringBudget, InvalidSuccessCount,
  InvalidWorkInterval, LuaError, MissingExecution, ReductionLimit,
  ScriptCancelled, ScriptDiverged, ScriptFailed, ScriptHostFailed,
  ScriptIdentityChanged, StringTooLong, TimeLimit, WorkerKilled, WorkflowChanged,
  WorkflowIncomplete, WorkflowResultMissing, WorkflowUnavailable,
}
import dream_agent/goal.{Assessment, EvidenceRef, NotAssessed}
import dream_agent/guardrail.{Trip, input_guardrail, output_guardrail}
import dream_agent/identity.{
  type RunId, DecisionId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  CountExecuting, RequestCap, ResolvedControls, RoundLimit, Shape, create_budget,
}
import dream_agent/message.{type ToolResult, ResultText, Succeeded, ToolResult}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{
  Automatic, Cancelled, ConfigInvalid, DefinitionUnavailable,
  Finished as Terminal, GuardrailRejected, IncompatibleAnswer, InvalidStepReply,
  OwnershipLost, RunChanged, Running, StoppedAtLimit, StoredOutputInvalid,
  WaitingForDecision, WaitingForTimer, WorkflowFailed, WrongBranch, WrongStep,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/question.{
  type Question, Declined, FormAnswer, OpenUrlQuestion, UrlOpened,
}
import dream_agent/replay.{
  AccessDenied, Authorized, Available, CheckStatus, Checked, Confirmed,
  ContentUnavailable, Effect, EvidenceMismatch, Finished, MissingDefinition,
  PendingEffect, ReceiptWithoutContent, Removed, RunClosed, StageInvocation,
  Unchecked, Unresolved, UseReceipt, UseRecorded, WorkflowInvocation,
}
import dream_agent/schema.{enum_schema, integer_schema}
import dream_agent/subagent.{type Parent, Parent, TreeClaim}
import dream_agent/topic.{
  MessageId, NamedSource, Publication, create_text_topic, topic,
}
import dream_agent/turn.{
  type Plan as PlanResult, type State, BranchAnswer, NeedModel, NeedParallel,
  NeedPublication, NeedStage, Produced, StageResult, StageWork, StepPosition,
  apply_reply, create_reply, create_state, get_plan, get_request_input,
  get_request_position,
}
import dream_agent/usage.{Usage}
import dream_agent/workflow.{
  type Ballot, type FeedbackReceipt, type GroupStop, type Invocation, type Plan,
  type Progress, type Report, type ReviewRecord, type ReviewRound,
  type ScriptAssignment, type ScriptDefinition, type ScriptHistory,
  type ScriptJournal, type Snapshot, type StepFact, type StepJournal,
  type StepKey, type StepPlan, type StepSnapshot, type ToolAction, type Work,
  type Workflow, type Writer, AcceptDraft, AcceptedDraft, AllRequired,
  AssignGroup, AssignOne, Assigned, AtLeast, AwaitingRevision, Ballot, Begin,
  BestEffort, BranchReport, ConfirmedCancellation, ConfirmedHeapStop, Continue,
  Delay, DraftAccepted, DraftSelected, FeedbackJournal, FeedbackPending,
  FeedbackReceipt, FeedbackRequested, GroupStop, InvokeTool, NoteRecorded,
  ObservedRandom, ObservedTime, Parallel, Partial, PartialSuccess, Plan,
  QuestionAnswered, QuestionFor, QuestionOpen, ReadRandom, ReadTime, RecordNote,
  Recorded, Report, RequiredComplete, RequiredFailed, RequiredPending,
  ReturnFeedback, ReviewBoundary, ReviewJournal, ReviewRecord, ReviewReply,
  ReviewRequest, ReviewRound, ReviewSnapshot, ReviewStopped, Reviewing, Revising,
  Revision, RevisionAccepted, Routed, Runner, ScriptAssignment, ScriptChildren,
  ScriptClock, ScriptDefinition, ScriptHistory, ScriptJournal, ScriptLog,
  ScriptRecord, SendFeedback, Single, Snapshot, Stage, Started, StepDone,
  StepJournal, StepKey, StepPaused, StepPlan, StepSnapshot, StopReview, TimerDue,
  TimerElapsed, ToolAction, ToolEntry, Unconfirmed, Unstarted, Voters, Workflow,
  Writer, create_revision_stage, create_script_budget, create_script_helper,
  invocation_to_key, run_review_step, run_revision_stage, run_script,
  run_script_replay, run_script_with_journal, run_step, run_workflow, workflow,
}
import dream_errors.{type Error, Conflict, Failed, Invalid}
import dream_test/matchers.{be_equal, be_true, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{
  max, namespace_dns, namespace_oid, namespace_url, nil,
  to_string as uuid_to_string,
}
import gleam/dict.{from_list}
import gleam/dynamic/decode.{
  field, int as decode_int, list as decode_list, map, string as decode_text,
  success,
}
import gleam/erlang/process.{
  type Subject, new_subject, receive_forever, self, send, send_abnormal_exit,
  spawn,
}
import gleam/int.{to_string as int_to_string}
import gleam/json.{
  type Json, UnexpectedEndOfInput, array, int, object, string, to_string,
}
import gleam/list.{each, index_map, reverse, try_fold}
import gleam/option.{None, Some}
import gleam/result.{is_ok, try}
import gleam/string.{join, repeat as gleam_string_repeat}
import gleam/time/duration.{milliseconds, nanoseconds, seconds}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/adapter.{adapter}
import snippets/advance_publication.{advance_publication}
import snippets/advance_stage.{advance_stage}
import snippets/check_reports.{check_reports}
import snippets/draw_agent.{draw_agent}
import snippets/drive_agents.{drive_agents}
import snippets/drive_research.{drive_research}
import snippets/map_stage.{check_items}
import snippets/mix_stages.{summarize}
import snippets/order_form.{order_form}
import snippets/parallel_stage.{
  advance_checks, close_checks, inspect_checks, parallel_checks,
}
import snippets/partial_agents.{partial_agents}
import snippets/publish_count.{publish_count}
import snippets/registered.{text_definition}
import snippets/registered_workflow.{register_report, run_report}
import snippets/required_research.{required_research}
import snippets/research_reports.{research_reports}
import snippets/review_decision.{decide_draft}
import snippets/review_delivery.{review_delivery}
import snippets/review_history.{review_history}
import snippets/review_round.{review_round}
import snippets/revision_stage.{review_drafts}
import snippets/revision_step.{revision_step}
import snippets/routed_stage.{routed_stage}
import snippets/run_research.{run_research}
import snippets/run_review.{run_review}
import snippets/stage_reference.{stage_reference}
import snippets/stop_checks.{stop_checks}
import snippets/stop_research.{stop_research}
import snippets/voting_stage.{advance_vote, elect, inspect_vote}
import snippets/workflow_observations.{ask_owner, follow_up, observed_at, sample}
import snippets/workflow_position.{journal_position}
import snippets/workflow_receipt.{check_write}

import snippets/typed_stages.{typed_stages}
import snippets/workflow_keys.{journal_keys}

type Desk {
  Billing
  Returns
  Unknown
}

type Fact {
  AdmittedFeedback(Parent, ReviewRound(String, String))
  Inspected(StepPlan)
  Admitted(Parent, StepPlan)
  Dispatched(Parent, Invocation)
  Committed(Parent, Invocation, Report)
  Stopped(Parent, GroupStop)
  Loaded(Plan)
  Ran(Invocation)
  Saved(Invocation, Report)
  End
}

type Reply =
  Result(Nil, Error(AgentError))

/// Reuse the unit fixtures' registered codecs against a separate test journal.
pub fn resume_fixture_stage(
  scenario: String,
  exchange: fn(String) -> String,
) -> Nil {
  case scenario {
    "vote" -> resume_ballots(exchange)
    "map" -> resume_items(exchange)
    "all" -> resume_parallel(AllRequired, exchange)
    "most" -> resume_parallel(PartialSuccess(AtLeast(1)), exchange)
    _ -> panic as "Unknown recovery fixture"
  }
}

pub fn tests() -> TestSuite {
  describe("Versioned workflow steps", [
    it(
      "decode typed helper results for individual and parallel assignments",
      fn() {
        // Arrange
        let source =
          "local d=assign{agent='classify',say='invoice'} local g=assign_all({{agent='classify',say='invoice'},{agent='classify',say='return'}}) return d,g[1],g[2]"
        // Act
        let actual = run_host_steps(source, desk_journal())
        // Assert
        actual
        |> should
        |> be_equal(Ok(["accounts", "accounts", "service"]))
        |> or_fail_with("Expected projected registered desk outputs")
      },
    ),
    it("reject a result from another helper before projection", fn() {
      // Arrange
      let source = "return assign{agent='classify',say='mismatch'}"
      // Act
      let actual = run_host_steps(source, desk_journal())
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Expected a mismatched producing pin")
    }),
    it("reject a malformed result from a registered helper", fn() {
      // Arrange
      let source = "return assign{agent='classify',say='malformed'}"
      // Act
      let actual = run_host_steps(source, desk_journal())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid stored output",
          AgentError(None, None, StoredOutputInvalid(UnexpectedEndOfInput)),
        )),
      )
      |> or_fail_with("Expected decoder failure")
    }),
    it("reject a different producing pin during replay", fn() {
      // Arrange
      let source = "return assign{agent='r',say='a'}"
      let saved =
        lua_history(source, [
          ScriptChildren(AssignOne(saved_child()), [
            StoredOutput(parent().run.pin, encode("wrong")),
          ]),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Expected a pinned replay")
    }),
    it("rebuild every host call without invoking a live operation", fn() {
      // Arrange
      let source =
        "local v=assign{agent='r',say='a'} local g=assign_all({{agent='r',say='a'}}) note('kept') return v,g[1],now()"
      let saved =
        lua_history(source, [
          ScriptChildren(AssignOne(saved_child()), [script_body("stored")]),
          ScriptChildren(AssignGroup([saved_child()]), [script_body("group")]),
          ScriptLog("kept"),
          ScriptClock(from_unix_seconds(7)),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(Ok(["stored", "group", "1970-01-01T00:00:07Z"]))
      |> or_fail_with("Expected the original call contract")
    }),
    it("resume the first unrecorded position", fn() {
      // Arrange
      let source =
        "local v=assign{agent='r',say='a'} return v,assign{agent='r',say='a'}"
      let saved =
        lua_history(source, [
          ScriptChildren(AssignOne(saved_child()), [script_body("stored")]),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(Ok(["stored", "A"]))
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a different revision before the first call", fn() {
      // Arrange
      let source = "return assign{agent='r',say='a'}"
      let saved = lua_history(source, [])
      let history =
        ScriptHistory(
          ..saved,
          definition: Available(ScriptDefinition(
            DefinitionVersion("old"),
            source,
          )),
        )
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptIdentityChanged)),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject substituted source under the original version", fn() {
      // Arrange
      let source = "return assign{agent='r',say='a'}"
      let saved = lua_history(source, [])
      let history =
        ScriptHistory(
          ..saved,
          definition: Available(lua_definition("return 1")),
        )
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptIdentityChanged)),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a different workflow key", fn() {
      // Arrange
      let source = "return assign{agent='r',say='a'}"
      let saved = lua_history(source, [])
      let history = ScriptHistory(..saved, step: step("other"))
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptIdentityChanged)),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a changed helper alias", fn() {
      // Arrange
      let source = "return assign{agent='unknown',say='a'}"
      let saved =
        lua_history(source, [
          ScriptChildren(AssignOne(saved_child()), [script_body("stored")]),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject changed child input", fn() {
      // Arrange
      let source = "return assign{agent='r',say='b'}"
      let saved =
        lua_history(source, [
          ScriptChildren(AssignOne(saved_child()), [script_body("stored")]),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a missing parallel output", fn() {
      // Arrange
      let source = "return assign_all({{agent='r',say='a'}})"
      let saved =
        lua_history(source, [ScriptChildren(AssignGroup([saved_child()]), [])])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject reordered calls", fn() {
      // Arrange
      let source = "note('kept') return now()"
      let saved =
        lua_history(source, [
          ScriptClock(from_unix_seconds(7)),
          ScriptLog("kept"),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a shorter call sequence before decoding", fn() {
      // Arrange
      let source = "note('kept') return 1"
      let saved =
        lua_history(source, [
          ScriptLog("kept"),
          ScriptClock(from_unix_seconds(7)),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(2))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a changed note inside pcall", fn() {
      // Arrange
      let source = "pcall(note,'changed')"
      let saved = lua_history(source, [ScriptLog("kept")])
      // Act
      let actual = run_lua_replay(lua_definition(source), saved)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject an unrelated record slot", fn() {
      // Arrange
      let source = "return now()"
      let saved = lua_history(source, [ScriptClock(from_unix_seconds(7))])
      let history =
        ScriptHistory(..saved, calls: [
          ScriptRecord(
            step("other"),
            lua_access("other"),
            Available(ScriptClock(from_unix_seconds(7))),
          ),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Workflow script call changed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(ScriptDiverged(1))),
          ),
        )),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a removed source", fn() {
      // Arrange
      let source = "return now()"
      let saved = lua_history(source, [])
      let history = ScriptHistory(..saved, definition: Removed)
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("demo"))))
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject denied history before execution", fn() {
      // Arrange
      let source = "return now()"
      let saved = lua_history(source, [])
      let history = ScriptHistory(..saved, access: AccessDenied)
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("demo", AccessDenied))))
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a deleted result without resampling", fn() {
      // Arrange
      let source = "return now()"
      let saved = lua_history(source, [])
      let history =
        ScriptHistory(..saved, calls: [
          ScriptRecord(step("demo/lua/1"), lua_access("demo/lua/1"), Removed),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("demo/lua/1"))))
      |> or_fail_with("Expected the original call contract")
    }),
    it("reject a revoked record without resampling", fn() {
      // Arrange
      let source = "return now()"
      let saved = lua_history(source, [])
      let history =
        ScriptHistory(..saved, calls: [
          ScriptRecord(
            step("demo/lua/1"),
            AccessDenied,
            Available(ScriptClock(from_unix_seconds(7))),
          ),
        ])
      // Act
      let actual = run_lua_replay(lua_definition(source), history)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable("demo/lua/1", AccessDenied))),
      )
      |> or_fail_with("Expected the original call contract")
    }),
    it("journal ordered group single note and clock calls", fn() {
      // Arrange
      let source =
        "local t=assign_all({{agent='r',say='a'},{agent='r',say='b'}}) local v=assign{agent='r',say='a'} note('ok') return t[1], t[2], v, now()"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(["A", "B", "A", "1970-01-01T00:00:07Z"]))
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject an unknown helper before starting the group", fn() {
      // Arrange
      let source =
        "return assign_all({{agent='r',say='a'},{agent='x',say='b'}})"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(AgentNotAllowed("x"))),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject an unregistered definition", fn() {
      // Arrange
      let source = "return assign{agent='old',say='a'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(AgentNotAllowed("old"))),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject unexpected fields under protected calls", fn() {
      // Arrange
      let source = "pcall(assign,{agent='r',wrong='a'}) return 'bad'"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject incomplete specs under protected calls", fn() {
      // Arrange
      let source = "pcall(assign,{agent='r'}) return 'bad'"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a non text input", fn() {
      // Arrange
      let source = "return assign{agent='r',say=17}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject malformed utf8", fn() {
      // Arrange
      let source = "note(string.char(255))"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject cyclic spec values", fn() {
      // Arrange
      let source = "local x={} x[1]=x assign_all(x)"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject sparse lists", fn() {
      // Arrange
      let source = "return assign_all({[2]={agent='r',say='a'}})"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject unexpected arguments", fn() {
      // Arrange
      let source = "return now(1)"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptCall)),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("preserve the note journal ownership error", fn() {
      // Arrange
      let steps =
        StepJournal(parent(), fn(_, _) { Error(failure()) }, fn(_, _) {
          panic as "lost ownership"
        })
      let journal = ScriptJournal(..script_journal(), steps:)
      // Act
      let actual = run_host_steps("note('x')", journal)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Expected ownership loss")
    }),
    it("preserve the clock journal ownership error", fn() {
      // Arrange
      let steps =
        StepJournal(parent(), fn(_, _) { Error(failure()) }, fn(_, _) {
          panic as "lost ownership"
        })
      let journal = ScriptJournal(..script_journal(), steps:)
      // Act
      let actual = run_host_steps("return now()", journal)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Expected ownership loss")
    }),
    it("reject changed note records", fn() {
      // Arrange
      let source = "note('changed')"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject the wrong clock record", fn() {
      // Arrange
      let source = "return now()"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a refused start", fn() {
      // Arrange
      let source = "return assign{agent='r',say='b'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a missing child report", fn() {
      // Arrange
      let source = "return assign{agent='r',say='missing'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a child job that exits before replying", fn() {
      // Arrange
      let source = "return assign{agent='r',say='gone'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a failed child job", fn() {
      // Arrange
      let source = "return assign{agent='r',say='failed'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject an oversized child result", fn() {
      // Arrange
      let source = "return assign{agent='r',say='big'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(StringTooLong(1024))),
          ),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("reject a self wait", fn() {
      // Arrange
      let source = "return assign{agent='r',say='self'}"
      // Act
      let actual = run_host(source)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptHostFailed))),
        )),
      )
      |> or_fail_with("Expected the checked script outcome")
    }),
    it("report an unexpected worker exit without leaking the exit reason", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(1),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      let decoder =
        map(decode_list(decode_int), fn(_) {
          send_abnormal_exit(self(), "private")
        })
      // Act
      let actual = run_script("return 7", budget:, decoder:, evidence: None)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InterpreterFailed)),
          ),
        )),
      )
      |> or_fail_with("Expected a private worker exit")
    }),
    it("return every decoded result", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "return 7,42",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok([7, 42]))
      |> or_fail_with("Expected to return every decoded result")
    }),
    it("accept an empty return list", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "return",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("Expected to accept an empty return list")
    }),
    it("reject incompatible result values", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "return 'private'",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptResult)),
          ),
        )),
      )
      |> or_fail_with("Expected to reject incompatible result values")
    }),
    it("reject a recursive return table", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local v={} v.self=v return v",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(InvalidScriptResult)),
          ),
        )),
      )
      |> or_fail_with("Expected to reject a recursive return table")
    }),
    it("keep invalid Lua private", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "return (",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(InvalidLua))),
        )),
      )
      |> or_fail_with("Expected to keep invalid Lua private")
    }),
    it("keep a script error private", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "error('private')",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(LuaError))),
        )),
      )
      |> or_fail_with("Expected to keep a script error private")
    }),
    it("stop even inside a protected call", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "pcall(string.rep,'x',1025) return 1",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(StringTooLong(1024))),
          ),
        )),
      )
      |> or_fail_with("Expected to stop even inside a protected call")
    }),
    it("interrupt busy execution at the deadline", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(200),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "while true do end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(TimeLimit(200)))),
        )),
      )
      |> or_fail_with("Expected to interrupt busy execution at the deadline")
    }),
    it("leave an unexplained kill unclassified", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local t={} for i=1,10000000 do t[i]=i end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(WorkerKilled))),
        )),
      )
      |> or_fail_with("Expected to leave an unexplained kill unclassified")
    }),
    it("preserve uncertain evidence", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local t={} for i=1,10000000 do t[i]=i end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: Some(fn(_) { Unconfirmed }),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(WorkerKilled))),
        )),
      )
      |> or_fail_with("Expected to preserve uncertain evidence")
    }),
    it("accept a heap termination record", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local t={} for i=1,10000000 do t[i]=i end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: Some(fn(_) { ConfirmedHeapStop }),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(
            None,
            None,
            WorkflowFailed(ScriptFailed(HeapLimit(100_000))),
          ),
        )),
      )
      |> or_fail_with("Expected to accept a heap termination record")
    }),
    it("preserve a confirmed cancellation", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local t={} for i=1,10000000 do t[i]=i end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: Some(fn(_) { ConfirmedCancellation }),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(ScriptCancelled))),
        )),
      )
      |> or_fail_with("Expected to preserve a confirmed cancellation")
    }),
    it("preserve uncertainty if evidence fails", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1_000_000_000,
          interval: milliseconds(4_294_967_295),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "local t={} for i=1,10000000 do t[i]=i end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: Some(fn(_) { panic as "private" }),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Workflow script failed",
          AgentError(None, None, WorkflowFailed(ScriptFailed(WorkerKilled))),
        )),
      )
      |> or_fail_with("Expected to preserve uncertainty if evidence fails")
    }),
    it("stop at the sampled work budget", fn() {
      // Arrange
      let assert Ok(budget) =
        create_script_budget(
          duration: milliseconds(60_000),
          reductions: 5_000_000,
          interval: milliseconds(1),
          heap_words: 100_000,
          string_bytes: 1024,
        )
      // Act
      let actual =
        run_script(
          "while true do end",
          budget:,
          decoder: decode_list(decode_int),
          evidence: None,
        )
      // Assert
      has_sampled_work(actual)
      |> should
      |> be_true
      |> or_fail_with("Expected the sampled work count")
    }),
    it("reject a string allowance of 0 bytes", fn() {
      // Arrange
      let bytes = 0
      // Act
      let actual =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1,
          interval: milliseconds(1),
          heap_words: 100_000,
          string_bytes: bytes,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "String budget must be positive",
          AgentError(None, None, ConfigInvalid(InvalidStringBudget(bytes))),
        )),
      )
      |> or_fail_with("Expected invalid string bytes")
    }),
    it("reject a string allowance of -1 bytes", fn() {
      // Arrange
      let bytes = -1
      // Act
      let actual =
        create_script_budget(
          duration: milliseconds(2000),
          reductions: 1,
          interval: milliseconds(1),
          heap_words: 100_000,
          string_bytes: bytes,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "String budget must be positive",
          AgentError(None, None, ConfigInvalid(InvalidStringBudget(bytes))),
        )),
      )
      |> or_fail_with("Expected invalid string bytes")
    }),
    it("reject zero script duration before execution", fn() {
      // Arrange
      let value = milliseconds(0)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: value,
          interval: milliseconds(1),
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script duration must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidScriptDuration(value))),
        )),
      )
      |> or_fail_with("Expected a configuration error for zero script duration")
    }),
    it("reject negative script duration before execution", fn() {
      // Arrange
      let value = nanoseconds(-1)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: value,
          interval: milliseconds(1),
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script duration must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidScriptDuration(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for negative script duration",
      )
    }),
    it("reject fractional script duration before execution", fn() {
      // Arrange
      let value = nanoseconds(1_500_000)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: value,
          interval: milliseconds(1),
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script duration must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidScriptDuration(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for fractional script duration",
      )
    }),
    it("reject oversized script duration before execution", fn() {
      // Arrange
      let value = milliseconds(4_294_967_296)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: value,
          interval: milliseconds(1),
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script duration must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidScriptDuration(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for oversized script duration",
      )
    }),
    it("reject zero script interval before execution", fn() {
      // Arrange
      let value = milliseconds(0)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: value,
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Work interval must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidWorkInterval(value))),
        )),
      )
      |> or_fail_with("Expected a configuration error for zero script interval")
    }),
    it("reject negative script interval before execution", fn() {
      // Arrange
      let value = nanoseconds(-1)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: value,
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Work interval must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidWorkInterval(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for negative script interval",
      )
    }),
    it("reject fractional script interval before execution", fn() {
      // Arrange
      let value = nanoseconds(1_500_000)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: value,
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Work interval must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidWorkInterval(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for fractional script interval",
      )
    }),
    it("reject oversized script interval before execution", fn() {
      // Arrange
      let value = milliseconds(4_294_967_296)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: value,
          reductions: 1,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Work interval must be 1 to 4294967295 whole milliseconds",
          AgentError(None, None, ConfigInvalid(InvalidWorkInterval(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for oversized script interval",
      )
    }),
    it("reject zero script reductions before execution", fn() {
      // Arrange
      let value = 0
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: milliseconds(1),
          reductions: value,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script work budget must be positive",
          AgentError(None, None, ConfigInvalid(InvalidScriptWork(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for zero script reductions",
      )
    }),
    it("reject negative script reductions before execution", fn() {
      // Arrange
      let value = -1
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: milliseconds(1),
          interval: milliseconds(1),
          reductions: value,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script work budget must be positive",
          AgentError(None, None, ConfigInvalid(InvalidScriptWork(value))),
        )),
      )
      |> or_fail_with(
        "Expected a configuration error for negative script reductions",
      )
    }),
    it("reject a disabled heap before starting a script", fn() {
      // Arrange
      let duration = milliseconds(1)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          duration:,
          reductions: 1,
          interval: duration,
          heap_words: 0,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Script heap is below the VM minimum",
          AgentError(None, None, ConfigInvalid(InvalidScriptHeap(0))),
        )),
      )
      |> or_fail_with("Expected an invalid script heap")
    }),
    it("accept the maximum script active time", fn() {
      // Arrange
      let duration = milliseconds(4_294_967_295)
      let interval = milliseconds(1)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: duration,
          reductions: 1,
          interval: interval,
        )
      // Assert
      actual
      |> is_ok
      |> should
      |> be_true
      |> or_fail_with("Expected an exact boundary for active time")
    }),
    it("accept the maximum script sampling interval", fn() {
      // Arrange
      let duration = milliseconds(1)
      let interval = milliseconds(4_294_967_295)
      // Act
      let actual =
        create_script_budget(
          string_bytes: 1024,
          heap_words: 100_000,
          duration: duration,
          reductions: 1,
          interval: interval,
        )
      // Assert
      actual
      |> is_ok
      |> should
      |> be_true
      |> or_fail_with("Expected an exact boundary for sampling interval")
    }),
    it(
      "open the exact rejected history for the configured reviewer and recover its pending decision",
      fn() {
        // Arrange
        let events = new_subject()
        let journal =
          ReviewJournal(fn(owner, request) {
            send(events, #(owner, request))
            Ok(open_review())
          })
        let boundary = ReviewBoundary(rejected_history())
        let waiting = Ok(StepPaused(WaitingForDecision(DecisionId(max))))
        let expected = #(parent(), review_request())
        // Act
        let actual = #(
          read_boundary(boundary, journal),
          read_boundary(boundary, journal),
          receive_forever(events),
          receive_forever(events),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(waiting, waiting, expected, expected))
        |> or_fail_with(
          "Expected to open the exact rejected history for the configured reviewer and recover its pending decision",
        )
      },
    ),
    it("choose the original draft even after a later rewrite", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(1)))
      let expected = Ok(StepDone(DraftSelected(1, "draft")))
      // Act
      let actual = #(open_boundary(saved), open_boundary(saved))
      // Assert
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with(
        "Expected to choose the original draft even after a later rewrite",
      )
    }),
    it("choose the most recent draft by its displayed position", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(2)))
      let expected = Ok(StepDone(DraftSelected(2, "revised draft")))
      // Act
      let actual = #(open_boundary(saved), open_boundary(saved))
      // Assert
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with(
        "Expected to choose the most recent draft by its displayed position",
      )
    }),
    it(
      "replay the one authorized feedback request without starting a writer",
      fn() {
        // Arrange
        let saved = with_review_reply(Available(SendFeedback))
        let expected =
          Ok(StepDone(FeedbackRequested(later_record("more evidence").round)))
        // Act
        let actual = #(open_boundary(saved), open_boundary(saved))
        // Assert
        actual
        |> should
        |> be_equal(#(expected, expected))
        |> or_fail_with(
          "Expected to replay the one authorized feedback request without starting a writer",
        )
      },
    ),
    it("stop at the committed review count", fn() {
      // Arrange
      let saved = with_review_reply(Available(StopReview))
      let expected = Ok(StepDone(ReviewStopped(StoppedAtLimit(RoundLimit(2)))))
      // Act
      let actual = #(open_boundary(saved), open_boundary(saved))
      // Assert
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with("Expected to stop at the committed review count")
    }),
    it("reject a nonexistent position before the first draft", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(0)))
      let expected = changed_boundary()
      // Act
      let actual = #(open_boundary(saved), open_boundary(saved))
      // Assert
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with(
        "Expected to reject a nonexistent position before the first draft",
      )
    }),
    it("reject a selection beyond the reviewed history", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(3)))
      let expected = changed_boundary()
      // Act
      let actual = #(open_boundary(saved), open_boundary(saved))
      // Assert
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with(
        "Expected to reject a selection beyond the reviewed history",
      )
    }),
    it("refuse a reply from a different version", fn() {
      // Arrange
      let saved = open_review()
      let reply =
        ReviewReply(
          saved.decision.id,
          DecisionVersion(max),
          Available(StopReview),
        )
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, reply: Some(reply)))
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with("Expected to refuse a reply from a different version")
    }),
    it("refuse an answer taken from another decision", fn() {
      // Arrange
      let saved = open_review()
      let reply =
        ReviewReply(
          DecisionId(nil),
          saved.decision.version,
          Available(SendFeedback),
        )
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, reply: Some(reply)))
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with(
        "Expected to refuse an answer taken from another decision",
      )
    }),
    it("keep an erased decision closed", fn() {
      // Arrange
      let saved = open_review()
      let decision = Decision(..saved.decision, details: Removed)
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, decision:))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing(decision_step().key))))
      |> or_fail_with("Expected to keep an erased decision closed")
    }),
    it("refuse a removed answer without reopening the original question", fn() {
      // Arrange
      let saved = with_review_reply(Removed)
      // Act
      let actual = open_boundary(saved)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing(decision_step().key))))
      |> or_fail_with(
        "Expected to refuse a removed answer without reopening the original question",
      )
    }),
    it("refuse the old history after permission changes", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(1)))
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, access: AccessDenied))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable(decision_step().key, AccessDenied))),
      )
      |> or_fail_with(
        "Expected to refuse the old history after permission changes",
      )
    }),
    it(
      "preserve a journal error without inferring that the question is missing",
      fn() {
        // Arrange
        let journal = ReviewJournal(fn(_, _) { Error(failure()) })
        // Act
        let actual = read_boundary(ReviewBoundary(rejected_history()), journal)
        // Assert
        actual
        |> should
        |> be_equal(Error(failure()))
        |> or_fail_with(
          "Expected to preserve a journal error without inferring that the question is missing",
        )
      },
    ),
    it("refuse a substituted first draft on recovery", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(1)))
      let first = committed_review()
      let changed =
        ReviewRecord(..first, round: ReviewRound(..first.round, draft: "other"))
      let decision =
        Decision(
          ..saved.decision,
          details: Available(
            ReviewRequest(..review_request(), history: [
              changed,
              later_record("more evidence"),
            ]),
          ),
        )
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, decision:))
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with(
        "Expected to refuse a substituted first draft on recovery",
      )
    }),
    it("refuse a changed reviewer rule on recovery", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(1)))
      let decision =
        Decision(
          ..saved.decision,
          details: Available(
            ReviewRequest(..review_request(), answered_by: anyone()),
          ),
        )
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, decision:))
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with("Expected to refuse a changed reviewer rule on recovery")
    }),
    it("refuse a different organization on recovery", fn() {
      // Arrange
      let saved = with_review_reply(Available(AcceptDraft(1)))
      let decision = Decision(..saved.decision, organization: "elsewhere")
      // Act
      let actual = open_boundary(ReviewSnapshot(..saved, decision:))
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with("Expected to refuse a different organization on recovery")
    }),
    it("reject an empty review journal before opening a decision", fn() {
      // Arrange
      let result = ReviewBoundary([])
      let journal = ReviewJournal(fn(_, _) { Error(failure()) })
      // Act
      let actual = read_boundary(result, journal)
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with(
        "Expected to reject an empty review journal before opening a decision",
      )
    }),
    it(
      "reject a stage that already accepted a draft before opening a decision",
      fn() {
        // Arrange
        let result = RevisionAccepted("draft", rejected_history())
        let journal = ReviewJournal(fn(_, _) { Error(failure()) })
        // Act
        let actual = read_boundary(result, journal)
        // Assert
        actual
        |> should
        |> be_equal(changed_boundary())
        |> or_fail_with(
          "Expected to reject a stage that already accepted a draft before opening a decision",
        )
      },
    ),
    it(
      "reject a history missing the last rejection before opening a decision",
      fn() {
        // Arrange
        let result =
          ReviewBoundary([ReviewRecord(..committed_review(), receipt: None)])
        let journal = ReviewJournal(fn(_, _) { Error(failure()) })
        // Act
        let actual = read_boundary(result, journal)
        // Assert
        actual
        |> should
        |> be_equal(changed_boundary())
        |> or_fail_with(
          "Expected to reject a history missing the last rejection before opening a decision",
        )
      },
    ),
    it(
      "reject a positive verdict hidden behind a rejection before opening a decision",
      fn() {
        // Arrange
        let last = later_record("more evidence")
        let result =
          ReviewBoundary([
            committed_review(),
            ReviewRecord(
              ..last,
              round: ReviewRound(..last.round, verdict: "answer"),
            ),
          ])
        let journal = ReviewJournal(fn(_, _) { Error(failure()) })
        // Act
        let actual = read_boundary(result, journal)
        // Assert
        actual
        |> should
        |> be_equal(changed_boundary())
        |> or_fail_with(
          "Expected to reject a positive verdict hidden behind a rejection before opening a decision",
        )
      },
    ),
    it("reject a different final key before opening a decision", fn() {
      // Arrange
      let last = later_record("more evidence")
      let result =
        ReviewBoundary([
          committed_review(),
          ReviewRecord(
            ..last,
            round: ReviewRound(..last.round, step: step("another")),
          ),
        ])
      let journal = ReviewJournal(fn(_, _) { Error(failure()) })
      // Act
      let actual = read_boundary(result, journal)
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with(
        "Expected to reject a different final key before opening a decision",
      )
    }),
    it("reject already admitted final feedback before opening a decision", fn() {
      // Arrange
      let last = later_record("more evidence")
      let result =
        ReviewBoundary([
          committed_review(),
          ReviewRecord(
            ..last,
            receipt: Some(
              FeedbackReceipt(
                ..saved_feedback(last.round),
                accepted_position: 3,
              ),
            ),
          ),
        ])
      let journal = ReviewJournal(fn(_, _) { Error(failure()) })
      // Act
      let actual = read_boundary(result, journal)
      // Assert
      actual
      |> should
      |> be_equal(changed_boundary())
      |> or_fail_with(
        "Expected to reject already admitted final feedback before opening a decision",
      )
    }),
    it("reject a zero review count before loading any draft", fn() {
      // Arrange
      let flow = replay(snapshot(single(), []))
      // Act
      let actual = check_rounds(flow, original_draft(), 0, private_journal())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Review count must be positive",
          AgentError(None, None, ConfigInvalid(InvalidReviewCount(0))),
        )),
      )
      |> or_fail_with(
        "Expected to reject a zero review count before loading any draft",
      )
    }),
    it("reject a negative review count before loading any draft", fn() {
      // Arrange
      let flow = replay(snapshot(single(), []))
      // Act
      let actual = check_rounds(flow, original_draft(), -1, private_journal())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Review count must be positive",
          AgentError(None, None, ConfigInvalid(InvalidReviewCount(-1))),
        )),
      )
      |> or_fail_with(
        "Expected to reject a negative review count before loading any draft",
      )
    }),
    it("accept the original draft on the last allowed review", fn() {
      // Arrange
      let original = original_draft()
      let expected =
        ReviewRound(..saved_review("answer"), writer: original.writer)
      let flow =
        replay(
          snapshot(
            Plan(expected.step, child_pin(), [
              #(Reviewing(original.writer), encode("draft")),
            ]),
            [answer(expected.reviewer, "answer")],
          ),
        )
      // Act
      let actual = check_rounds(flow, original, 1, private_journal())
      // Assert
      actual
      |> should
      |> be_equal(Ok(RevisionAccepted("draft", [ReviewRecord(expected, None)])))
      |> or_fail_with(
        "Expected to accept the original draft on the last allowed review",
      )
    }),
    it("accept the original draft before the last review", fn() {
      // Arrange
      let original = original_draft()
      let expected =
        ReviewRound(..saved_review("answer"), writer: original.writer)
      let flow =
        replay(
          snapshot(
            Plan(expected.step, child_pin(), [
              #(Reviewing(original.writer), encode("draft")),
            ]),
            [answer(expected.reviewer, "answer")],
          ),
        )
      // Act
      let actual = check_rounds(flow, original, 2, private_journal())
      // Assert
      actual
      |> should
      |> be_equal(Ok(RevisionAccepted("draft", [ReviewRecord(expected, None)])))
      |> or_fail_with(
        "Expected to accept the original draft before the last review",
      )
    }),
    it(
      "count the first rejection and leave its feedback unsent at the boundary",
      fn() {
        // Arrange
        let flow = review_after_restart("answer", RunId(max), new_subject())
        // Act
        let actual = check_rounds(flow, original_draft(), 1, private_journal())
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ReviewBoundary([ReviewRecord(committed_review().round, None)])),
        )
        |> or_fail_with(
          "Expected to count the first rejection and leave its feedback unsent at the boundary",
        )
      },
    ),
    it(
      "reject a final automatic admission that conflicts with the review count",
      fn() {
        // Arrange
        let flow = review_after_restart("answer", RunId(max), new_subject())
        // Act
        let actual =
          check_rounds(flow, original_draft(), 1, recovered_journal())
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
        |> or_fail_with(
          "Expected to reject a final automatic admission that conflicts with the review count",
        )
      },
    ),
    it(
      "deliver one verdict to the original writer session and review the revised draft",
      fn() {
        // Arrange
        let events = new_subject()
        let flow = fresh_review(events)
        // Act
        let actual =
          observe(
            check_rounds(flow, original_draft(), 2, admit_once(events)),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(
            RevisionAccepted("revised draft", [
              committed_review(),
              later_record("answer"),
            ]),
          ),
          review_dispatches(),
        ))
        |> or_fail_with(
          "Expected to deliver one verdict to the original writer session and review the revised draft",
        )
      },
    ),
    it(
      "recover after the first rejection and admit only its missing feedback",
      fn() {
        // Arrange
        let events = new_subject()
        let flow = review_after_restart("answer", RunId(max), new_subject())
        // Act
        let actual =
          observe(
            check_rounds(flow, original_draft(), 2, admit_once(events)),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(
              RevisionAccepted("revised draft", [
                committed_review(),
                later_record("answer"),
              ]),
            ),
            [AdmittedFeedback(parent(), committed_review().round)],
          ),
        )
        |> or_fail_with(
          "Expected to recover after the first rejection and admit only its missing feedback",
        )
      },
    ),
    it(
      "recover a saved admission and both children without repeating work",
      fn() {
        // Arrange
        let flow = review_after_restart("answer", RunId(max), new_subject())
        // Act
        let actual =
          check_rounds(flow, original_draft(), 2, recovered_journal())
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            RevisionAccepted("revised draft", [
              committed_review(),
              later_record("answer"),
            ]),
          ),
        )
        |> or_fail_with(
          "Expected to recover a saved admission and both children without repeating work",
        )
      },
    ),
    it(
      "hand back both rejected drafts in order without submitting the last verdict",
      fn() {
        // Arrange
        let flow =
          review_after_restart("more evidence", RunId(max), new_subject())
        // Act
        let actual =
          check_rounds(flow, original_draft(), 2, recovered_journal())
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ReviewBoundary([committed_review(), later_record("more evidence")]),
          ),
        )
        |> or_fail_with(
          "Expected to hand back both rejected drafts in order without submitting the last verdict",
        )
      },
    ),
    it("reject a writer bound to a different registered version", fn() {
      // Arrange
      let flow = replay(snapshot(single(), []))
      // Act
      let actual =
        check_rounds(flow, Revision(writer(), "draft"), 2, private_journal())
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected to reject a writer bound to a different registered version",
      )
    }),
    it(
      "reject overlapping reviewer and writer keys before opening the journal",
      fn() {
        // Arrange
        let flow = replay(snapshot(single(), []))
        let branch = Branch(binding(), definition())
        let assert Ok(stage) =
          create_revision_stage(
            branch,
            reviewer: branch,
            accepted: is_accepted,
            rounds: 2,
          )
        // Act
        let actual =
          run_revision_stage(
            flow,
            stage,
            original: original_draft(),
            writer_key: "same",
            review_key: "same",
            journal: private_journal(),
          )
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowChanged("same"))))
        |> or_fail_with(
          "Expected to reject overlapping reviewer and writer keys before opening the journal",
        )
      },
    ),
    it("withhold the next draft when feedback authority is lost", fn() {
      // Arrange
      let flow = review_after_restart("answer", RunId(max), new_subject())
      let journal =
        FeedbackJournal(..private_journal(), load: fn(_, _) { Error(failure()) })
      // Act
      let actual = check_rounds(flow, original_draft(), 2, journal)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected to withhold the next draft when feedback authority is lost",
      )
    }),
    it("stop before writer launch if the feedback commit is uncertain", fn() {
      // Arrange
      let flow = review_after_restart("answer", RunId(max), new_subject())
      let journal =
        FeedbackJournal(..private_journal(), commit: fn(_, _) {
          Error(failure())
        })
      // Act
      let actual = check_rounds(flow, original_draft(), 2, journal)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected to stop before writer launch if the feedback commit is uncertain",
      )
    }),
    it("refuse a prior writer run recycled after two verdicts", fn() {
      // Arrange
      let base =
        review_after_restart("more evidence", RunId(max), new_subject())
      let flow =
        Workflow(..base, load: fn(parent, plan: Plan) {
          recycled_writer(base, parent, plan)
        })
      let journal =
        FeedbackJournal(..recovered_journal(), commit: fn(_, round) {
          Ok(FeedbackReceipt(..saved_feedback(round), accepted_position: 3))
        })
      // Act
      let actual = check_rounds(flow, original_draft(), 3, journal)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a prior writer run recycled after two verdicts",
      )
    }),
    it(
      "refuse a non-increasing feedback receipt before the next revision",
      fn() {
        // Arrange
        let flow =
          review_after_restart("more evidence", RunId(max), new_subject())
        let journal =
          FeedbackJournal(..recovered_journal(), commit: fn(_, round) {
            Ok(saved_feedback(round))
          })
        // Act
        let actual = check_rounds(flow, original_draft(), 3, journal)
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
        |> or_fail_with(
          "Expected to refuse a non-increasing feedback receipt before the next revision",
        )
      },
    ),
    it("run a registered workflow without a model provider", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)

      // Act
      let actual =
        run_report(flow, StoredInput(pin, encode("tea")), report, codec)
      // Assert
      actual
      |> should
      |> be_equal(Ok("Report for tea"))
      |> or_fail_with(
        "Expected to run a registered workflow without a model provider",
      )
    }),
    it("recover the historical callback after an active workflow upgrade", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let latest = DefinitionVersion("writer-v2")
      let newer =
        workflow(name: "report", run: unexpected_workflow)
        |> create_binding(reference: pin.agent)
      let assert Ok(registry) =
        create_config()
        |> add_historical_agent(report, definition: codec)
        |> add_agent(newer, definition: text_definition(latest))
        |> validate_config
      let flow = Workflow(..ready(), registry:)

      // Act
      let actual = #(
        find_active_pin(pin.agent, registry),
        run_report(flow, StoredInput(pin, encode("tea")), report, codec),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Pin(pin.agent, latest)), Ok("Report for tea")))
      |> or_fail_with(
        "Expected to recover the historical callback after an active workflow upgrade",
      )
    }),
    it("withhold execution for a cancelled workflow", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)
      let run =
        Run(..flow.parent.run, status: Terminal(Cancelled("lee", "pause")))
      let flow = Workflow(..flow, parent: Parent(..flow.parent, run: run))
      // Act
      let actual =
        run_report(flow, StoredInput(pin, encode("tea")), report, codec)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(parent().run.id),
            None,
            RunChanged,
          )),
        ),
      )
      |> or_fail_with("Expected to withhold execution for a cancelled workflow")
    }),
    it("reject a different pinned input before decoding", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)

      // Act
      let actual =
        run_report(flow, StoredInput(child_pin(), "invalid"), report, codec)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(parent().run.id),
            None,
            RunChanged,
          )),
        ),
      )
      |> or_fail_with(
        "Expected to reject a different pinned input before decoding",
      )
    }),
    it("reject a substituted workflow callback before execution", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)

      // Act
      let actual =
        run_workflow(
          flow,
          input: StoredInput(pin, encode("tea")),
          agent: report,
          definition: codec,
          run: unexpected_workflow,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected to reject a substituted workflow callback before execution",
      )
    }),
    it("reject different workflow codecs under the same pin", fn() {
      // Arrange
      let pin = parent().run.pin
      let report = register_report(pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)
      let wrong =
        Definition(
          ..codec,
          output: Codec(fn(_) { string("other") }, codec.output.decode),
        )
      // Act
      let actual =
        run_report(flow, StoredInput(pin, encode("tea")), report, wrong)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected to reject different workflow codecs under the same pin",
      )
    }),
    it("honor the registered workflow input guardrail", fn() {
      // Arrange
      let pin = parent().run.pin
      let report =
        workflow(name: "guarded", run: checked_workflow)
        |> add_guardrail(
          input_guardrail(name: "check", check: fn(_) { Trip("private") }),
        )
        |> create_binding(reference: pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)
      // Act
      let actual =
        run_workflow(
          flow,
          input: StoredInput(pin, encode("tea")),
          agent: report,
          definition: codec,
          run: checked_workflow,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("guarded"),
            GuardrailRejected("check", "private"),
          )),
        ),
      )
      |> or_fail_with(
        "Expected to honor the registered workflow input guardrail",
      )
    }),
    it("honor the registered workflow output guardrail", fn() {
      // Arrange
      let pin = parent().run.pin
      let report =
        workflow(name: "guarded", run: checked_workflow)
        |> add_guardrail(
          output_guardrail(name: "check", check: fn(_) { Trip("private") }),
        )
        |> create_binding(reference: pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)
      // Act
      let actual =
        run_workflow(
          flow,
          input: StoredInput(pin, encode("tea")),
          agent: report,
          definition: codec,
          run: checked_workflow,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("guarded"),
            GuardrailRejected("check", "private"),
          )),
        ),
      )
      |> or_fail_with(
        "Expected to honor the registered workflow output guardrail",
      )
    }),
    it(
      "pass the current tree claim and inherited budget to the registered workflow",
      fn() {
        // Arrange
        let pin = parent().run.pin
        let report =
          workflow(name: "checked", run: checked_workflow)
          |> create_binding(reference: pin.agent)
        let codec = text_definition(pin.version)
        let assert Ok(registry) =
          create_config()
          |> add_agent(report, definition: codec)
          |> validate_config
        let flow = Workflow(..ready(), registry:)
        // Act
        let actual =
          run_workflow(
            flow,
            input: StoredInput(pin, encode("tea")),
            agent: report,
            definition: codec,
            run: checked_workflow,
          )
        // Assert
        actual
        |> should
        |> be_equal(Ok("tea"))
        |> or_fail_with(
          "Expected to pass the current tree claim and inherited budget to the registered workflow",
        )
      },
    ),
    it("execute a journaled child through the registered workflow", fn() {
      // Arrange
      let pin = parent().run.pin
      let report =
        workflow(name: "lead", run: review_workflow)
        |> create_binding(reference: pin.agent)
      let codec = text_definition(pin.version)
      let assert Ok(registry) =
        create_config()
        |> add_provider(adapter())
        |> add_agent(binding(), definition: definition())
        |> add_agent(report, definition: codec)
        |> validate_config
      let flow = Workflow(..ready(), registry:)
      // Act
      let actual =
        run_workflow(
          flow,
          input: StoredInput(pin, encode("draft")),
          agent: report,
          definition: codec,
          run: review_workflow,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok("answer"))
      |> or_fail_with(
        "Expected to execute a journaled child through the registered workflow",
      )
    }),

    it("admit one timer and read its original absolute deadline", fn() {
      // Arrange
      let events = new_subject()
      let saved = witnessed(delay_plan(), TimerDue(from_unix_seconds(25)))
      let first = StepSnapshot(..saved, fact: None)
      let store = new_operation(first, saved, events)
      // Act
      let actual = observe(run_step(follow_up(seconds(15)), store), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(StepPaused(WaitingForTimer(from_unix_seconds(25)))), [
          Inspected(delay_plan()),
          Admitted(parent(), delay_plan()),
          Inspected(delay_plan()),
        ]),
      )
      |> or_fail_with(
        "Expected the workflow to admit one timer and read its original absolute deadline",
      )
    }),
    it("keep a parked timer under the original deadline on replay", fn() {
      // Arrange
      let store = journal(delay_plan(), TimerDue(from_unix_seconds(25)))
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepPaused(WaitingForTimer(from_unix_seconds(25)))))
      |> or_fail_with(
        "Expected the workflow to keep a parked timer under the original deadline on replay",
      )
    }),
    it("finish a fired timer without creating another one", fn() {
      // Arrange
      let store = journal(delay_plan(), TimerElapsed)
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepDone(Nil)))
      |> or_fail_with(
        "Expected the workflow to finish a fired timer without creating another one",
      )
    }),
    it("reject a changed wait on a reused key", fn() {
      // Arrange
      let store = journal(delay_plan(), TimerElapsed)
      // Act
      let actual = run_step(follow_up(seconds(20)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("follow-up"))))
      |> or_fail_with(
        "Expected the workflow to reject a changed wait on a reused key",
      )
    }),
    it("reject an unrelated observation for a wait", fn() {
      // Arrange
      let store = journal(delay_plan(), ObservedRandom(<<>>))
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("follow-up"))))
      |> or_fail_with(
        "Expected the workflow to reject an unrelated observation for a wait",
      )
    }),
    it("reject the absence of a fact after admission", fn() {
      // Arrange
      let events = new_subject()
      let saved = witnessed(delay_plan(), TimerDue(from_unix_seconds(25)))
      let first = StepSnapshot(..saved, fact: None)
      let store = new_operation(first, first, events)
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowIncomplete("follow-up"))))
      |> or_fail_with(
        "Expected the workflow to reject the absence of a fact after admission",
      )
    }),
    it("recheck access after the start transaction returns", fn() {
      // Arrange
      let events = new_subject()
      let saved = witnessed(delay_plan(), TimerDue(from_unix_seconds(25)))
      let first = StepSnapshot(..saved, fact: None)
      let store =
        new_operation(
          first,
          StepSnapshot(..saved, access: AccessDenied),
          events,
        )
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable("follow-up", AccessDenied))),
      )
      |> or_fail_with(
        "Expected the workflow to recheck access after the start transaction returns",
      )
    }),
    it("stop on an uncertain admission without requesting a second start", fn() {
      // Arrange

      let saved = witnessed(delay_plan(), TimerDue(from_unix_seconds(25)))
      let first = StepSnapshot(..saved, fact: None)
      let store =
        StepJournal(..saved_observation(first), start: fn(_, _) {
          Error(failure())
        })
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the workflow to stop on an uncertain admission without requesting a second start",
      )
    }),
    it("refuse to disclose time after a permission change", fn() {
      // Arrange
      let initial = witnessed(delay_plan(), TimerElapsed)
      let store =
        saved_observation(StepSnapshot(..initial, access: AccessDenied))
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable("follow-up", AccessDenied))),
      )
      |> or_fail_with(
        "Expected the workflow to refuse to disclose time after a permission change",
      )
    }),
    it("retain the missing body on a removed observation", fn() {
      // Arrange
      let initial = witnessed(delay_plan(), TimerElapsed)
      let store =
        saved_observation(StepSnapshot(..initial, fact: Some(Removed)))
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("follow-up"))))
      |> or_fail_with(
        "Expected the workflow to retain the missing body on a removed observation",
      )
    }),
    it("reject a returned record from another run", fn() {
      // Arrange
      let initial = witnessed(delay_plan(), TimerElapsed)
      let store =
        saved_observation(
          StepSnapshot(
            ..initial,
            plan: StepPlan(
              StepKey(..step("follow-up"), run: RunId(max)),
              Delay(seconds(15)),
            ),
          ),
        )
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("follow-up"))))
      |> or_fail_with(
        "Expected the workflow to reject a returned record from another run",
      )
    }),
    it("reject a mismatched workflow definition", fn() {
      // Arrange
      let initial = witnessed(delay_plan(), TimerElapsed)
      let store =
        saved_observation(StepSnapshot(..initial, access: MissingDefinition))
      // Act
      let actual = run_step(follow_up(seconds(15)), store)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable("follow-up", MissingDefinition))),
      )
      |> or_fail_with(
        "Expected the workflow to reject a mismatched workflow definition",
      )
    }),
    it("return the original time under a new owner", fn() {
      // Arrange
      let stored =
        journal(
          StepPlan(step("observed"), ReadTime),
          ObservedTime(from_unix_seconds(7)),
        )
      let owner = parent()
      let takeover =
        Parent(
          ..owner,
          claim: TreeClaim(
            ..owner.claim,
            owner: namespace_url,
            generation: owner.claim.generation + 1,
          ),
        )
      let store = StepJournal(..stored, parent: takeover)
      // Act
      let actual = observed_at(store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepDone(from_unix_seconds(7))))
      |> or_fail_with(
        "Expected the workflow to return the original time under a new owner",
      )
    }),
    it("replay the exact random bytes including zeros", fn() {
      // Arrange
      let store =
        journal(
          StepPlan(step("sample"), ReadRandom),
          ObservedRandom(<<0, 7, 255, 0>>),
        )
      // Act
      let actual = sample(store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepDone(<<0, 7, 255, 0>>)))
      |> or_fail_with(
        "Expected the workflow to replay the exact random bytes including zeros",
      )
    }),
    it("reject a time receipt in a random position", fn() {
      // Arrange
      let store =
        journal(
          StepPlan(step("sample"), ReadRandom),
          ObservedTime(from_unix_seconds(7)),
        )
      // Act
      let actual = sample(store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("sample"))))
      |> or_fail_with(
        "Expected the workflow to reject a time receipt in a random position",
      )
    }),
    it("reject a random receipt in a time position", fn() {
      // Arrange
      let store =
        journal(StepPlan(step("observed"), ReadTime), ObservedRandom(<<1>>))
      // Act
      let actual = observed_at(store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("observed"))))
      |> or_fail_with(
        "Expected the workflow to reject a random receipt in a time position",
      )
    }),
    it(
      "keep named observations in the same namespace as named child groups",
      fn() {
        // Arrange
        let request = StepPlan(step("review"), ReadTime)
        let expected =
          journal_keys(
            single(),
            Begin(
              step("review"),
              Single,
              StoredInput(child_pin(), encode("draft")),
            ),
          ).0
        // Act
        let actual = journal_position(request)
        // Assert
        actual
        |> should
        |> be_equal(expected)
        |> or_fail_with(
          "Expected the workflow to keep named observations in the same namespace as named child groups",
        )
      },
    ),
    it("reuse the exact question while its answer is pending", fn() {
      // Arrange
      let store = journal(owner_plan(), QuestionOpen(DecisionId(max)))
      // Act
      let actual = run_step(ask_owner(desk_question(), anyone()), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepPaused(WaitingForDecision(DecisionId(max)))))
      |> or_fail_with(
        "Expected the workflow to reuse the exact question while its answer is pending",
      )
    }),
    it(
      "return a committed answer as data without issuing another question",
      fn() {
        // Arrange
        let store =
          journal(owner_plan(), QuestionAnswered(DecisionId(nil), UrlOpened))
        // Act
        let actual = run_step(ask_owner(desk_question(), anyone()), store)
        // Assert
        actual
        |> should
        |> be_equal(Ok(StepDone(UrlOpened)))
        |> or_fail_with(
          "Expected the workflow to return a committed answer as data without issuing another question",
        )
      },
    ),
    it("reject a question with a changed audience", fn() {
      // Arrange
      let store =
        journal(owner_plan(), QuestionAnswered(DecisionId(nil), UrlOpened))
      // Act
      let actual = run_step(ask_owner(desk_question(), role("reviews")), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("owner"))))
      |> or_fail_with(
        "Expected the workflow to reject a question with a changed audience",
      )
    }),
    it("reject an unrelated timer at a question position", fn() {
      // Arrange
      let store = journal(owner_plan(), TimerElapsed)
      // Act
      let actual = run_step(ask_owner(desk_question(), anyone()), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("owner"))))
      |> or_fail_with(
        "Expected the workflow to reject an unrelated timer at a question position",
      )
    }),
    it("validate an answer with the reconstructed form schema", fn() {
      // Arrange
      let assert Ok(before) = order_form()
      let assert Ok(after) = order_form()
      let request = StepPlan(step("owner"), QuestionFor(before, anyone()))
      let answer = FormAnswer(object([#("order", int(3))]))
      let store = journal(request, QuestionAnswered(DecisionId(nil), answer))
      // Act
      let actual = run_step(ask_owner(after, anyone()), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepDone(answer)))
      |> or_fail_with(
        "Expected the workflow to validate an answer with the reconstructed form schema",
      )
    }),
    it("preserve a refusal to answer without using a fallback", fn() {
      // Arrange
      let store =
        journal(owner_plan(), QuestionAnswered(DecisionId(nil), Declined))
      // Act
      let actual = run_step(ask_owner(desk_question(), anyone()), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(StepDone(Declined)))
      |> or_fail_with(
        "Expected the workflow to preserve a refusal to answer without using a fallback",
      )
    }),
    it("retain a completed write and never dispatch it twice", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(Finished(Available(committed_result()))),
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(UseRecorded(committed_result())))
      |> or_fail_with(
        "Expected the workflow to retain a completed write and never dispatch it twice",
      )
    }),
    it("leave an unconfirmed write outstanding", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(PendingEffect(refund().effect, Unchecked)),
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(CheckStatus(refund().effect)))
      |> or_fail_with(
        "Expected the workflow to leave an unconfirmed write outstanding",
      )
    }),
    it("distinguish inconclusive evidence from a confirmed effect", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(PendingEffect(refund().effect, Checked(Inconclusive([])))),
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Unresolved(refund().effect, Inconclusive([]))))
      |> or_fail_with(
        "Expected the workflow to distinguish inconclusive evidence from a confirmed effect",
      )
    }),
    it(
      "reuse a confirmed receipt after losing the original tool response",
      fn() {
        // Arrange
        let store =
          journal(
            write_plan(),
            ToolEntry(PendingEffect(
              refund().effect,
              Confirmed(
                refund().effect,
                EvidenceRef(nil),
                Available(committed_result()),
              ),
            )),
          )
        // Act
        let actual = check_write(refund(), store)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(UseReceipt(refund().effect, EvidenceRef(nil), committed_result())),
        )
        |> or_fail_with(
          "Expected the workflow to reuse a confirmed receipt after losing the original tool response",
        )
      },
    ),
    it("reject a pending effect belonging to another revision", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(PendingEffect(
            Effect(ActionRef(nil), ActionRevision(namespace_dns)),
            Unchecked,
          )),
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("write"))))
      |> or_fail_with(
        "Expected the workflow to reject a pending effect belonging to another revision",
      )
    }),
    it("refuse confirmation for another business action", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(PendingEffect(
            refund().effect,
            Confirmed(
              Effect(ActionRef(max), ActionRevision(max)),
              EvidenceRef(nil),
              Available(committed_result()),
            ),
          )),
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(EvidenceMismatch))
      |> or_fail_with(
        "Expected the workflow to refuse confirmation for another business action",
      )
    }),
    it("reject a changed tool argument under the same action revision", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(Finished(Available(committed_result()))),
        )
      let changed = ToolAction(..refund(), arguments: string("other"))
      // Act
      let actual = check_write(changed, store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("write"))))
      |> or_fail_with(
        "Expected the workflow to reject a changed tool argument under the same action revision",
      )
    }),
    it("reject a link acknowledgement submitted as an answer on a form", fn() {
      // Arrange
      let assert Ok(before) = order_form()
      let assert Ok(after) = order_form()
      let request = StepPlan(step("owner"), QuestionFor(before, anyone()))
      let answer = UrlOpened
      let store = journal(request, QuestionAnswered(DecisionId(nil), answer))
      // Act
      let actual = run_step(ask_owner(after, anyone()), store)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with(
        "Expected the workflow to reject a link acknowledgement submitted as an answer on a form",
      )
    }),
    it("preserve a removed tool result as a completed fact", fn() {
      // Arrange
      let store = journal(write_plan(), ToolEntry(Finished(Removed)))
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ContentUnavailable))
      |> or_fail_with(
        "Expected the workflow to preserve a removed tool result as a completed fact",
      )
    }),
    it("keep the receipt reference after removing the confirmation body", fn() {
      // Arrange
      let stored = Confirmed(refund().effect, EvidenceRef(max), Removed)
      let store =
        journal(write_plan(), ToolEntry(PendingEffect(refund().effect, stored)))
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ReceiptWithoutContent(refund().effect, EvidenceRef(max))))
      |> or_fail_with(
        "Expected the workflow to keep the receipt reference after removing the confirmation body",
      )
    }),
    it("refuse a different tool at the same key", fn() {
      // Arrange
      let store =
        journal(
          write_plan(),
          ToolEntry(Finished(Available(committed_result()))),
        )
      let changed = ToolAction(..refund(), tool: create_tool_ref(nil))
      // Act
      let actual = check_write(changed, store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("write"))))
      |> or_fail_with(
        "Expected the workflow to refuse a different tool at the same key",
      )
    }),
    it(
      "use one admission and recheck its exact pending revision before status lookup",
      fn() {
        // Arrange
        let events = new_subject()
        let pending = ToolEntry(PendingEffect(refund().effect, Unchecked))
        let record = witnessed(write_plan(), pending)
        let store =
          new_operation(StepSnapshot(..record, fact: None), record, events)
        // Act
        let actual = observe(check_write(refund(), store), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(CheckStatus(refund().effect)), [
            Inspected(write_plan()),
            Admitted(parent(), write_plan()),
            Inspected(write_plan()),
          ]),
        )
        |> or_fail_with(
          "Expected the workflow to use one admission and recheck its exact pending revision before status lookup",
        )
      },
    ),
    it("reject a positional grant for the same named observation", fn() {
      // Arrange
      let saved =
        witnessed(
          write_plan(),
          ToolEntry(Finished(Available(committed_result()))),
        )
      let pin = parent().run.pin
      let access = Authorized(StageInvocation(pin.agent, pin.version, "write"))
      let store = saved_observation(StepSnapshot(..saved, access: access))
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("write", access))))
      |> or_fail_with(
        "Expected the workflow to reject a positional grant for the same named observation",
      )
    }),
    it("withhold a tool result if admission readback changes the request", fn() {
      // Arrange
      let events = new_subject()
      let before =
        witnessed(
          write_plan(),
          ToolEntry(Finished(Available(committed_result()))),
        )
      let other = StepPlan(step("write"), ReadTime)
      let store =
        new_operation(
          StepSnapshot(..before, fact: None),
          StepSnapshot(..before, plan: other),
          events,
        )
      // Act
      let actual = check_write(refund(), store)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("write"))))
      |> or_fail_with(
        "Expected the workflow to withhold a tool result if admission readback changes the request",
      )
    }),

    it("link every nested route exit to the next stage in order", fn() {
      // Arrange
      let nested =
        route() |> create_binding(reference: create_agent_ref(namespace_dns))
      let subject =
        agent(name: "service")
        |> add_stage(nested, definition: definition())
        |> add_stage(count_agent(), definition: measure())
        |> add_stage(report_agent(), definition: describe_count())
      // Act
      let actual = draw_agent(subject)
      // Assert
      actual
      |> should
      |> be_equal(
        "flowchart TD\n  n0[\"service\"]\n  n1[\"front_desk\"]\n  n0 --> n1\n  n2[\"classifier\"]\n  n1 --> n2\n  n3[\"billing\"]\n  n2 -->|\"billing\"| n3\n  n4[\"researcher\"]\n  n2 -->|\"returns\"| n4\n  n5[\"count\"]\n  n3 --> n5\n  n4 --> n5\n  n6[\"describe\"]\n  n5 --> n6",
      )
      |> or_fail_with(
        "Expected the diagram to link every nested route exit to the next stage in order",
      )
    }),
    it("use the bound choice table without invoking a selector again", fn() {
      // Arrange
      let events = new_subject()
      let router =
        agent(name: "classify")
        |> model(Model("example", "local", ModelOptions([])))
        |> output(
          enum_schema(#("check | amount", Billing), [#("other", Returns)]),
        )
        |> create_binding(reference: create_agent_ref(namespace_oid))
      let assert Ok(path) =
        routed_stage(router, desk_codec(), fn(choice) {
          send(events, Loaded(classification()))
          select(choice)
        })
      let subject = path |> add_stage(binding(), definition: definition())
      // Act
      let actual = observe(draw_agent(subject), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          "flowchart TD\n  n0[\"front_desk\"]\n  n1[\"classify\"]\n  n0 --> n1\n  n2[\"billing\"]\n  n1 -->|\"check #124; amount\"| n2\n  n3[\"researcher\"]\n  n1 -->|\"other\"| n3\n  n4[\"researcher\"]\n  n2 --> n4\n  n3 --> n4",
          [Loaded(classification()), Loaded(classification())],
        ),
      )
      |> or_fail_with(
        "Expected the diagram to use the bound choice table without invoking a selector again",
      )
    }),
    it(
      "join the tail of a routed destination and leave handoffs separate",
      fn() {
        // Arrange
        let nested =
          agent(name: "research")
          |> add_stage(binding(), definition: definition())
          |> create_binding(reference: create_agent_ref(namespace_dns))
        let assert Ok(path) =
          routed_stage(classifier(), desk_codec(), fn(desk) {
            case desk {
              Returns -> Branch(nested, definition())
              _ -> select(desk)
            }
          })
        let alternate =
          agent(name: "alternate")
          |> add_stage(billing(), definition: desk_definition())
        let subject =
          path
          |> add_handoff(to: alternate, description: "private")
          |> add_stage(count_agent(), definition: measure())
        // Act
        let actual = draw_agent(subject)
        // Assert
        actual
        |> should
        |> be_equal(
          "flowchart TD\n  n0[\"front_desk\"]\n  n1[\"alternate\"]\n  n0 -.->|handoff| n1\n  n2[\"billing\"]\n  n1 --> n2\n  n3[\"classifier\"]\n  n0 --> n3\n  n4[\"billing\"]\n  n3 -->|\"billing\"| n4\n  n5[\"research\"]\n  n3 -->|\"returns\"| n5\n  n6[\"researcher\"]\n  n5 --> n6\n  n7[\"count\"]\n  n4 --> n7\n  n6 --> n7",
        )
        |> or_fail_with(
          "Expected the diagram to join the tail of a routed destination and leave handoffs separate",
        )
      },
    ),

    it("resolve declared choices through a stage and a nested route", fn() {
      // Arrange
      let assert Ok(child) =
        routed_stage(classifier(), desk_codec(), fn(_) {
          Branch(classifier(), desk_codec())
        })
      let nested =
        child |> create_binding(reference: create_agent_ref(namespace_dns))
      let stage =
        agent(name: "delegated")
        |> add_stage(nested, definition: desk_codec())
        |> create_binding(reference: create_agent_ref(nil))
      // Act
      let assert Ok(root) = routed_stage(stage, desk_codec(), select)
      let state = create_state(root, input: "ticket", reference: "run")
      let assert Ok(next) = stage_reply(state, encode_desk(Returns))
      let actual = stage_reference(next)
      // Assert
      actual
      |> should
      |> be_equal(Some(child_pin().agent))
      |> or_fail_with(
        "Expected the route to resolve declared choices through a stage and a nested route",
      )
    }),

    it("pass the original request through the selected child codec", fn() {
      // Arrange
      let state = create_state(route(), input: "original", reference: "here")
      // Act
      let assert Ok(NeedStage(first)) = get_plan(state)
      let assert Ok(next) = stage_reply(state, encode_desk(Billing))
      let assert Ok(NeedStage(target)) = get_plan(next)
      let assert Ok(final) = stage_reply(next, envelope("resolved"))
      let actual = #(
        get_request_input(first),
        get_request_input(target),
        stage_reference(next),
        get_plan(final),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StageWork(
          desk_codec().version,
          "1/choice",
          "classifier",
          string("original"),
        ),
        StageWork(
          desk_definition().version,
          "1",
          "billing",
          envelope("original"),
        ),
        Some(selected().agent.agent),
        Ok(Produced("resolved")),
      ))
      |> or_fail_with(
        "Expected the route to pass the original request through the selected child codec",
      )
    }),
    it("continue the next stage after a different declared destination", fn() {
      // Arrange
      let root = route() |> add_stage(count_agent(), definition: measure())
      let state = create_state(root, input: "original", reference: "here")
      // Act
      let assert Ok(target) = stage_reply(state, encode_desk(Returns))
      let assert Ok(next) = stage_reply(target, string("report"))
      let assert Ok(NeedStage(request)) = get_plan(next)
      let assert Ok(final) = stage_reply(next, int(6))
      let actual = #(
        stage_reference(target),
        get_request_input(request),
        get_plan(final),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Some(child_pin().agent),
        StageWork(measure().version, "2", "count", string("report")),
        Ok(Produced(6)),
      ))
      |> or_fail_with(
        "Expected the route to continue the next stage after a different declared destination",
      )
    }),
    it("reject an undeclared typed value from the classifier codec", fn() {
      // Arrange
      let state = create_state(route(), input: "original", reference: "here")
      // Act
      let actual = stage_reply(state, encode_desk(Unknown))
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with(
        "Expected the route to reject an undeclared typed value from the classifier codec",
      )
    }),
    it("require a classifier with declared choices", fn() {
      // Arrange
      let pick = fn(_value: Int) { Branch(binding(), definition()) }
      // Act
      let actual = routed_stage(count_agent(), measure(), pick)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("count"),
            ConfigInvalid(ExpectedRouteChoices),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the route to require a classifier with declared choices",
      )
    }),
    it(
      "check every destination at registration including an unused choice",
      fn() {
        // Arrange
        let config = front_desk()
        // Act
        let actual = validate_config(config)
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with(
          "Expected the route to check every destination at registration including an unused choice",
        )
      },
    ),
    it(
      "use stable group and slot keys even if the deployed destination changes",
      fn() {
        // Arrange
        let plan = selected()
        let call = routed_call()
        // Act
        let actual = journal_keys(plan, call)
        // Assert
        actual
        |> should
        |> be_equal(#("[[\"1\"]]", "[[\"1\"],null]"))
        |> or_fail_with(
          "Expected the route to use stable group and slot keys even if the deployed destination changes",
        )
      },
    ),
    it(
      "recover a committed selection after losing the owner before admission",
      fn() {
        // Arrange
        let events = new_subject()
        let initial =
          route_flow(
            [classified(), stage_snapshot(selected(), Unstarted)],
            events,
          )
        let stopped =
          Runner(..initial.runner, run: fn(_, _) { Error(failure()) })
        let before = Workflow(..initial, runner: stopped)
        let accepted =
          Report(
            RunId(max),
            Ok(StoredOutput(selected().agent, to_string(envelope("resolved")))),
          )
        let saved =
          completed_stage(
            selected(),
            RunId(max),
            to_string(envelope("resolved")),
          )
        let restored =
          route_flow(
            [classified(), stage_snapshot(selected(), Unstarted), saved],
            events,
          )
        let owner =
          Parent(
            ..restored.parent,
            claim: TreeClaim(
              ..restored.parent.claim,
              generation: 2,
              owner: namespace_url,
            ),
          )
        let runner =
          Runner(..restored.runner, run: fn(current, call) {
            send(events, Dispatched(current, call))
            Ok(accepted)
          })
        let after = Workflow(..restored, runner:, parent: owner)
        // Act
        let stopped_result = sequence(before)
        let recovered = sequence(after)
        let actual = observe(#(stopped_result, recovered), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            #(
              Error(failure()),
              Ok(Produced(StoredOutput(parent().run.pin, encode("resolved")))),
            ),
            [
              Loaded(classification()),
              Loaded(selected()),
              Loaded(classification()),
              Loaded(selected()),
              Dispatched(owner, routed_call()),
              Committed(owner, routed_call(), accepted),
              Loaded(selected()),
            ],
          ),
        )
        |> or_fail_with(
          "Expected the route to recover a committed selection after losing the owner before admission",
        )
      },
    ),
    it(
      "restore a historical route and codec without reactivating its subscription",
      fn() {
        // Arrange
        let events = new_subject()
        let saved =
          completed_stage(selected(), RunId(max), to_string(envelope("done")))
        let flow = stage_flow([classified(), saved], events)
        let wire = DefinitionVersion("dispatch")
        let latest = DefinitionVersion("writer-v2")
        let registered = get_versioned_routes(wire, latest)
        let active = Pin(parent().run.pin.agent, latest)
        // Act
        let restored =
          observe(sequence(Workflow(..flow, registry: registered)), events)
        let recipients =
          find_subscribers(NamedSource("reports", wire), registered)
        let actual = #(
          restored,
          recipients,
          find_active_pin(create_agent_ref(max), registered),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          #(Ok(Produced(StoredOutput(parent().run.pin, encode("done")))), [
            Loaded(classification()),
            Loaded(selected()),
          ]),
          [active],
          Ok(Pin(create_agent_ref(max), latest)),
        ))
        |> or_fail_with(
          "Expected the old branch envelope and just the current subscriber",
        )
      },
    ),
    it("return the stored route result without issuing another child", fn() {
      // Arrange
      let events = new_subject()
      let saved =
        completed_stage(selected(), RunId(max), to_string(envelope("done")))
      let flow = route_flow([classified(), saved], events)
      // Act
      let actual = observe(sequence(flow), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Produced(StoredOutput(parent().run.pin, encode("done")))), [
          Loaded(classification()),
          Loaded(selected()),
        ]),
      )
      |> or_fail_with(
        "Expected the route to return the stored route result without issuing another child",
      )
    }),
    it(
      "stop a deployment from silently switching the selected target version",
      fn() {
        // Arrange
        let events = new_subject()
        let plan = selected()
        let stored =
          Plan(
            ..plan,
            agent: Pin(..plan.agent, version: DefinitionVersion("historical")),
          )
        let flow =
          route_flow([classified(), stage_snapshot(stored, Unstarted)], events)
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(problem(WorkflowChanged("1"))), [
            Loaded(classification()),
            Loaded(selected()),
          ]),
        )
        |> or_fail_with(
          "Expected the route to stop a deployment from silently switching the selected target version",
        )
      },
    ),
    it("stop the same version from selecting a different agent", fn() {
      // Arrange
      let events = new_subject()
      let plan = selected()
      let stored =
        Plan(..plan, agent: Pin(..plan.agent, agent: child_pin().agent))
      let flow =
        route_flow([classified(), stage_snapshot(stored, Unstarted)], events)
      // Act
      let actual = observe(sequence(flow), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(problem(WorkflowChanged("1"))), [
          Loaded(classification()),
          Loaded(selected()),
        ]),
      )
      |> or_fail_with(
        "Expected the route to stop the same version from selecting a different agent",
      )
    }),
    it("reject a selection bound to a different classifier slot", fn() {
      // Arrange
      let events = new_subject()
      let plan = selected()
      let stored =
        Plan(..plan, inputs: [
          #(
            Routed(classification().agent, "another/choice"),
            to_string(envelope("draft")),
          ),
        ])
      let flow =
        route_flow([classified(), stage_snapshot(stored, Unstarted)], events)
      // Act
      let actual = observe(sequence(flow), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(problem(WorkflowChanged("1"))), [
          Loaded(classification()),
          Loaded(selected()),
        ]),
      )
      |> or_fail_with(
        "Expected the route to reject a selection bound to a different classifier slot",
      )
    }),
    it(
      "withhold a branch after the recorded classifier result is removed",
      fn() {
        // Arrange
        let events = new_subject()
        let removed =
          stage_snapshot(
            classification(),
            Recorded(RunId(namespace_oid), Removed),
          )
        let flow = route_flow([removed], events)
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(problem(WorkflowResultMissing("1/choice"))), [
            Loaded(classification()),
          ]),
        )
        |> or_fail_with(
          "Expected the route to withhold a branch after the recorded classifier result is removed",
        )
      },
    ),
    it(
      "recheck access for the target even after reading an authorized choice",
      fn() {
        // Arrange
        let events = new_subject()
        let denied =
          Snapshot(
            ..stage_snapshot(selected(), Unstarted),
            access: AccessDenied,
          )
        let flow = route_flow([classified(), denied], events)
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(problem(WorkflowUnavailable("1", AccessDenied))), [
            Loaded(classification()),
            Loaded(selected()),
          ]),
        )
        |> or_fail_with(
          "Expected the route to recheck access for the target even after reading an authorized choice",
        )
      },
    ),

    it(
      "select a child by stable reference and clear it after the last reply",
      fn() {
        // Arrange
        let state = create_state(summary(), input: "draft", reference: "here")
        // Act
        let assert Ok(next) = stage_reply(state, int(5))
        let assert Ok(done) = stage_reply(next, string("five"))
        let actual = #(
          stage_reference(state),
          stage_reference(next),
          stage_reference(done),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Some(first_stage().agent.agent),
          Some(second_stage().agent.agent),
          None,
        ))
        |> or_fail_with(
          "Expected the stage driver to select a child by stable reference and clear it after the last reply",
        )
      },
    ),
    it(
      "block the next child when a previously finished stage loses permission",
      fn() {
        // Arrange
        let first = first_stage()
        let child = RunId(namespace_oid)
        let saved = completed_stage(first, child, "5")
        let events = new_subject()
        let flow = stage_flow([Snapshot(..saved, access: AccessDenied)], events)
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(problem(WorkflowUnavailable("1", AccessDenied))), [
            Loaded(first),
          ]),
        )
        |> or_fail_with(
          "Expected the stage driver to block the next child when a previously finished stage loses permission",
        )
      },
    ),
    it("keep removed intermediate content from recreating a stage", fn() {
      // Arrange
      let first = first_stage()
      let events = new_subject()
      let flow =
        stage_flow(
          [stage_snapshot(first, Recorded(RunId(namespace_oid), Removed))],
          events,
        )
      // Act
      let actual = observe(sequence(flow), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(problem(WorkflowResultMissing("1"))), [Loaded(first)]),
      )
      |> or_fail_with(
        "Expected the stage driver to keep removed intermediate content from recreating a stage",
      )
    }),

    it(
      "restore a registered publication without registering the channel as a child",
      fn() {
        // Arrange
        let initial = restore(stage_registry(publishing()))
        let assert Ok(staged) = stage_reply(initial, int(5))
        // Act
        let assert Ok(NeedPublication(request)) = get_plan(staged)
        let actual = get_request_input(request).build(MessageId(nil))
        // Assert
        actual
        |> should
        |> be_equal(Publication(
          "numbers",
          DefinitionVersion("v1"),
          MessageId(nil),
          uuid_to_string(nil),
          None,
          "5",
        ))
        |> or_fail_with("The registered stage retains its topic codec")
      },
    ),
    it(
      "bind a publication to the registered parent and step before continuing",
      fn() {
        // Arrange
        let flow =
          Workflow(
            ..stage_flow([], new_subject()),
            registry: stage_registry(publishing()),
          )
        let assert Ok(state) = stage_reply(restore(flow.registry), int(5))
        let events = new_subject()
        // Act
        let assert Ok(next) =
          advance_publication(state, flow, fn(owner, key, work) {
            send(events, #(owner, key, work.build(MessageId(max)).body))
            Ok(MessageId(nil))
          })
        let assert Ok(NeedStage(child)) = get_plan(next)
        let actual = #(receive_forever(events), get_request_input(child))
        // Assert
        actual
        |> should
        |> be_equal(#(
          #(parent(), step("2"), "5"),
          StageWork(describe_count().version, "3", "describe", int(5)),
        ))
        |> or_fail_with(
          "Preserve the typed stage input after a duplicate receipt",
        )
      },
    ),
    it("validate the registered parent of a terminal publication", fn() {
      // Arrange
      let channel =
        create_text_topic(name: "reports", version: DefinitionVersion("v1"))
      let root = agent(name: "reports") |> add_publication(to: channel)
      let flow =
        Workflow(
          ..stage_flow([], new_subject()),
          registry: stage_registry(root),
        )
      let state = restore(flow.registry)
      // Act
      let assert Ok(next) =
        advance_publication(state, flow, fn(_, _, _) { Ok(MessageId(nil)) })
      let actual = get_plan(next)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(StoredOutput(parent().run.pin, encode("draft")))))
      |> or_fail_with("Keep the original registered result")
    }),
    it("keep a refused initial publication ahead of its child", fn() {
      // Arrange
      let channel =
        create_text_topic(name: "reports", version: DefinitionVersion("v1"))
      let root =
        agent(name: "reports")
        |> add_publication(to: channel)
        |> add_stage(count_agent(), definition: measure())
        |> add_stage(report_agent(), definition: describe_count())
      let flow =
        Workflow(
          ..stage_flow([], new_subject()),
          registry: stage_registry(root),
        )
      let state = restore(flow.registry)
      let reason = problem(WorkflowUnavailable("1", AccessDenied))
      // Act
      let actual =
        advance_publication(state, flow, fn(_, _, _) { Error(reason) })
      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with("Refuse the transition")
    }),
    it("reject publication for a different run before exposing the body", fn() {
      // Arrange
      let flow =
        Workflow(
          ..stage_flow([], new_subject()),
          registry: stage_registry(publishing()),
        )
      let assert Ok(state) = stage_reply(restore(flow.registry), int(5))
      let other = Run(..flow.parent.run, id: RunId(max))
      let changed = Workflow(..flow, parent: Parent(..flow.parent, run: other))
      // Act
      let actual = advance_publication(state, changed, fn(_, _, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(other.id),
            None,
            WorkflowFailed(WorkflowChanged("2")),
          )),
        ),
      )
      |> or_fail_with("Require the matching execution")
    }),
    it("reject a substituted registered publication definition", fn() {
      // Arrange
      let assert Ok(state) =
        stage_reply(restore(stage_registry(publishing())), int(5))
      let flow = stage_flow([], new_subject())
      // Act
      let actual = advance_publication(state, flow, fn(_, _, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Require the original contract")
    }),
    it("refuse managed publication from an unregistered turn", fn() {
      // Arrange
      let initial =
        create_state(
          publishing(),
          input: "draft",
          reference: uuid_to_string(namespace_dns),
        )
      let assert Ok(state) = stage_reply(initial, int(5))
      let flow =
        Workflow(
          ..stage_flow([], new_subject()),
          registry: stage_registry(publishing()),
        )
      // Act
      let actual = advance_publication(state, flow, fn(_, _, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            InvalidStepReply(WrongStep),
          )),
        ),
      )
      |> or_fail_with("Local turns cannot establish registration")
    }),
    it("reject an attempt to publish a synthetic completion", fn() {
      // Arrange
      let definition =
        agent(name: "summary")
        |> add_stage(count_agent(), definition: measure())
        |> add_publication(to: get_completion_topic(count_agent()))
      let initial = create_state(definition, input: "draft", reference: "here")
      // Act
      let actual = stage_reply(initial, int(5))
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Only a producing run owns a completion")
    }),
    it("preserve a broken stage chain through a publication declaration", fn() {
      // Arrange
      let definition =
        summary()
        |> output(integer_schema())
        |> add_publication(to: get_completion_topic(count_agent()))
      // Act
      let actual =
        get_plan(create_state(definition, input: "draft", reference: "here"))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("summary"),
            ConfigInvalid(MissingExecution),
          )),
        ),
      )
      |> or_fail_with("A publication cannot repair a missing model")
    }),
    it("return the original structured model result after a publication", fn() {
      // Arrange
      let initial =
        create_state(publishing_model(), input: "draft", reference: "here")
      let assert Ok(staged) = read_model(initial)
      let assert Ok(NeedPublication(request)) = get_plan(staged)
      // Act
      let assert Ok(done) =
        apply_reply(staged, create_reply(request, result: Ok(MessageId(nil))))
      let actual = #(get_request_input(request).key, get_plan(done))
      // Assert
      actual
      |> should
      |> be_equal(#("1", Ok(Produced(5))))
      |> or_fail_with("Publish the checked value and retain its type")
    }),
    it("preserve consecutive model publications before the first child", fn() {
      // Arrange
      let stages =
        publishing_model()
        |> add_publication(to: count_topic())
        |> add_stage(report_agent(), definition: describe_count())
      let initial = create_state(stages, input: "draft", reference: "here")
      let assert Ok(first) = read_model(initial)
      let assert Ok(NeedPublication(one)) = get_plan(first)
      let assert Ok(second) =
        apply_reply(first, create_reply(one, result: Ok(MessageId(nil))))
      let assert Ok(NeedPublication(two)) = get_plan(second)
      // Act
      let assert Ok(third) =
        apply_reply(
          second,
          create_reply(two, result: Ok(MessageId(namespace_oid))),
        )
      let assert Ok(NeedStage(child)) = get_plan(third)
      let actual = #(
        get_request_input(one).key,
        get_request_input(two).key,
        get_request_input(child),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        "1",
        "2",
        StageWork(describe_count().version, "3", "describe", int(5)),
      ))
      |> or_fail_with("Every publication needs its own slot")
    }),
    it("publish the original input without a model or child", fn() {
      // Arrange
      let root: Agent(String, Int, Int) =
        agent(name: "echo") |> add_publication(to: count_topic())
      let initial = create_state(root, input: 7, reference: "here")
      let assert Ok(NeedPublication(request)) = get_plan(initial)
      // Act
      let assert Ok(done) =
        apply_reply(initial, create_reply(request, result: Ok(MessageId(nil))))
      let actual = #(
        get_request_position(request),
        get_request_input(request).build(MessageId(nil)).body,
        get_plan(done),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(StepPosition("here", 0), "7", Ok(Produced(7))))
      |> or_fail_with("Commit before releasing the original input")
    }),
    it("preserve the first child input after publishing a direct value", fn() {
      // Arrange
      let root =
        agent(name: "echo")
        |> add_publication(to: count_topic())
        |> add_stage(report_agent(), definition: describe_count())
      let initial = create_state(root, input: 7, reference: "here")
      let assert Ok(NeedPublication(request)) = get_plan(initial)
      // Act
      let assert Ok(next) =
        apply_reply(initial, create_reply(request, result: Ok(MessageId(nil))))
      let assert Ok(NeedStage(child)) = get_plan(next)
      let actual = #(get_request_position(child), get_request_input(child))
      // Assert
      actual
      |> should
      |> be_equal(#(
        StepPosition("here", 1),
        StageWork(describe_count().version, "2", "describe", int(7)),
      ))
      |> or_fail_with("Use a separate position for the child")
    }),
    it("deny a private direct message before exposing a builder", fn() {
      // Arrange
      let root: Agent(String, Int, Int) =
        agent(name: "echo")
        |> add_publication(to: count_topic())
        |> add_guardrail(
          output_guardrail(name: "exit", check: fn(_) { Trip("private") }),
        )
      // Act
      let actual = get_plan(create_state(root, input: 7, reference: "here"))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("echo"),
            GuardrailRejected("exit", "private"),
          )),
        ),
      )
      |> or_fail_with("Output screening applies before delivery")
    }),
    it("reject a fabricated completion before returning its input", fn() {
      // Arrange
      let root: Agent(String, Int, Int) =
        agent(name: "echo")
        |> add_publication(to: get_completion_topic(count_agent()))
      // Act
      let actual = get_plan(create_state(root, input: 7, reference: "here"))
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Direct input cannot substitute a registered completion")
    }),
    it("reject a fabricated completion before launching a child", fn() {
      // Arrange
      let root =
        agent(name: "echo")
        |> add_publication(to: get_completion_topic(count_agent()))
        |> add_stage(report_agent(), definition: describe_count())
      // Act
      let actual = get_plan(create_state(root, input: 7, reference: "here"))
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("A later child does not authorize completion")
    }),
    it("keep the typed result for the next child after publication", fn() {
      // Arrange
      let initial =
        create_state(publishing(), input: "draft", reference: "here")
      let assert Ok(staged) = stage_reply(initial, int(5))
      let assert Ok(NeedPublication(request)) = get_plan(staged)
      let proposal = get_request_input(request)
      let message = proposal.build(MessageId(namespace_oid))
      // Act
      let assert Ok(next) =
        apply_reply(staged, create_reply(request, result: Ok(MessageId(nil))))
      let assert Ok(NeedStage(child)) = get_plan(next)
      let actual = #(
        proposal.key,
        message.name,
        message.id,
        message.body,
        get_request_input(child),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        "2",
        "numbers",
        MessageId(namespace_oid),
        "5",
        StageWork(describe_count().version, "3", "describe", int(5)),
      ))
      |> or_fail_with("The delivery receipt cannot replace the typed input")
    }),
    it("withhold the next stage when publication fails", fn() {
      // Arrange
      let initial =
        create_state(publishing(), input: "draft", reference: "here")
      let assert Ok(staged) = stage_reply(initial, int(5))
      let assert Ok(NeedPublication(request)) = get_plan(staged)
      // Act
      let actual =
        apply_reply(staged, create_reply(request, result: Error(failure())))
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Preserve the original publication error")
    }),
    it("refuse a reply for a different publication request", fn() {
      // Arrange
      let initial =
        create_state(publishing(), input: "draft", reference: "here")
      let assert Ok(staged) = stage_reply(initial, int(5))
      let assert Ok(other) = stage_reply(initial, int(6))
      let assert Ok(NeedPublication(request)) = get_plan(staged)
      // Act
      let actual =
        apply_reply(other, create_reply(request, result: Ok(MessageId(nil))))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            InvalidStepReply(WrongBranch),
          )),
        ),
      )
      |> or_fail_with("Execution and ordinal alone cannot authenticate a reply")
    }),
    it(
      "advance a standalone agent through a typed integer intermediate without a runtime",
      fn() {
        // Arrange
        let state = create_state(summary(), input: "draft", reference: "here")
        // Act
        let assert Ok(next) = stage_reply(state, int(5))
        let assert Ok(NeedStage(request)) = get_plan(next)
        let assert Ok(done) = stage_reply(next, string("five"))
        let actual = #(
          get_plan(done),
          get_request_position(request),
          get_request_input(request),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Produced("five")),
          StepPosition("here", 1),
          StageWork(describe_count().version, "2", "describe", int(5)),
        ))
        |> or_fail_with(
          "Expected the stage driver to advance a standalone agent through a typed integer intermediate without a runtime",
        )
      },
    ),
    it(
      "preserve the parent projection when the first stage follows a model reply",
      fn() {
        // Arrange
        let registry = stage_registry(model_then_stage())
        let state = restore(registry)
        // Act
        let assert Ok(next) = read_model(state)
        let assert Ok(NeedStage(request)) = get_plan(next)
        let assert Ok(done) = stage_reply(next, string("five"))
        let actual = #(
          get_request_position(request),
          get_request_input(request),
          get_plan(done),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          StepPosition(uuid_to_string(namespace_dns), 1),
          StageWork(describe_count().version, "1", "describe", int(5)),
          Ok(Produced(StoredOutput(parent().run.pin, encode("five")))),
        ))
        |> or_fail_with(
          "Expected the stage driver to preserve the parent projection when the first stage follows a model reply",
        )
      },
    ),
    it(
      "keep the positional stage key distinct from every named workflow key",
      fn() {
        // Arrange
        let plan = first_stage()
        let input = StoredInput(plan.agent, encode("draft"))
        let call = Begin(plan.step, Stage, input)
        // Act
        let actual = journal_keys(plan, call)
        // Assert
        actual
        |> should
        |> be_equal(#("[[\"1\"]]", "[[\"1\"],null]"))
        |> or_fail_with(
          "Expected the stage driver to keep the positional stage key distinct from every named workflow key",
        )
      },
    ),
    it(
      "stop after committing one stage and losing the next admission acknowledgement",
      fn() {
        // Arrange
        let first = first_stage()
        let child = RunId(namespace_oid)
        let saved = completed_stage(first, child, "5")
        let second = second_stage()
        let events = new_subject()
        let flow =
          stage_flow(
            [
              stage_snapshot(first, Unstarted),
              saved,
              stage_snapshot(second, Unstarted),
            ],
            events,
          )
        let start =
          Begin(first.step, Stage, StoredInput(first.agent, encode("draft")))
        let next = Begin(second.step, Stage, StoredInput(second.agent, "5"))
        let answer = Report(child, Ok(StoredOutput(first.agent, "5")))
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(failure()), [
            Loaded(first),
            Dispatched(parent(), start),
            Committed(parent(), start, answer),
            Loaded(first),
            Loaded(second),
            Dispatched(parent(), next),
          ]),
        )
        |> or_fail_with(
          "Expected the stage driver to stop after committing one stage and losing the next admission acknowledgement",
        )
      },
    ),
    it(
      "resume only the admitted second child under the new owner and original tree budget",
      fn() {
        // Arrange
        let first = first_stage()
        let child = RunId(namespace_oid)
        let saved = completed_stage(first, child, "5")
        let second = second_stage()
        let last = RunId(namespace_url)
        let events = new_subject()
        let original =
          stage_flow(
            [
              saved,
              stage_snapshot(second, Started(last)),
              completed_stage(second, last, encode("five")),
            ],
            events,
          )
        let claim =
          TreeClaim(
            ..original.parent.claim,
            owner: namespace_url,
            generation: 2,
          )
        let current = Parent(..original.parent, claim:)
        let flow = Workflow(..original, parent: current)
        let next =
          Continue(second.step, Stage, StoredInput(second.agent, "5"), last)
        let answer =
          Report(last, Ok(StoredOutput(second.agent, encode("five"))))
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(Produced(StoredOutput(parent().run.pin, encode("five")))), [
            Loaded(first),
            Loaded(second),
            Dispatched(current, next),
            Committed(current, next, answer),
            Loaded(second),
          ]),
        )
        |> or_fail_with(
          "Expected the stage driver to resume only the admitted second child under the new owner and original tree budget",
        )
      },
    ),
    it("read both committed stages without starting either child again", fn() {
      // Arrange
      let first = first_stage()
      let child = RunId(namespace_oid)
      let saved = completed_stage(first, child, "5")
      let second = second_stage()
      let last = RunId(namespace_url)
      let events = new_subject()
      let flow =
        stage_flow(
          [saved, completed_stage(second, last, encode("five"))],
          events,
        )
      // Act
      let actual = observe(sequence(flow), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Produced(StoredOutput(parent().run.pin, encode("five")))), [
          Loaded(first),
          Loaded(second),
        ]),
      )
      |> or_fail_with(
        "Expected the stage driver to read both committed stages without starting either child again",
      )
    }),
    it("refuse a named step grant for the same positional key", fn() {
      // Arrange
      let first = first_stage()
      let child = RunId(namespace_oid)
      let saved = completed_stage(first, child, "5")
      let access =
        Authorized(WorkflowInvocation(
          first.step.workflow.agent,
          first.step.workflow.version,
          "1",
        ))
      let flow = stage_flow([Snapshot(..saved, access:)], new_subject())
      // Act
      let actual = sequence(flow)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("1", access))))
      |> or_fail_with(
        "Expected the stage driver to refuse a named step grant for the same positional key",
      )
    }),
    it("refuse the correct body from a differently pinned child", fn() {
      // Arrange
      let result = StoredOutput(second_stage().agent, "5")
      let flow =
        stage_flow(
          [
            stage_snapshot(
              first_stage(),
              Recorded(RunId(namespace_oid), Available(Ok(result))),
            ),
          ],
          new_subject(),
        )
      // Act
      let actual = sequence(flow)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("1"))))
      |> or_fail_with(
        "Expected the stage driver to refuse the correct body from a differently pinned child",
      )
    }),
    it(
      "prevent an invalid intermediate value from reaching the next child",
      fn() {
        // Arrange
        let events = new_subject()
        let flow =
          stage_flow(
            [completed_stage(first_stage(), RunId(namespace_oid), "")],
            events,
          )
        // Act
        let actual = observe(sequence(flow), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Error(
              agent_error_to_dream_error(AgentError(
                None,
                None,
                StoredOutputInvalid(UnexpectedEndOfInput),
              )),
            ),
            [Loaded(first_stage())],
          ),
        )
        |> or_fail_with(
          "Expected the stage driver to prevent an invalid intermediate value from reaching the next child",
        )
      },
    ),
    it(
      "reject a state restored for a different execution before reading the journal",
      fn() {
        // Arrange
        let flow = stage_flow([], new_subject())
        let state = restore(flow.registry)
        let other = Run(..flow.parent.run, id: RunId(max))
        let changed =
          Workflow(..flow, parent: Parent(..flow.parent, run: other))
        // Act
        let actual = advance_stage(state, changed)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            agent_error_to_dream_error(AgentError(
              Some(other.id),
              None,
              WorkflowFailed(WorkflowChanged("1")),
            )),
          ),
        )
        |> or_fail_with(
          "Expected the stage driver to reject a state restored for a different execution before reading the journal",
        )
      },
    ),
    it(
      "reject a different registered parent definition with the same pin",
      fn() {
        // Arrange
        let flow = stage_flow([], new_subject())
        let state = restore(flow.registry)
        let changed =
          Workflow(..flow, registry: stage_registry(model_then_stage()))
        // Act
        let actual = advance_stage(state, changed)
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with(
          "Expected the stage driver to reject a different registered parent definition with the same pin",
        )
      },
    ),
    it("withhold managed dispatch from an unregistered local stage", fn() {
      // Arrange
      let state = create_state(summary(), input: "draft", reference: "here")
      let flow = stage_flow([], new_subject())
      // Act
      let actual = advance_stage(state, flow)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            InvalidStepReply(WrongStep),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the stage driver to withhold managed dispatch from an unregistered local stage",
      )
    }),
    it("require every child registration before starting a sequence", fn() {
      // Arrange
      let config = stage_config(summary())
      // Act
      let actual = validate_config(config)
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with(
        "Expected the stage driver to require every child registration before starting a sequence",
      )
    }),
    it(
      "reject a same-version child registration with a changed input codec",
      fn() {
        // Arrange
        let other =
          Definition(
            ..describe_count(),
            input: Codec(fn(value) { int(value + 1) }, decode.int),
          )
        let config =
          stage_config(summary())
          |> add_agent(report_agent(), definition: other)
        // Act
        let actual = validate_config(config)
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with(
          "Expected the stage driver to reject a same-version child registration with a changed input codec",
        )
      },
    ),
    it("preserve a refusal at the parent input before the first stage", fn() {
      // Arrange
      let definition =
        summary()
        |> add_guardrail(
          input_guardrail(name: "entry", check: fn(_) { Trip("private") }),
        )
      let state = create_state(definition, input: "draft", reference: "here")
      // Act
      let actual = get_plan(state)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("summary"),
            GuardrailRejected("entry", "private"),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the stage driver to preserve a refusal at the parent input before the first stage",
      )
    }),
    it("recheck the parent output guardrail on committed child results", fn() {
      // Arrange
      let first = first_stage()
      let child = RunId(namespace_oid)
      let saved = completed_stage(first, child, "5")
      let second = second_stage()
      let last = RunId(namespace_url)
      let original =
        stage_flow(
          [saved, completed_stage(second, last, encode("five"))],
          new_subject(),
        )
      let root =
        summary()
        |> add_guardrail(
          output_guardrail(name: "release", check: fn(_) { Trip("private") }),
        )
      let flow = Workflow(..original, registry: stage_registry(root))
      // Act
      let actual = sequence(flow)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("summary"),
            GuardrailRejected("release", "private"),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the stage driver to recheck the parent output guardrail on committed child results",
      )
    }),
    it(
      "refuse a model adapter that would silently replace existing child stages",
      fn() {
        // Arrange
        let changed =
          summary() |> model(Model("example", "local", ModelOptions([])))
        let state = create_state(changed, input: "draft", reference: "here")
        // Act
        let actual = get_plan(state)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            agent_error_to_dream_error(AgentError(
              None,
              Some("summary"),
              ConfigInvalid(MissingExecution),
            )),
          ),
        )
        |> or_fail_with(
          "Expected the stage driver to refuse a model adapter that would silently replace existing child stages",
        )
      },
    ),
    it(
      "require a model when a typed description precedes a child assignment",
      fn() {
        // Arrange
        let changed =
          agent(name: "draft")
          |> input(int_to_string)
          |> add_stage(binding(), definition: definition())
        let state = create_state(changed, input: 1, reference: "here")
        // Act
        let actual = get_plan(state)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            agent_error_to_dream_error(AgentError(
              None,
              Some("draft"),
              ConfigInvalid(MissingExecution),
            )),
          ),
        )
        |> or_fail_with(
          "Expected the stage driver to require a model when a typed description precedes a child assignment",
        )
      },
    ),

    it("separate the group and sequential keys without joining strings", fn() {
      // Arrange
      let plan = single()
      let call =
        Begin(plan.step, Single, StoredInput(plan.agent, encode("draft")))

      // Act
      let actual = journal_keys(plan, call)

      // Assert
      actual
      |> should
      |> be_equal(#("[\"review\"]", "[\"review\",null]"))
      |> or_fail_with(
        "Expected the operation to separate the group and sequential keys without joining strings",
      )
    }),
    it(
      "keep a stable position key across takeover with delimiter characters in the name",
      fn() {
        // Arrange
        let plan = Plan(..group(["same", "same"]), step: step("phase,1]"))
        let call =
          Continue(
            plan.step,
            Parallel(1),
            StoredInput(plan.agent, encode("same")),
            RunId(max),
          )

        // Act
        let actual = journal_keys(plan, call)

        // Assert
        actual
        |> should
        |> be_equal(#("[\"phase,1]\"]", "[\"phase,1]\",1]"))
        |> or_fail_with(
          "Expected the operation to keep a stable position key across takeover with delimiter characters in the name",
        )
      },
    ),
    it("commit a named sequential result before returning it", fn() {
      // Arrange
      let events = new_subject()
      let child = RunId(namespace_oid)
      let plan = single()
      let call =
        Begin(plan.step, Single, StoredInput(child_pin(), encode("draft")))
      let flow =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [answer(child, "answer")]),
          events,
        )

      // Act
      let actual = observe(review(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok("answer"), [
          Loaded(plan),
          Ran(call),
          Saved(call, report(child, "answer")),
          Loaded(plan),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to commit a named sequential result before returning it",
      )
    }),
    it(
      "recover a completed result under a different server claim without another call",
      fn() {
        // Arrange
        let before =
          replay(snapshot(single(), [answer(RunId(namespace_oid), "done")]))
        let owner =
          TreeClaim(..before.parent.claim, owner: namespace_url, generation: 2)
        let flow =
          Workflow(..before, parent: Parent(..before.parent, claim: owner))

        // Act
        let actual = review(flow)

        // Assert
        actual
        |> should
        |> be_equal(Ok("done"))
        |> or_fail_with(
          "Expected the operation to recover a completed result under a different server claim without another call",
        )
      },
    ),
    it(
      "commit overlapping equal inputs independently and return the original order",
      fn() {
        // Arrange
        let plan = group(["same", "same"])
        let input = StoredInput(child_pin(), encode("same"))
        let left = Begin(plan.step, Parallel(0), input)
        let right = Begin(plan.step, Parallel(1), input)

        // Act
        let actual = run_pair()

        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(["first", "last"]), [
            Loaded(plan),
            Saved(right, report(RunId(namespace_oid), "last")),
            Saved(left, report(RunId(nil), "first")),
            Loaded(plan),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to commit overlapping equal inputs independently and return the original order",
        )
      },
    ),
    it("resume only the pending child after its sibling commits", fn() {
      // Arrange
      let events = new_subject()
      let first = answer(RunId(nil), "done")
      let child = RunId(namespace_oid)
      let before = history([first, Started(child)])
      let after = history([first, answer(child, "answer")])
      let flow = script(before, after, events)
      let plan = before.plan
      let call =
        Continue(
          plan.step,
          Parallel(1),
          StoredInput(child_pin(), encode("same")),
          child,
        )

      // Act
      let actual = observe(research(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(["done", "answer"]), [
          Loaded(plan),
          Ran(call),
          Saved(call, report(child, "answer")),
          Loaded(plan),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to resume only the pending child after its sibling commits",
      )
    }),
    it(
      "preserve an exact child error and its completed sibling when rebuilding",
      fn() {
        // Arrange
        let prior = answer(RunId(nil), "safe")
        let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
        let flow = replay(history([failed, prior]))

        // Act
        let actual = research(flow)

        // Assert
        actual
        |> should
        |> be_equal(Error(failure()))
        |> or_fail_with(
          "Expected the operation to preserve an exact child error and its completed sibling when rebuilding",
        )
      },
    ),
    it("recover mixed assigned outcomes without scheduling either agent", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let flow = team(replay(checks([answer(RunId(nil), "first"), failed])))
      // Act
      let actual = check_reports(flow, checks_list(), "draft")
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          BranchReport(RunId(nil), Ok("first")),
          BranchReport(RunId(namespace_oid), Error(failure())),
        ]),
      )
      |> or_fail_with("Keep the original order, child identities and failures")
    }),
    it(
      "resume the unfinished assignment despite a recorded sibling failure",
      fn() {
        // Arrange
        let failed = Recorded(RunId(nil), Available(Error(failure())))
        let second = RunId(namespace_oid)
        let events = new_subject()
        let before = checks([failed, Started(second)])
        let result = Ok(StoredOutput(check_pin(), encode("second")))
        let after = checks([failed, Recorded(second, Available(result))])
        let reply = Report(second, result)
        let flow = team(script(before, after, events))
        let call =
          Continue(
            step("checks"),
            Assigned(1, check_pin()),
            StoredInput(check_pin(), encode("draft")),
            second,
          )
        let runner =
          Runner(..flow.runner, run: fn(_, invocation) {
            send(events, Ran(invocation))
            Ok(reply)
          })
        // Act
        let actual =
          observe(
            check_reports(Workflow(..flow, runner:), checks_list(), "draft"),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok([
              BranchReport(RunId(nil), Error(failure())),
              BranchReport(second, Ok("second")),
            ]),
            [
              Loaded(before.plan),
              Ran(call),
              Saved(call, reply),
              Loaded(after.plan),
            ],
          ),
        )
        |> or_fail_with("Resume the original child only")
      },
    ),
    it(
      "reject a substituted report before scheduling a different assignment",
      fn() {
        // Arrange
        let flow =
          team(replay(checks([Unstarted, answer(RunId(nil), "wrong")])))
        // Act
        let actual = check_reports(flow, checks_list(), "draft")
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with("Require a report from the pinned agent")
      },
    ),
    it(
      "reject a removed assigned result even when another report is available",
      fn() {
        // Arrange
        let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
        let flow = team(replay(checks([Recorded(RunId(nil), Removed), failed])))
        // Act
        let actual = check_reports(flow, checks_list(), "draft")
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowResultMissing("checks"))))
        |> or_fail_with("Never silently treat missing evidence as a failure")
      },
    ),
    it("refuse to reorder agents when collecting their reports", fn() {
      // Arrange
      let flow = team(replay(checks([Unstarted, Unstarted])))
      // Act
      let actual = check_reports(flow, reverse(checks_list()), "draft")
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("checks"))))
      |> or_fail_with("Preserve the original assignment plan")
    }),
    it("reject a zero minimum before opening the workflow journal", fn() {
      // Arrange
      let flow = Workflow(..team(ready()), load: fn(_, _) { panic })
      // Act
      let actual =
        partial_agents(
          flow,
          checks_list(),
          "draft",
          AtLeast(0),
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid success requirement",
          AgentError(None, None, ConfigInvalid(InvalidSuccessCount(0, 2))),
        )),
      )
      |> or_fail_with("Validate the requirement before any work")
    }),
    it("reject a negative minimum before opening the workflow journal", fn() {
      // Arrange
      let flow = Workflow(..team(ready()), load: fn(_, _) { panic })
      // Act
      let actual =
        partial_agents(
          flow,
          checks_list(),
          "draft",
          AtLeast(-1),
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid success requirement",
          AgentError(None, None, ConfigInvalid(InvalidSuccessCount(-1, 2))),
        )),
      )
      |> or_fail_with("Validate the requirement before any work")
    }),
    it(
      "reject an unreachable minimum before opening the workflow journal",
      fn() {
        // Arrange
        let flow = Workflow(..team(ready()), load: fn(_, _) { panic })
        // Act
        let actual =
          partial_agents(
            flow,
            checks_list(),
            "draft",
            AtLeast(3),
            unexpected_stop,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid success requirement",
            AgentError(None, None, ConfigInvalid(InvalidSuccessCount(3, 2))),
          )),
        )
        |> or_fail_with("Validate the requirement before any work")
      },
    ),
    it("preserve source order when the second mapped item finishes first", fn() {
      // Arrange
      let inputs = ["north", "south"]
      let plan = mapped_plan(inputs)
      let first =
        Begin(
          plan.step,
          Assigned(0, child_pin()),
          StoredInput(child_pin(), encode("north")),
        )
      let last =
        Begin(
          plan.step,
          Assigned(1, child_pin()),
          StoredInput(child_pin(), encode("south")),
        )
      let events = new_subject()
      let start = snapshot(plan, [Unstarted, Unstarted])
      let finish =
        snapshot(plan, [answer(RunId(nil), "N"), answer(RunId(max), "S")])
      let base = script(start, finish, events)
      let runner = Runner(..base.runner, run: run_mapped_item)
      let flow =
        Workflow(
          ..base,
          registry: mapped_registry(),
          runner:,
          schedule: fn(jobs, run) { drive(reverse(jobs), run) },
        )
      // Act
      let assert Ok(done) =
        advance_checks(
          mapped_state(inputs, flow.registry),
          flow,
          unexpected_stop,
        )
      let actual = observe(get_plan(done), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Produced(StoredOutput(parent().run.pin, "[\"N\",\"S\"]"))), [
          Loaded(plan),
          Saved(last, report(RunId(max), "S")),
          Saved(first, report(RunId(nil), "N")),
          Loaded(plan),
        ]),
      )
      |> or_fail_with("Each result belongs to the original input index")
    }),
    it(
      "continue only the admitted item after a restart with repeated values",
      fn() {
        // Arrange
        let inputs = ["same", "same", "same"]
        let child = RunId(namespace_oid)
        let plan = mapped_plan(inputs)
        let first = answer(RunId(nil), "first")
        let last = answer(RunId(max), "last")
        let events = new_subject()
        let flow =
          Workflow(
            ..script(
              snapshot(plan, [first, Started(child), last]),
              snapshot(plan, [first, answer(child, "answer"), last]),
              events,
            ),
            registry: mapped_registry(),
          )
        let call =
          Continue(
            plan.step,
            Assigned(1, child_pin()),
            StoredInput(child_pin(), encode("same")),
            child,
          )
        // Act
        let assert Ok(done) =
          advance_checks(
            mapped_state(inputs, flow.registry),
            flow,
            unexpected_stop,
          )
        let actual = observe(get_plan(done), events)
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(
              Produced(StoredOutput(
                parent().run.pin,
                "[\"first\",\"answer\",\"last\"]",
              )),
            ),
            [
              Loaded(plan),
              Ran(call),
              Saved(call, report(child, "answer")),
              Loaded(plan),
            ],
          ),
        )
        |> or_fail_with(
          "Repeated values must retain their individual admissions",
        )
      },
    ),
    it("return an empty mapped list without scheduling a child", fn() {
      // Arrange
      let flow =
        Workflow(
          ..replay(snapshot(mapped_plan([]), [])),
          registry: mapped_registry(),
          schedule: fn(_, _) { panic as "No work expected" },
        )
      // Act
      let assert Ok(done) =
        advance_checks(mapped_state([], flow.registry), flow, unexpected_stop)
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(StoredOutput(parent().run.pin, "[]"))))
      |> or_fail_with("An empty list must stay empty")
    }),
    it("reject replay when the list changes order", fn() {
      // Arrange
      let plan = mapped_plan(["left", "right"])
      let flow =
        Workflow(
          ..replay(snapshot(plan, [answer(RunId(nil), "first"), Unstarted])),
          registry: mapped_registry(),
        )
      let state = mapped_state(["right", "left"], flow.registry)
      // Act
      let actual = advance_checks(state, flow, unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("1"))))
      |> or_fail_with("An old result cannot answer a reordered input")
    }),
    it("pass the mapped readings to one report writer in input order", fn() {
      // Arrange
      let writer =
        agent(name: "report")
        |> model(Model("example", "local", ModelOptions([])))
        |> input(fn(values) { to_string(array(values, int)) })
        |> create_binding(reference: create_agent_ref(max))
      let codec =
        Definition(
          DefinitionVersion("report-v1"),
          Codec(array(_, int), decode_list(decode_int)),
          definition().output,
        )
      let root = summarize(count_agent(), measure(), writer, codec)
      let state = create_state(root, input: ["a", "four"], reference: "local")
      let reply = fn(index, value) {
        BranchAnswer(
          index,
          create_agent_ref(namespace_oid),
          measure().version,
          Ok(int(value)),
        )
      }
      // Act
      let assert Ok(after) = submit_checks(state, [reply(0, 1), reply(1, 4)])
      let assert Ok(NeedStage(request)) = get_plan(after)
      let work = get_request_input(request)
      let actual = #(work.key, to_string(work.input))
      // Assert
      actual
      |> should
      |> be_equal(#("2", "[1,4]"))
      |> or_fail_with("Expected one ordered list for the report writer")
    }),
    it("decode one result per input with the worker output type", fn() {
      // Arrange
      let state =
        create_state(
          check_items(count_agent(), measure()),
          input: ["a", "four"],
          reference: "local",
        )
      let reply = fn(index, value) {
        BranchAnswer(
          index,
          create_agent_ref(namespace_oid),
          measure().version,
          Ok(int(value)),
        )
      }
      // Act
      let assert Ok(done) = submit_checks(state, [reply(0, 1), reply(1, 4)])
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced([1, 4])))
      |> or_fail_with("A worker can produce a different type from its input")
    }),
    it("refuse swapped reply positions from the same worker", fn() {
      // Arrange
      let state =
        create_state(
          check_items(binding(), definition()),
          input: ["a", "b"],
          reference: "local",
        )
      let second =
        BranchAnswer(1, child_pin().agent, child_pin().version, Ok(string("B")))
      // Act
      let actual = submit_checks(state, [second, first_answer(Ok(string("A")))])
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with("Match the position even when agent and version match")
    }),
    it(
      "retain the original failure instead of shortening the mapped output",
      fn() {
        // Arrange
        let state =
          create_state(
            check_items(binding(), definition()),
            input: ["a"],
            reference: "local",
          )
        // Act
        let actual = submit_checks(state, [first_answer(Error(failure()))])
        // Assert
        actual
        |> should
        |> be_equal(Error(failure()))
        |> or_fail_with("A missing item changes every following position")
      },
    ),
    it(
      "count typed choices independently of their reasons and input positions",
      fn() {
        // Arrange
        let votes = [
          vote_answer(2, Billing),
          vote_answer(1, Returns),
          vote_answer(0, Billing),
        ]
        // Act
        let actual = local_vote(panel([]), votes)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Produced(Billing)))
        |> or_fail_with(
          "The same choice with two different reasons has two votes",
        )
      },
    ),
    it("use the named tie choice for equal highest counts", fn() {
      // Arrange
      let root = elect(Voters(member(), [member()]), [], Unknown)
      // Act
      let actual =
        local_vote(root, [vote_answer(0, Billing), vote_answer(1, Returns)])
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(Unknown)))
      |> or_fail_with("The tie must be explicit")
    }),
    it("accept a single voter panel", fn() {
      // Arrange
      let root = elect(Voters(member(), []), [], Unknown)
      // Act
      let actual = local_vote(root, [vote_answer(0, Returns)])
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(Returns)))
      |> or_fail_with("One voter can settle a panel")
    }),
    it("settle immediately on a lone veto from the final slot", fn() {
      // Arrange
      let root = panel([Returns])
      // Act
      let actual = local_vote(root, [vote_answer(2, Returns)])
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(Returns)))
      |> or_fail_with("Earlier slots need not have voted")
    }),
    it("refuse a partial tally without a veto", fn() {
      // Arrange
      let root = panel([Returns])
      // Act
      let actual = local_vote(root, [vote_answer(1, Billing)])
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with("An unfinished vote has no winner")
    }),
    it("refuse a repeated voter position even with a different answer", fn() {
      // Arrange
      let votes = [vote_answer(1, Returns), vote_answer(1, Billing)]
      // Act
      let actual = local_vote(panel([Returns]), votes)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with("One vote per admitted position")
    }),
    it("reconstruct the earliest veto after a competing veto arrived", fn() {
      // Arrange
      let earlier = RunId(max)
      let later = RunId(nil)
      let flow =
        election([Billing, Returns], [
          cast(later, Billing),
          Unstarted,
          cast(earlier, Returns),
        ])
      // Act
      let actual = count_saved(flow, [earlier, later])
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Produced(StoredOutput(parent().run.pin, encode("returns")))),
      )
      |> or_fail_with("Commit order wins over panel or veto list order")
    }),
    it("recount a fully committed panel exactly once after takeover", fn() {
      // Arrange
      let ids = [RunId(nil), RunId(max), RunId(namespace_oid)]
      let flow =
        election([], [
          cast(RunId(nil), Billing),
          cast(RunId(max), Returns),
          cast(RunId(namespace_oid), Billing),
        ])
      // Act
      let actual = count_saved(flow, ids)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Produced(StoredOutput(parent().run.pin, encode("billing")))),
      )
      |> or_fail_with("A finished child must never be dispatched again")
    }),
    it("refuse a repeated child in the committed voter order", fn() {
      // Arrange
      let id = RunId(nil)
      let flow = election([Billing], [cast(id, Billing), Unstarted, Unstarted])
      // Act
      let actual = count_saved(flow, [id, id])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("1"))))
      |> or_fail_with("Repeated IDs cannot inflate a tally")
    }),
    it("reject an order which omits a committed child", fn() {
      // Arrange
      let flow =
        election([Billing], [cast(RunId(nil), Billing), Unstarted, Unstarted])
      // Act
      let actual = count_saved(flow, [])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("1"))))
      |> or_fail_with("Missing evidence cannot become a different result")
    }),
    it("observe an undecided panel without dispatching", fn() {
      // Arrange
      let flow = election([], [Unstarted, Started(RunId(nil)), Unstarted])
      // Act
      let actual =
        inspect_vote(restore(flow.registry), flow, fn(_, _) { Ok([]) })
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("An in-transaction observation must not call a child")
    }),
    it(
      "observe the veto at ballot commit without waiting for active siblings",
      fn() {
        // Arrange
        let id = RunId(max)
        let flow =
          election([Billing], [
            Unstarted,
            Started(RunId(nil)),
            cast(id, Billing),
          ])
        // Act
        let assert Ok(Some(done)) =
          inspect_vote(restore(flow.registry), flow, fn(_, _) { Ok([id]) })
        let actual = get_plan(done)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Produced(StoredOutput(parent().run.pin, encode("billing")))),
        )
        |> or_fail_with("The save transaction can settle the decision")
      },
    ),
    it("run only the final admitted voter after two saved choices", fn() {
      // Arrange
      let first = RunId(nil)
      let second = RunId(max)
      let child = RunId(namespace_oid)
      let plan = election_plan()
      let left = cast(first, Billing)
      let right = cast(second, Returns)
      let before = snapshot(plan, [left, right, Started(child)])
      let after = snapshot(plan, [left, right, cast(child, Billing)])
      let events = new_subject()
      let report =
        Report(
          child,
          Ok(StoredOutput(
            child_pin(),
            to_string(write_ballot(Ballot(Billing, "because"))),
          )),
        )
      let base = with_report(script(before, after, events), report)
      let flow = Workflow(..base, registry: vote_registry([]))
      let order = new_subject()
      send(order, [second, first])
      send(order, [second, first, child])
      let call =
        Continue(
          plan.step,
          Assigned(2, child_pin()),
          StoredInput(child_pin(), encode("draft")),
          child,
        )
      // Act
      let assert Ok(done) =
        advance_vote(restore(flow.registry), flow, fn(_, _) {
          Ok(receive_forever(order))
        })
      let actual = observe(get_plan(done), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Produced(StoredOutput(parent().run.pin, encode("billing")))), [
          Loaded(plan),
          Saved(call, report),
          Loaded(plan),
        ]),
      )
      |> or_fail_with(
        "Recount the saved votes once and continue only the remaining child",
      )
    }),
    it("reject a rewritten prefix of the committed vote order", fn() {
      // Arrange
      let first = RunId(nil)
      let second = RunId(max)
      let flow = waiting_for_voter(first, second)
      let order = new_subject()
      send(order, [first, second])
      send(order, [second, first])
      // Act
      let actual =
        advance_vote(restore(flow.registry), flow, fn(_, _) {
          Ok(receive_forever(order))
        })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("1"))))
      |> or_fail_with("A later read cannot replace the earlier commit order")
    }),
    it("keep the vote pending while a required voter is still working", fn() {
      // Arrange
      let first = RunId(nil)
      let second = RunId(max)
      let flow = waiting_for_voter(first, second)
      // Act
      let actual = count_saved(flow, [first, second])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowIncomplete("1"))))
      |> or_fail_with("An unfinished ballot cannot be treated as a tie")
    }),
    it("reject positional execution for a commit-ordered vote", fn() {
      // Arrange
      let flow = election([], [Unstarted, Unstarted, Unstarted])
      // Act
      let actual = advance_checks(restore(flow.registry), flow, unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(WrongStep)),
        )),
      )
      |> or_fail_with("A positional group cannot infer a veto order")
    }),
    it("reject the vote driver for a nonvoting group", fn() {
      // Arrange
      let flow = parallel_flow(AllRequired, [Unstarted, Unstarted])
      // Act
      let actual = count_saved(flow, [])
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(WrongStep)),
        )),
      )
      |> or_fail_with("Voting requires a voting stage")
    }),
    it("do not ask for private commit order when access was revoked", fn() {
      // Arrange
      let plan = election_plan()
      let denied =
        Snapshot(plan, AccessDenied, [Unstarted, Unstarted, Unstarted])
      let flow = Workflow(..replay(denied), registry: vote_registry([]))
      // Act
      let actual =
        advance_vote(restore(flow.registry), flow, fn(_, _) {
          panic as "Unauthorized order read"
        })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("1", AccessDenied))))
      |> or_fail_with("Current authority gates every vote observation")
    }),
    it("encode a shared input with both declared codecs", fn() {
      // Arrange
      let state = local_checks(AllRequired)
      let assert Ok(NeedParallel(request)) = get_plan(state)
      // Act
      let actual = inspect_checks(get_request_input(request))
      // Assert
      actual
      |> should
      |> be_equal(
        #("1", AllRequired, [
          StoredInput(child_pin(), encode("draft")),
          StoredInput(check_pin(), to_string(envelope("draft"))),
        ]),
      )
      |> or_fail_with("Both definitions must encode the original typed input")
    }),
    it("read the second slot after a failed first check", fn() {
      // Arrange
      let state = local_checks(PartialSuccess(AtLeast(1)))
      let answers = [
        first_answer(Error(failure())),
        last_answer(Ok(envelope("passed"))),
      ]
      // Act
      let assert Ok(done) = submit_checks(state, answers)
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(["passed"])))
      |> or_fail_with("The second slot needs its own decoder")
    }),
    it("retain the order of all successful checks", fn() {
      // Arrange
      let state = local_checks(AllRequired)
      // Act
      let assert Ok(done) =
        submit_checks(state, [
          first_answer(Ok(string("one"))),
          last_answer(Ok(envelope("two"))),
        ])
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(["one", "two"])))
      |> or_fail_with("Read in declaration order")
    }),
    it("accept no successful results only for best effort", fn() {
      // Arrange
      let state = local_checks(PartialSuccess(BestEffort))
      let answers = [
        first_answer(Error(failure())),
        last_answer(Error(failure())),
      ]
      // Act
      let assert Ok(done) = submit_checks(state, answers)
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced([])))
      |> or_fail_with("Best effort can return an empty list")
    }),
    it("fail required and impossible minimum joins", fn() {
      // Arrange
      let answers = [
        first_answer(Error(failure())),
        last_answer(Ok(envelope("ok"))),
      ]
      // Act
      let actual = #(
        submit_checks(local_checks(AllRequired), answers),
        submit_checks(local_checks(PartialSuccess(AtLeast(2))), answers),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure()), Error(failure())))
      |> or_fail_with("Preserve the first failure")
    }),
    it("refuse missing and reordered replies even for best effort", fn() {
      // Arrange
      let state = local_checks(PartialSuccess(BestEffort))
      let first = first_answer(Ok(string("ok")))
      let last = last_answer(Ok(envelope("ok")))
      // Act
      let actual = #(
        result.is_error(submit_checks(state, [first])),
        result.is_error(submit_checks(state, [last, first])),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("An omitted branch is not a failed branch")
    }),
    it("check group membership before opening managed work", fn() {
      // Arrange
      let root = parallel_root(AllRequired)
      let missing =
        create_config()
        |> add_provider(adapter())
        |> add_agent(binding(), definition: definition())
        |> add_agent(
          create_binding(root, reference: parent().run.pin.agent),
          definition: group_codec(),
        )
      // Act
      let actual = #(
        result.is_error(validate_config(missing)),
        result.is_error(parallel_checks(
          checks_list(),
          PartialSuccess(AtLeast(3)),
        )),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("Missing definitions and impossible counts cannot start")
    }),
    it("preserve a vacuous all-required group without inventing a child", fn() {
      // Arrange
      let assert Ok(root) = parallel_checks([], AllRequired)
      let state = create_state(root, input: "draft", reference: "local")
      // Act
      let assert Ok(done) = submit_checks(state, [])
      let actual = #(draw_agent(root), get_plan(done))
      // Assert
      actual
      |> should
      |> be_equal(#("flowchart TD\n  n0[\"checks\"]", Ok(Produced([]))))
      |> or_fail_with("An empty stage has no targets")
    }),
    it("join branches before starting a following typed child", fn() {
      // Arrange
      let next =
        agent(name: "finish")
        |> model(Model("example", "local", ModelOptions([])))
        |> input(fn(values) { join(values, ",") })
        |> create_binding(reference: create_agent_ref(max))
      let codec =
        Definition(
          DefinitionVersion("list"),
          group_codec().output,
          definition().output,
        )
      let root =
        parallel_root(AllRequired) |> add_stage(next, definition: codec)
      let state = create_state(root, input: "draft", reference: "local")
      // Act
      let assert Ok(after) =
        submit_checks(state, [
          first_answer(Ok(string("one"))),
          last_answer(Ok(envelope("two"))),
        ])
      let assert Ok(NeedStage(request)) = get_plan(after)
      let work = get_request_input(request)
      let actual = #(work.key, to_string(work.input), draw_agent(root))
      // Assert
      actual
      |> should
      |> be_equal(#(
        "2",
        "[\"one\",\"two\"]",
        "flowchart TD\n  n0[\"checks\"]\n  n1[\"researcher\"]\n  n0 --> n1\n  n2[\"quality\"]\n  n0 --> n2\n  n3[\"finish\"]\n  n1 --> n3\n  n2 --> n3",
      ))
      |> or_fail_with("Render both branches and join them in input order")
    }),
    it("reject a list as a classifier without finite choices", fn() {
      // Arrange
      let classifier =
        create_binding(
          parallel_root(AllRequired),
          reference: create_agent_ref(max),
        )
      // Act
      let actual =
        config.add_route(
          agent(name: "router"),
          using: classifier,
          definition: group_codec(),
          to: fn(_) { Branch(binding(), definition()) },
        )
        |> result.is_error
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("A list is not a finite enum")
    }),
    it("restore the original typed list without repeating completed work", fn() {
      // Arrange
      let rule = PartialSuccess(AtLeast(1))
      let flow =
        parallel_flow(rule, [
          Recorded(RunId(nil), Available(Error(failure()))),
          second_success(),
        ])
      let state = restore(flow.registry)
      // Act
      let assert Ok(done) = advance_checks(state, flow, unexpected_stop)
      let actual = get_plan(done)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(StoredOutput(parent().run.pin, "[\"second\"]"))))
      |> or_fail_with("Managed recovery uses the surviving slot")
    }),
    it("fence live sibling admission in the failure transaction", fn() {
      // Arrange
      let failed = RunId(nil)
      let sibling = RunId(max)
      let flow =
        parallel_flow(AllRequired, [
          Recorded(failed, Available(Error(failure()))),
          Started(sibling),
        ])
      let state = restore(flow.registry)
      let events = new_subject()
      // Act
      let actual =
        observe(
          close_checks(state, flow, fn(owner, change) {
            send(events, Stopped(owner, change))
            Ok(Nil)
          }),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Nil), [
          Stopped(
            parent(),
            GroupStop(parallel_plan(AllRequired), [failed], [sibling]),
          ),
        ]),
      )
      |> or_fail_with("No branch may be scheduled while closing admission")
    }),
    it("propagate committed failure after stopping a required group", fn() {
      // Arrange
      let flow =
        parallel_flow(AllRequired, [
          Recorded(RunId(nil), Available(Error(failure()))),
          second_success(),
        ])
      // Act
      let actual =
        advance_checks(restore(flow.registry), flow, fn(_, _) { Ok(Nil) })
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Return the journaled failure")
    }),
    it("withhold malformed and removed branch results in a partial stage", fn() {
      // Arrange
      let rule = PartialSuccess(BestEffort)
      let flow =
        parallel_flow(rule, [
          answer(RunId(nil), "first"),
          Recorded(RunId(max), Removed),
        ])
      let state = restore(flow.registry)
      let bad =
        parallel_flow(rule, [
          answer(RunId(nil), "first"),
          answer(RunId(max), "substituted"),
        ])
      // Act
      let actual = #(
        result.is_error(advance_checks(state, flow, unexpected_stop)),
        result.is_error(advance_checks(state, bad, unexpected_stop)),
        result.is_error(advance_checks(
          local_checks(rule),
          flow,
          unexpected_stop,
        )),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(True, True, True))
      |> or_fail_with(
        "Best effort must not turn corrupt evidence into a branch failure",
      )
    }),
    it("resume only the unfinished slot after reaching a minimum", fn() {
      // Arrange
      let rule = PartialSuccess(AtLeast(1))
      let saved = second_success()
      let plan = parallel_plan(rule)
      let child = RunId(namespace_oid)
      let other =
        Recorded(
          RunId(max),
          Available(
            Ok(StoredOutput(check_pin(), to_string(envelope("second")))),
          ),
        )
      let before = snapshot(plan, [Started(child), other])
      let after = snapshot(plan, [answer(child, "answer"), other])
      let events = new_subject()
      let flow =
        Workflow(
          ..script(before, after, events),
          registry: parallel_flow(rule, [Unstarted, saved]).registry,
        )
      let position = Partial(0, child_pin(), AtLeast(1))
      let call =
        Continue(
          plan.step,
          position,
          StoredInput(child_pin(), encode("draft")),
          child,
        )
      // Act
      let assert Ok(done) =
        advance_checks(restore(flow.registry), flow, unexpected_stop)
      let actual = observe(get_plan(done), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(
            Produced(StoredOutput(parent().run.pin, "[\"answer\",\"second\"]")),
          ),
          [
            Loaded(plan),
            Ran(call),
            Saved(call, report(child, "answer")),
            Loaded(plan),
          ],
        ),
      )
      |> or_fail_with(
        "A finished check cannot run again and a reachable sibling still finishes",
      )
    }),
    it(
      "refuse changed authority and a substituted success rule on replay",
      fn() {
        // Arrange
        let moves = [answer(RunId(nil), "first"), second_success()]
        let flow = parallel_flow(AllRequired, moves)
        let state = restore(flow.registry)
        let changed = snapshot(parallel_plan(PartialSuccess(BestEffort)), moves)
        let lost =
          Snapshot(
            ..snapshot(parallel_plan(AllRequired), moves),
            access: AccessDenied,
          )
        // Act
        let actual = #(
          advance_checks(
            state,
            Workflow(..flow, load: fn(_, _) { Ok(changed) }),
            unexpected_stop,
          ),
          advance_checks(
            state,
            Workflow(..flow, load: fn(_, _) { Ok(lost) }),
            unexpected_stop,
          ),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(problem(WorkflowChanged("1"))),
          Error(problem(WorkflowUnavailable("1", AccessDenied))),
        ))
        |> or_fail_with("Recheck both the plan and access before any recovery")
      },
    ),
    it("apply the parent guardrail to the joined reply", fn() {
      // Arrange
      let root =
        parallel_root(AllRequired)
        |> add_guardrail(
          output_guardrail(name: "release", check: fn(_) { Trip("private") }),
        )
      let state = create_state(root, input: "draft", reference: "local")
      // Act
      let actual =
        submit_checks(state, [
          first_answer(Ok(string("one"))),
          last_answer(Ok(envelope("two"))),
        ])
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            Some("checks"),
            GuardrailRejected("release", "private"),
          )),
        ),
      )
      |> or_fail_with("Do not expose a rejected list")
    }),
    it("reject malformed successful output even when the minimum is met", fn() {
      // Arrange
      let state = local_checks(PartialSuccess(AtLeast(1)))
      // Act
      let actual =
        submit_checks(state, [
          first_answer(Ok(string("one"))),
          last_answer(Ok(string("wrong shape"))),
        ])
        |> result.is_error
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("A bad receipt cannot count as an allowed failure")
    }),
    it("preserve pending work when the scheduler returns before a report", fn() {
      // Arrange
      let base =
        parallel_flow(AllRequired, [Started(RunId(nil)), second_success()])
      let flow = Workflow(..base, schedule: fn(_, _) { Ok(Nil) })
      // Act
      let actual = advance_checks(restore(flow.registry), flow, unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowIncomplete("1"))))
      |> or_fail_with("Do not manufacture a result")
    }),
    it("apply each join rule to the same recovered branch reports", fn() {
      // Arrange
      let failed = RunId(namespace_oid)
      let reports = [
        answer(RunId(nil), "first"),
        Recorded(failed, Available(Error(failure()))),
      ]
      let policy = AtLeast(1)
      let required = team(replay(checks(reports)))
      let partial = team(replay(partial_checks(policy, reports)))
      let events = new_subject()
      let stop = fn(owner, change) {
        send(events, Stopped(owner, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          #(
            drive_agents(required, checks_list(), "draft", stop),
            partial_agents(
              partial,
              checks_list(),
              "draft",
              policy,
              unexpected_stop,
            ),
          ),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          #(
            Ok(RequiredFailed([#(failed, failure())], [])),
            Ok(RequiredComplete(["first"])),
          ),
          [Stopped(parent(), GroupStop(checks(reports).plan, [failed], []))],
        ),
      )
      |> or_fail_with("Only the all-required join should fence this group")
    }),
    it("decode each recovered branch with its registered output format", fn() {
      // Arrange
      let second =
        Definition(
          ..text_definition(check_pin().version),
          output: desk_definition().output,
        )
      let assert Ok(registry) =
        create_config()
        |> add_provider(adapter())
        |> add_agent(binding(), definition: definition())
        |> add_agent(checker(), definition: second)
        |> validate_config
      let report = StoredOutput(check_pin(), to_string(envelope("second")))
      let prior =
        checks([
          answer(RunId(nil), "first"),
          Recorded(RunId(namespace_oid), Available(Ok(report))),
        ])
      let flow = Workflow(..replay(prior), registry:)
      let agents = [#(binding(), definition()), #(checker(), second)]
      // Act
      let actual = drive_agents(flow, agents, "draft", unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete(["first", "second"])))
      |> or_fail_with(
        "A text result and a ticket object require different decoders",
      )
    }),
    it("retain successes in assignment order when some branches failed", fn() {
      // Arrange
      let policy = AtLeast(1)
      let prior =
        partial_checks(policy, [
          answer(RunId(nil), "first"),
          Recorded(RunId(namespace_oid), Available(Error(failure()))),
        ])
      let flow = team(replay(prior))
      // Act
      let actual =
        partial_agents(flow, checks_list(), "draft", policy, unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete(["first"])))
      |> or_fail_with("Only return successful outputs")
    }),
    it(
      "allow empty output only under explicit best effort after both failures",
      fn() {
        // Arrange
        let prior =
          partial_checks(BestEffort, [
            Recorded(RunId(nil), Available(Error(failure()))),
            Recorded(RunId(namespace_oid), Available(Error(failure()))),
          ])
        let flow = team(replay(prior))
        // Act
        let actual =
          partial_agents(
            flow,
            checks_list(),
            "draft",
            BestEffort,
            unexpected_stop,
          )
        // Assert
        actual
        |> should
        |> be_equal(Ok(RequiredComplete([])))
        |> or_fail_with("Best effort keeps both failures private")
      },
    ),
    it("stop impossible assignments in the report transaction", fn() {
      // Arrange
      let events = new_subject()
      let policy = AtLeast(2)
      let failed = RunId(namespace_oid)
      let running = RunId(nil)
      let prior =
        partial_checks(policy, [
          Started(running),
          Recorded(failed, Available(Error(failure()))),
        ])
      let flow = team(replay(prior))
      let stop = fn(owner, change) {
        send(events, Stopped(owner, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          stop_checks(
            flow,
            checks_list(),
            "draft",
            PartialSuccess(policy),
            stop,
          ),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(failed, failure())], [running])), [
          Stopped(parent(), GroupStop(prior.plan, [failed], [running])),
        ]),
      )
      |> or_fail_with("Fence the failed plan before any other dispatch")
    }),
    it("stop required siblings before the scheduler joins", fn() {
      // Arrange
      let events = new_subject()
      let failed = RunId(namespace_oid)
      let running = RunId(nil)
      let prior =
        checks([
          Started(running),
          Recorded(failed, Available(Error(failure()))),
        ])
      let flow = team(replay(prior))
      let stop = fn(owner, change) {
        send(events, Stopped(owner, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          stop_checks(flow, checks_list(), "draft", AllRequired, stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(failed, failure())], [running])), [
          Stopped(parent(), GroupStop(prior.plan, [failed], [running])),
        ]),
      )
      |> or_fail_with("Fence the failed plan before any other dispatch")
    }),
    it("leave a reachable minimum open without scheduling", fn() {
      // Arrange
      let policy = AtLeast(1)
      let prior =
        partial_checks(policy, [
          Recorded(RunId(nil), Available(Error(failure()))),
          Unstarted,
        ])
      // Act
      let actual =
        stop_checks(
          team(replay(prior)),
          checks_list(),
          "draft",
          PartialSuccess(policy),
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredPending))
      |> or_fail_with("A remaining slot can still satisfy the requirement")
    }),
    it("stop active siblings when the minimum becomes impossible", fn() {
      // Arrange
      let events = new_subject()
      let policy = AtLeast(2)
      let failed = RunId(namespace_oid)
      let running = RunId(nil)
      let prior =
        partial_checks(policy, [
          Started(running),
          Recorded(failed, Available(Error(failure()))),
        ])
      let flow = team(replay(prior))
      let stop = fn(owner, change) {
        send(events, Stopped(owner, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          partial_agents(flow, checks_list(), "draft", policy, stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(failed, failure())], [running])), [
          Stopped(parent(), GroupStop(prior.plan, [failed], [running])),
        ]),
      )
      |> or_fail_with("Fence the failed plan before any other dispatch")
    }),
    it("reject a changed success policy on recovery", fn() {
      // Arrange
      let flow =
        team(replay(partial_checks(AtLeast(1), [Unstarted, Unstarted])))
      // Act
      let actual =
        partial_agents(
          flow,
          checks_list(),
          "draft",
          BestEffort,
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("checks"))))
      |> or_fail_with("A new condition cannot reinterpret the old group")
    }),
    it("finish outstanding work even after reaching the minimum", fn() {
      // Arrange
      let policy = AtLeast(1)
      let previous = answer(RunId(nil), "first")
      let second = RunId(namespace_oid)
      let events = new_subject()
      let before = partial_checks(policy, [previous, Started(second)])
      let result = Ok(StoredOutput(check_pin(), encode("second")))
      let after =
        partial_checks(policy, [previous, Recorded(second, Available(result))])
      let flow = team(script(before, after, events))
      let reply = Report(second, result)
      let call =
        Continue(
          step("checks"),
          Partial(1, check_pin(), policy),
          StoredInput(check_pin(), encode("draft")),
          second,
        )
      // Act
      let actual =
        observe(
          partial_agents(
            with_report(flow, reply),
            checks_list(),
            "draft",
            policy,
            unexpected_stop,
          ),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredComplete(["first", "second"])), [
          Loaded(before.plan),
          Saved(call, reply),
          Loaded(after.plan),
        ]),
      )
      |> or_fail_with("Join pending children without repeating completed work")
    }),
    it("keep an assigned child key stable across threshold recovery", fn() {
      // Arrange
      let input = StoredInput(check_pin(), encode("draft"))
      let key = step("checks")
      let assigned = Begin(key, Assigned(1, check_pin()), input)
      let partial =
        Continue(key, Partial(1, check_pin(), AtLeast(1)), input, RunId(nil))
      // Act
      let actual = invocation_to_key(partial)
      // Assert
      actual
      |> should
      |> be_equal(invocation_to_key(assigned))
      |> or_fail_with("A changed plan must conflict at the original slot")
    }),
    it("resume only the unfinished agent with the original pin and slot", fn() {
      // Arrange
      let previous = answer(RunId(nil), "first")
      let second = RunId(namespace_oid)
      let events = new_subject()
      let before = checks([previous, Started(second)])
      let result = Ok(StoredOutput(check_pin(), encode("second")))
      let after = checks([previous, Recorded(second, Available(result))])
      let reply = Report(second, result)
      let flow = team(script(before, after, events))
      let call =
        Continue(
          step("checks"),
          Assigned(1, check_pin()),
          StoredInput(check_pin(), encode("draft")),
          second,
        )
      let runner =
        Runner(..flow.runner, run: fn(_, invocation) {
          send(events, Ran(invocation))
          Ok(reply)
        })
      // Act
      let actual =
        observe(
          drive_agents(
            Workflow(..flow, runner:),
            checks_list(),
            "draft",
            unexpected_stop,
          ),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredComplete(["first", "second"])), [
          Loaded(before.plan),
          Ran(call),
          Saved(call, reply),
          Loaded(after.plan),
        ]),
      )
      |> or_fail_with(
        "The second branch must resume under its own registered definition",
      )
    }),
    it("reject reassignment of an existing slot before another dispatch", fn() {
      // Arrange
      let flow = team(replay(checks([Unstarted, Unstarted])))
      // Act
      let actual =
        drive_agents(flow, reverse(checks_list()), "draft", unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("checks"))))
      |> or_fail_with("Agent order belongs to the plan")
    }),
    it(
      "reject the second assigned agent before opening a journal if it is unregistered",
      fn() {
        // Arrange
        let flow = Workflow(..ready(), load: fn(_, _) { panic })
        // Act
        let actual = drive_agents(flow, checks_list(), "draft", unexpected_stop)
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with("Check every binding first")
      },
    ),
    it(
      "reject a recorded output substituted from a sibling with a compatible type",
      fn() {
        // Arrange
        let flow =
          team(replay(checks([Unstarted, answer(RunId(nil), "wrong")])))
        // Act
        let actual = drive_agents(flow, checks_list(), "draft", unexpected_stop)
        // Assert
        actual
        |> should
        |> be_equal(Error(invalid_registration()))
        |> or_fail_with(
          "A compatible type does not authorize a different producer",
        )
      },
    ),
    it("stop the active agent after a different agent failed", fn() {
      // Arrange
      let events = new_subject()
      let failed = RunId(namespace_oid)
      let running = RunId(nil)
      let prior =
        checks([Started(running), Recorded(failed, Available(Error(failure())))])
      let flow = team(replay(prior))
      let stop = fn(owner, change) {
        send(events, Stopped(owner, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(drive_agents(flow, checks_list(), "draft", stop), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(failed, failure())], [running])), [
          Stopped(parent(), GroupStop(prior.plan, [failed], [running])),
        ]),
      )
      |> or_fail_with("Fence the group before another admission")
    }),
    it("recover an empty agent group against the parent workflow pin", fn() {
      // Arrange
      let flow =
        replay(snapshot(Plan(step("checks"), parent().run.pin, []), []))
      let agents: List(
        #(AgentBinding(String, String, String), Definition(String, String)),
      ) = []
      // Act
      let actual = drive_agents(flow, agents, "draft", unexpected_stop)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete([])))
      |> or_fail_with("An empty plan is still journaled")
    }),
    it("close a failed group before offering any work to the scheduler", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let stored = history([failed, Unstarted])
      let events = new_subject()
      let flow =
        Workflow(..script(stored, stored, events), schedule: fn(_, _) { panic })
      let stop = fn(parent, change) {
        send(events, Stopped(parent, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          drive_research(flow, binding(), definition(), ["same", "same"], stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(RunId(namespace_oid), failure())], [])), [
          Loaded(stored.plan),
          Stopped(parent(), GroupStop(stored.plan, [RunId(namespace_oid)], [])),
        ]),
      )
      |> or_fail_with("Expected a recorded failure to fence unstarted work")
    }),
    it("return a completed required group without another admission", fn() {
      // Arrange
      let stored =
        history([answer(RunId(nil), "a"), answer(RunId(namespace_oid), "b")])
      let flow = replay(stored)
      // Act
      let actual =
        drive_research(
          flow,
          binding(),
          definition(),
          ["same", "same"],
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete(["a", "b"])))
      |> or_fail_with("Recovery must retain the original output order")
    }),
    it(
      "continue only the outstanding child and read its committed result",
      fn() {
        // Arrange
        let prior = answer(RunId(nil), "a")
        let before = history([prior, Started(RunId(namespace_oid))])
        let after = history([prior, answer(RunId(namespace_oid), "answer")])
        let events = new_subject()
        let flow = script(before, after, events)
        let call =
          Continue(
            before.plan.step,
            Parallel(1),
            StoredInput(child_pin(), encode("same")),
            RunId(namespace_oid),
          )
        // Act
        let actual =
          observe(
            drive_research(
              flow,
              binding(),
              definition(),
              ["same", "same"],
              unexpected_stop,
            ),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(RequiredComplete(["a", "answer"])), [
            Loaded(before.plan),
            Ran(call),
            Saved(call, report(RunId(namespace_oid), "answer")),
            Loaded(after.plan),
          ]),
        )
        |> or_fail_with("Only the original second child should be scheduled")
      },
    ),
    it(
      "reconcile a failure discovered at join with the still active sibling",
      fn() {
        // Arrange
        let first = Started(RunId(nil))
        let before = history([first, Unstarted])
        let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
        let after = history([first, failed])
        let events = new_subject()
        let flow = script(before, after, events)
        let joined = Workflow(..flow, schedule: fn(_, _) { Ok(Nil) })
        let stop = fn(parent, request) {
          send(events, Stopped(parent, request))
          Ok(Nil)
        }
        // Act
        let actual =
          observe(
            drive_research(
              joined,
              binding(),
              definition(),
              ["same", "same"],
              stop,
            ),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(
              RequiredFailed([#(RunId(namespace_oid), failure())], [RunId(nil)]),
            ),
            [
              Loaded(before.plan),
              Loaded(after.plan),
              Stopped(
                parent(),
                GroupStop(after.plan, [RunId(namespace_oid)], [RunId(nil)]),
              ),
            ],
          ),
        )
        |> or_fail_with(
          "A newly recorded failure must reach the trusted stop writer",
        )
      },
    ),
    it(
      "reject an altered completed result before requesting cancellation",
      fn() {
        // Arrange
        let before = history([answer(RunId(nil), "a"), Unstarted])
        let after =
          history([
            answer(RunId(nil), "changed"),
            Recorded(RunId(namespace_oid), Available(Error(failure()))),
          ])
        let flow = script(before, after, new_subject())
        // Act
        let actual =
          drive_research(
            flow,
            binding(),
            definition(),
            ["same", "same"],
            unexpected_stop,
          )
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowChanged("research"))))
        |> or_fail_with("A changed receipt invalidates the entire observation")
      },
    ),
    it(
      "propagate scheduling uncertainty without another dispatch or stop",
      fn() {
        // Arrange
        let stored = history([Unstarted, Unstarted])
        let events = new_subject()
        let flow =
          Workflow(..script(stored, stored, events), schedule: fn(_, _) {
            Error(failure())
          })
        // Act
        let actual =
          observe(
            drive_research(
              flow,
              binding(),
              definition(),
              ["same", "same"],
              unexpected_stop,
            ),
            events,
          )
        // Assert
        actual
        |> should
        |> be_equal(#(Error(failure()), [Loaded(stored.plan)]))
        |> or_fail_with("A scheduling error is not a committed branch failure")
      },
    ),
    it("stop only the running siblings of a recorded failure", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let stored = history([failed, Started(RunId(nil))])
      let events = new_subject()
      let flow = script(stored, stored, events)
      let request = GroupStop(stored.plan, [RunId(namespace_oid)], [RunId(nil)])
      let stop = fn(parent, change) {
        send(events, Stopped(parent, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          stop_research(flow, binding(), definition(), ["same", "same"], stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(RequiredFailed([#(RunId(namespace_oid), failure())], [RunId(nil)])),
          [Loaded(stored.plan), Stopped(parent(), request)],
        ),
      )
      |> or_fail_with(
        "Expected recovery to stop only the running siblings of a recorded failure",
      )
    }),
    it("close admission even with no active sibling", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let stored = history([failed, Unstarted])
      let events = new_subject()
      let flow = script(stored, stored, events)
      let request = GroupStop(stored.plan, [RunId(namespace_oid)], [])
      let stop = fn(parent, change) {
        send(events, Stopped(parent, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          stop_research(flow, binding(), definition(), ["same", "same"], stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(RunId(namespace_oid), failure())], [])), [
          Loaded(stored.plan),
          Stopped(parent(), request),
        ]),
      )
      |> or_fail_with(
        "Expected recovery to close admission even with no active sibling",
      )
    }),
    it("preserve a successful sibling when closing admission", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let stored = history([failed, answer(RunId(nil), "done")])
      let events = new_subject()
      let flow = script(stored, stored, events)
      let request = GroupStop(stored.plan, [RunId(namespace_oid)], [])
      let stop = fn(parent, change) {
        send(events, Stopped(parent, change))
        Ok(Nil)
      }
      // Act
      let actual =
        observe(
          stop_research(flow, binding(), definition(), ["same", "same"], stop),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(RequiredFailed([#(RunId(namespace_oid), failure())], [])), [
          Loaded(stored.plan),
          Stopped(parent(), request),
        ]),
      )
      |> or_fail_with(
        "Expected recovery to preserve a successful sibling when closing admission",
      )
    }),
    it("leave pending work alone", fn() {
      // Arrange
      let row = history([Unstarted, Started(RunId(nil))])
      // Act
      let actual =
        stop_research(
          replay(row),
          binding(),
          definition(),
          ["same", "same"],
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredPending))
      |> or_fail_with("Expected recovery to leave pending work alone")
    }),
    it("leave a completed group alone", fn() {
      // Arrange
      let row =
        history([answer(RunId(nil), "a"), answer(RunId(namespace_oid), "b")])
      // Act
      let actual =
        stop_research(
          replay(row),
          binding(),
          definition(),
          ["same", "same"],
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete(["a", "b"])))
      |> or_fail_with("Expected recovery to leave a completed group alone")
    }),
    it("avoid a cancellation after losing read permission", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let row = Snapshot(..history([failed, Unstarted]), access: AccessDenied)
      // Act
      let actual =
        stop_research(
          replay(row),
          binding(),
          definition(),
          ["same", "same"],
          unexpected_stop,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("research", AccessDenied))))
      |> or_fail_with(
        "Expected recovery to avoid a cancellation after losing read permission",
      )
    }),
    it(
      "reject overlapping failed and active identities before cancellation",
      fn() {
        // Arrange
        let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
        let row = history([failed, Started(RunId(namespace_oid))])
        // Act
        let actual =
          stop_research(
            replay(row),
            binding(),
            definition(),
            ["same", "same"],
            unexpected_stop,
          )
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowChanged("research"))))
        |> or_fail_with(
          "Expected recovery to reject overlapping failed and active identities before cancellation",
        )
      },
    ),
    it("return a denied cancellation without reporting success", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let row = history([failed, Started(RunId(nil))])
      // Act
      let actual =
        stop_research(
          replay(row),
          binding(),
          definition(),
          ["same", "same"],
          fn(_, _) { Error(failure()) },
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected recovery to return a denied cancellation without reporting success",
      )
    }),
    it("cancel only active siblings of a failed required child", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let inputs = ["same", "same", "same", "same", "same"]
      let stored =
        snapshot(group(inputs), [
          Started(RunId(max)),
          failed,
          Unstarted,
          answer(RunId(namespace_url), "done"),
          Started(RunId(nil)),
        ])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          RequiredFailed([#(RunId(namespace_oid), failure())], [
            RunId(max),
            RunId(nil),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected to cancel only active siblings of a failed required child",
      )
    }),
    it("keep required failures in original child order", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let inputs = ["same", "same"]
      let stored =
        snapshot(group(inputs), [
          failed,
          Recorded(RunId(nil), Available(Error(failure()))),
        ])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          RequiredFailed(
            [#(RunId(namespace_oid), failure()), #(RunId(nil), failure())],
            [],
          ),
        ),
      )
      |> or_fail_with(
        "Expected to keep required failures in original child order",
      )
    }),
    it("preserve order after every required branch succeeds", fn() {
      // Arrange

      let inputs = ["same", "same"]
      let stored =
        snapshot(group(inputs), [
          answer(RunId(max), "second"),
          answer(RunId(nil), "first"),
        ])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredComplete(["second", "first"])))
      |> or_fail_with(
        "Expected to preserve order after every required branch succeeds",
      )
    }),
    it("leave a required group pending before admission", fn() {
      // Arrange

      let inputs = ["same"]
      let stored = snapshot(group(inputs), [Unstarted])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredPending))
      |> or_fail_with(
        "Expected to leave a required group pending before admission",
      )
    }),
    it("leave a required group pending during execution", fn() {
      // Arrange

      let inputs = ["same"]
      let stored = snapshot(group(inputs), [Started(RunId(nil))])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Ok(RequiredPending))
      |> or_fail_with(
        "Expected to leave a required group pending during execution",
      )
    }),
    it("reject a mismatched output even after a required failure", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let inputs = ["same", "same"]
      let stored =
        snapshot(group(inputs), [
          failed,
          Recorded(
            RunId(nil),
            Available(Ok(StoredOutput(parent().run.pin, encode("other")))),
          ),
        ])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with(
        "Expected to reject a mismatched output even after a required failure",
      )
    }),
    it("reject an active sibling that reuses a failed child", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let inputs = ["same", "same"]
      let stored =
        snapshot(group(inputs), [failed, Started(RunId(namespace_oid))])
      let flow = replay(stored)
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected to reject an active sibling that reuses a failed child",
      )
    }),
    it("withhold required failures after access loss", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let inputs = ["same"]
      let stored = snapshot(group(inputs), [failed])
      let flow = replay(Snapshot(..stored, access: AccessDenied))
      // Act
      let actual = required_research(flow, binding(), definition(), inputs)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("research", AccessDenied))))
      |> or_fail_with(
        "Expected to withhold required failures after access loss",
      )
    }),
    it("recover a failed branch beside an equal input without dispatch", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let flow = replay(history([failed, answer(RunId(nil), "safe")]))
      // Act
      let actual =
        research_reports(flow, binding(), definition(), ["same", "same"])
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          BranchReport(RunId(namespace_oid), Error(failure())),
          BranchReport(RunId(nil), Ok("safe")),
        ]),
      )
      |> or_fail_with("Expected both original outcomes in input order")
    }),
    it("resume only an unfinished sibling after a committed failure", fn() {
      // Arrange
      let events = new_subject()
      let failed = Recorded(RunId(nil), Available(Error(failure())))
      let child = RunId(namespace_oid)
      let before = history([failed, Started(child)])
      let after = history([failed, answer(child, "answer")])
      let flow = script(before, after, events)
      let plan = before.plan
      let call =
        Continue(
          plan.step,
          Parallel(1),
          StoredInput(child_pin(), encode("same")),
          child,
        )
      // Act
      let actual =
        observe(
          research_reports(flow, binding(), definition(), ["same", "same"]),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            BranchReport(RunId(nil), Error(failure())),
            BranchReport(child, Ok("answer")),
          ]),
          [
            Loaded(plan),
            Ran(call),
            Saved(call, report(child, "answer")),
            Loaded(plan),
          ],
        ),
      )
      |> or_fail_with("Expected only the pending child to run")
    }),
    it(
      "withhold all reports if a child remains unfinished after scheduling",
      fn() {
        // Arrange
        let before =
          history([answer(RunId(nil), "done"), Started(RunId(namespace_oid))])
        let flow = script(before, before, new_subject())
        // Act
        let actual =
          research_reports(flow, binding(), definition(), ["same", "same"])
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowIncomplete("research"))))
        |> or_fail_with("Expected an incomplete group to remain unavailable")
      },
    ),
    it(
      "withhold failed and successful reports together after access loss",
      fn() {
        // Arrange
        let failed = Recorded(RunId(nil), Available(Error(failure())))
        let before = history([failed, Started(RunId(namespace_oid))])
        let after = history([failed, answer(RunId(namespace_oid), "hidden")])
        let flow =
          script(before, Snapshot(..after, access: AccessDenied), new_subject())
        // Act
        let actual =
          research_reports(flow, binding(), definition(), ["same", "same"])
        // Assert
        actual
        |> should
        |> be_equal(
          Error(problem(WorkflowUnavailable("research", AccessDenied))),
        )
        |> or_fail_with("Expected a denied read to withhold both reports")
      },
    ),
    it("reject a foreign output pin even after a recorded branch failure", fn() {
      // Arrange
      let failed = Recorded(RunId(nil), Available(Error(failure())))
      let changed =
        Recorded(
          RunId(namespace_oid),
          Available(Ok(StoredOutput(parent().run.pin, encode("other")))),
        )
      let flow = replay(history([failed, changed]))
      // Act
      let actual =
        research_reports(flow, binding(), definition(), ["same", "same"])
      // Assert
      actual
      |> should
      |> be_equal(Error(invalid_registration()))
      |> or_fail_with("Expected the definition mismatch to fail the group")
    }),

    it("skip feedback storage for an accepted draft", fn() {
      // Arrange
      let round = saved_review("answer")
      // Act
      let actual = review_delivery(round, forbidden_feedback)
      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected no feedback transaction")
    }),
    it(
      "pass the original rejection through the adapter and return its position",
      fn() {
        // Arrange
        let round = saved_review("cite evidence")
        let receipt = saved_feedback(round)
        let sent = new_subject()
        // Act
        let result =
          review_delivery(round, fn(submitted) {
            send(sent, submitted)
            Ok(receipt)
          })
        let actual = #(result, receive_forever(sent))
        // Assert
        actual
        |> should
        |> be_equal(#(Ok(Some(receipt)), round))
        |> or_fail_with("Expected the complete original round and position")
      },
    ),
    it(
      "preserve a lost feedback acknowledgement for explicit reconciliation",
      fn() {
        // Arrange
        let round = saved_review("cite evidence")
        // Act
        let actual = review_delivery(round, fn(_) { Error(failure()) })
        // Assert
        actual
        |> should
        |> be_equal(Error(failure()))
        |> or_fail_with("Expected the original transaction error")
      },
    ),

    it("withhold feedback from storage for a substituted reviewer", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let altered = ReviewRound(..original, reviewer: RunId(max))
      // Act
      let actual = review_delivery(altered, forbidden_feedback)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(original.step.key))))
      |> or_fail_with(
        "Expected rejection before storage for a substituted reviewer",
      )
    }),

    it("withhold feedback from storage for a substituted writer session", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let altered =
        ReviewRound(
          ..original,
          writer: Writer(..original.writer, session: SessionId(nil)),
        )
      // Act
      let actual = review_delivery(altered, forbidden_feedback)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(original.step.key))))
      |> or_fail_with(
        "Expected rejection before storage for a substituted writer session",
      )
    }),

    it("withhold feedback from storage for a foreign parent organization", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let altered =
        ReviewRound(
          ..original,
          step: StepKey(..original.step, organization: "elsewhere"),
        )
      // Act
      let actual = review_delivery(altered, forbidden_feedback)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(original.step.key))))
      |> or_fail_with(
        "Expected rejection before storage for a foreign parent organization",
      )
    }),

    it("reject a feedback receipt for another writer definition", fn() {
      // Arrange
      let round = saved_review("cite evidence")
      let receipt = saved_feedback(round)
      let altered =
        FeedbackReceipt(
          ..receipt,
          writer: Writer(..receipt.writer, pin: child_pin()),
        )
      // Act
      let actual = review_delivery(round, fn(_) { Ok(altered) })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(round.step.key))))
      |> or_fail_with(
        "Expected rejection of a receipt for another writer definition",
      )
    }),

    it("reject a feedback receipt for another step", fn() {
      // Arrange
      let round = saved_review("cite evidence")
      let receipt = saved_feedback(round)
      let altered = FeedbackReceipt(..receipt, step: step("another"))
      // Act
      let actual = review_delivery(round, fn(_) { Ok(altered) })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(round.step.key))))
      |> or_fail_with("Expected rejection of a receipt for another step")
    }),

    it("reject a feedback receipt for another delivery", fn() {
      // Arrange
      let round = saved_review("cite evidence")
      let receipt = saved_feedback(round)
      let altered =
        FeedbackReceipt(
          ..receipt,
          key: InputKey(..receipt.key, session: SessionId(nil)),
        )
      // Act
      let actual = review_delivery(round, fn(_) { Ok(altered) })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(round.step.key))))
      |> or_fail_with("Expected rejection of a receipt for another delivery")
    }),
    it("recover the first accepted draft", fn() {
      // Arrange
      let original = saved_review("answer")
      // Act
      let actual = review_history(ReviewRecord(original, None), [])
      // Assert
      actual
      |> should
      |> be_equal(Ok(AcceptedDraft("draft")))
      |> or_fail_with("Expected to recover the first accepted draft")
    }),
    it("recover pending feedback before admission", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      // Act
      let actual = review_history(ReviewRecord(original, None), [])
      // Assert
      actual
      |> should
      |> be_equal(Ok(FeedbackPending(original)))
      |> or_fail_with("Expected to recover pending feedback before admission")
    }),
    it("recover the committed admission without resending feedback", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      // Act
      let actual =
        review_history(
          ReviewRecord(original, Some(saved_feedback(original))),
          [],
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(AwaitingRevision(saved_feedback(original))))
      |> or_fail_with(
        "Expected to recover the committed admission without resending feedback",
      )
    }),
    it("reject a receipt on an accepted draft", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let accepted = saved_review("answer")
      // Act
      let actual =
        review_history(
          ReviewRecord(accepted, Some(saved_feedback(original))),
          [],
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with("Expected to reject a receipt on an accepted draft")
    }),
    it("refuse a substituted feedback receipt in history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let receipt = saved_feedback(original)
      // Act
      let actual =
        review_history(
          ReviewRecord(
            original,
            Some(FeedbackReceipt(..receipt, step: step("other"))),
          ),
          [],
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with(
        "Expected to refuse a substituted feedback receipt in history",
      )
    }),
    it("reject a changed delivery key before admission", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let changed = ReviewRound(..original, reviewer: RunId(max))
      // Act
      let actual = review_history(ReviewRecord(changed, None), [])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with(
        "Expected to reject a changed delivery key before admission",
      )
    }),
    it("recover the accepted revision after delivery", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(revised_review(), None),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Ok(AcceptedDraft("revised draft")))
      |> or_fail_with(
        "Expected to recover the accepted revision after delivery",
      )
    }),
    it("refuse a revision before feedback admission", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      // Act
      let actual =
        review_history(ReviewRecord(original, None), [
          ReviewRecord(revised_review(), None),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with("Expected to refuse a revision before feedback admission")
    }),
    it("refuse a revision after acceptance", fn() {
      // Arrange
      let original = saved_review("answer")
      // Act
      let actual =
        review_history(ReviewRecord(original, None), [
          ReviewRecord(revised_review(), None),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with("Expected to refuse a revision after acceptance")
    }),
    it("refuse a changed writer session in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              writer: Writer(..revision.writer, session: SessionId(nil)),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a changed writer session in review history",
      )
    }),
    it("refuse a changed writer definition in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              writer: Writer(..revision.writer, pin: child_pin()),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a changed writer definition in review history",
      )
    }),
    it("refuse a different workflow run in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              step: StepKey(..revision.step, run: RunId(namespace_oid)),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a different workflow run in review history",
      )
    }),
    it("refuse a different workflow definition in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              step: StepKey(..revision.step, workflow: child_pin()),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a different workflow definition in review history",
      )
    }),
    it("refuse a changed writer organization in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              writer: Writer(..revision.writer, organization: "other"),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a changed writer organization in review history",
      )
    }),
    it("refuse a repeated review step in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(ReviewRound(..revision, step: original.step), None),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with(
        "Expected to refuse a repeated review step in review history",
      )
    }),
    it("refuse a repeated reviewer run in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(..revision, reviewer: original.reviewer),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a repeated reviewer run in review history",
      )
    }),
    it("refuse a repeated writer run in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(ReviewRound(..revision, writer: original.writer), None),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a repeated writer run in review history",
      )
    }),
    it("refuse a writer posing as reviewer in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(..revision, reviewer: revision.writer.run),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse a writer posing as reviewer in review history",
      )
    }),
    it("refuse the parent as writer in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(
              ..revision,
              writer: Writer(..revision.writer, run: revision.step.run),
            ),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse the parent as writer in review history",
      )
    }),
    it("refuse the parent as reviewer in review history", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = revised_review()
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(
            ReviewRound(..revision, reviewer: revision.step.run),
            None,
          ),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with(
        "Expected to refuse the parent as reviewer in review history",
      )
    }),
    it("recover later feedback with intervening session inputs", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = rejected_revision()
      let receipt = saved_feedback(revision)
      let later = FeedbackReceipt(..receipt, accepted_position: 5)
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(revision, Some(later)),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Ok(AwaitingRevision(later)))
      |> or_fail_with(
        "Expected to recover later feedback with intervening session inputs",
      )
    }),
    it("reject repeated feedback positions", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = rejected_revision()
      let receipt = saved_feedback(revision)
      let later = FeedbackReceipt(..receipt, accepted_position: 2)
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(revision, Some(later)),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with("Expected to reject repeated feedback positions")
    }),
    it("reject reversed feedback positions", fn() {
      // Arrange
      let original = saved_review("cite evidence")
      let revision = rejected_revision()
      let receipt = saved_feedback(revision)
      let later = FeedbackReceipt(..receipt, accepted_position: 1)
      // Act
      let actual =
        review_history(ReviewRecord(original, Some(saved_feedback(original))), [
          ReviewRecord(revision, Some(later)),
        ])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-2"))))
      |> or_fail_with("Expected to reject reversed feedback positions")
    }),
    it("start the original writer from admitted feedback", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let events = new_subject()
      let response = report(RunId(max), "updated")
      let flow =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [answer(RunId(max), "updated")]),
          events,
        )
        |> with_report(response)
      let assert Some(receipt) = record.receipt
      let call =
        Begin(
          plan.step,
          Revising(receipt),
          StoredInput(child_pin(), encode("cite evidence")),
        )
      // Act
      let actual =
        observe(revision_step(flow, binding(), definition(), record), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(Revision(Writer(..record.round.writer, run: RunId(max)), "updated")),
          [Loaded(plan), Saved(call, response), Loaded(plan)],
        ),
      )
      |> or_fail_with(
        "Expected to start the original writer from admitted feedback",
      )
    }),
    it("resume the exact interrupted revision child", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let events = new_subject()
      let response = report(RunId(max), "updated")
      let flow =
        script(
          snapshot(plan, [Started(RunId(max))]),
          snapshot(plan, [answer(RunId(max), "updated")]),
          events,
        )
        |> with_report(response)
      let assert Some(receipt) = record.receipt
      let call =
        Continue(
          plan.step,
          Revising(receipt),
          StoredInput(child_pin(), encode("cite evidence")),
          RunId(max),
        )
      // Act
      let actual =
        observe(revision_step(flow, binding(), definition(), record), events)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(Revision(Writer(..record.round.writer, run: RunId(max)), "updated")),
          [Loaded(plan), Saved(call, response), Loaded(plan)],
        ),
      )
      |> or_fail_with("Expected to resume the exact interrupted revision child")
    }),
    it("recover a revised draft without another writer call", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [answer(RunId(max), "updated")]))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Revision(Writer(..record.round.writer, run: RunId(max)), "updated")),
      )
      |> or_fail_with(
        "Expected to recover a revised draft without another writer call",
      )
    }),
    it("reject a revision reusing the reviewer", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow =
        replay(snapshot(plan, [answer(record.round.reviewer, "updated")]))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with("Expected to reject a revision reusing the reviewer")
    }),
    it("refuse to resume the original writer run", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Started(record.round.writer.run)]))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with("Expected to refuse to resume the original writer run")
    }),
    it("preserve a missing revision result", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Recorded(RunId(max), Removed)]))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("writer/round-2"))))
      |> or_fail_with("Expected to preserve a missing revision result")
    }),
    it("propagate a committed revision failure", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow =
        replay(
          snapshot(plan, [Recorded(RunId(max), Available(Error(failure())))]),
        )
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Expected to propagate a committed revision failure")
    }),
    it("refuse a live writer report reusing the reviewer", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let initial = snapshot(plan, [Unstarted])
      let flow =
        script(initial, initial, new_subject())
        |> with_report(report(record.round.reviewer, "updated"))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with(
        "Expected to refuse a live writer report reusing the reviewer",
      )
    }),
    it("require current access for a recorded draft", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let saved = snapshot(plan, [answer(RunId(max), "updated")])
      let flow = replay(Snapshot(..saved, access: AccessDenied))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable("writer/round-2", AccessDenied))),
      )
      |> or_fail_with("Expected to require current access for a recorded draft")
    }),
    it("reject a revision without feedback admission", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(record.round, None),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with(
        "Expected to reject a revision without feedback admission",
      )
    }),
    it("refuse to revise an accepted draft", fn() {
      // Arrange
      let flow = replay(snapshot(revision_plan(), [Unstarted]))
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(saved_review("answer"), None),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review/round-1"))))
      |> or_fail_with("Expected to refuse to revise an accepted draft")
    }),
    it("refuse another writer binding for a revision", fn() {
      // Arrange
      let round = saved_review("cite evidence")
      let record = ReviewRecord(round, Some(saved_feedback(round)))
      let flow = replay(snapshot(revision_plan(), [Unstarted]))
      // Act
      let actual = revision_step(flow, binding(), definition(), record)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with(
        "Expected to refuse another writer binding for a revision",
      )
    }),
    it("reject a different parent on revision", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      let round =
        ReviewRound(
          ..record.round,
          step: StepKey(..record.round.step, run: RunId(namespace_url)),
        )
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(round, Some(saved_feedback(round))),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with("Expected to reject a different parent on revision")
    }),
    it("reject a different workflow version on revision", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      let round =
        ReviewRound(
          ..record.round,
          step: StepKey(..record.round.step, workflow: child_pin()),
        )
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(round, Some(saved_feedback(round))),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with(
        "Expected to reject a different workflow version on revision",
      )
    }),
    it("reject the original review key on revision", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      let round = ReviewRound(..record.round, step: plan.step)
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(round, Some(saved_feedback(round))),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with("Expected to reject the original review key on revision")
    }),
    it("refuse an altered admission on revision replay", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      let assert Some(receipt) = record.receipt
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(
            record.round,
            Some(FeedbackReceipt(..receipt, accepted_position: 3)),
          ),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with(
        "Expected to refuse an altered admission on revision replay",
      )
    }),
    it("refuse changed feedback on revision replay", fn() {
      // Arrange
      let record = committed_review()
      let plan = revision_plan()
      let flow = replay(snapshot(plan, [Unstarted]))
      // Act
      let actual =
        revision_step(
          flow,
          binding(),
          definition(),
          ReviewRecord(
            ReviewRound(..record.round, verdict: "changed"),
            record.receipt,
          ),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("writer/round-2"))))
      |> or_fail_with("Expected to refuse changed feedback on revision replay")
    }),
    it("recover a rejected review through a revised draft and acceptance", fn() {
      // Arrange
      let original = Writer(..writer(), pin: child_pin())
      let first =
        Plan(step("review/round-1"), child_pin(), [
          #(Reviewing(original), encode("draft")),
        ])
      let assert Ok(round) =
        review_round(
          replay(
            snapshot(first, [answer(RunId(namespace_oid), "cite evidence")]),
          ),
          binding(),
          definition(),
          original,
          "draft",
          is_accepted,
        )
      let assert Ok(admission) =
        review_delivery(round, fn(rejected) { Ok(saved_feedback(rejected)) })
      let entry = ReviewRecord(round, admission)
      let flow =
        replay(snapshot(revision_plan(), [answer(RunId(max), "updated")]))
      let assert Ok(revision) =
        revision_step(flow, binding(), definition(), entry)
      let next =
        Plan(step("review/round-2"), child_pin(), [
          #(Reviewing(revision.writer), encode(revision.draft)),
        ])
      let assert Ok(accepted) =
        run_review_step(
          replay(snapshot(next, [answer(RunId(namespace_url), "answer")])),
          key: "review/round-2",
          reviewer: binding(),
          definition: definition(),
          writer: revision.writer,
          draft: revision.draft,
          accepted: is_accepted,
        )
      // Act
      let actual = review_history(entry, [ReviewRecord(accepted, None)])
      // Assert
      actual
      |> should
      |> be_equal(Ok(AcceptedDraft("updated")))
      |> or_fail_with("Expected the revised draft without a second dispatch")
    }),
    it("retain the reviewed draft and verdict after acceptance", fn() {
      // Arrange
      let plan = review_plan()
      let child = RunId(namespace_oid)
      let flow =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [answer(child, "answer")]),
          new_subject(),
        )
      // Act
      let actual =
        review_round(
          flow,
          binding(),
          definition(),
          writer(),
          "draft",
          is_accepted,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ReviewRound(
          plan.step,
          writer(),
          "draft",
          child,
          "answer",
          DraftAccepted,
        )),
      )
      |> or_fail_with("Expected the original draft without feedback")
    }),
    it(
      "recover rejected feedback for the same writer without a second review",
      fn() {
        // Arrange
        let plan = review_plan()
        let child = RunId(namespace_oid)
        let flow = replay(snapshot(plan, [answer(child, "cite evidence")]))
        let key =
          InputKey(
            "studio",
            SessionId(max),
            InputSource("workflow_review", uuid_to_string(namespace_oid)),
          )
        // Act
        let actual =
          review_round(
            flow,
            binding(),
            definition(),
            writer(),
            "draft",
            is_accepted,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ReviewRound(
            plan.step,
            writer(),
            "draft",
            child,
            "cite evidence",
            ReturnFeedback(key),
          )),
        )
        |> or_fail_with(
          "Expected the committed verdict and its stable delivery key",
        )
      },
    ),
    it("refuse a substituted writer session for the same draft", fn() {
      // Arrange
      let plan = review_plan()
      let flow =
        replay(snapshot(plan, [answer(RunId(namespace_oid), "cite evidence")]))
      let changed = Writer(..writer(), session: SessionId(nil))
      // Act
      let actual =
        review_round(
          flow,
          binding(),
          definition(),
          changed,
          "draft",
          is_accepted,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged(plan.step.key))))
      |> or_fail_with("Expected the pinned writer session")
    }),
    it("refuse a foreign writer before opening a review", fn() {
      // Arrange
      let events = new_subject()
      let plan = review_plan()
      let stored = snapshot(plan, [Unstarted])
      let flow = script(stored, stored, events)
      let changed = Writer(..writer(), organization: "other")
      // Act
      let actual =
        observe(
          review_round(
            flow,
            binding(),
            definition(),
            changed,
            "draft",
            is_accepted,
          ),
          events,
        )
      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(WorkflowChanged(plan.step.key))), []))
      |> or_fail_with("Expected no journal access")
    }),
    it("propagate a reviewer failure without constructing feedback", fn() {
      // Arrange
      let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
      let flow = replay(snapshot(review_plan(), [failed]))
      // Act
      let actual =
        review_round(
          flow,
          binding(),
          definition(),
          writer(),
          "draft",
          is_accepted,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with("Expected the original reviewer failure")
    }),
    it("withhold a saved verdict after the review loses permission", fn() {
      // Arrange
      let plan = review_plan()
      let saved = snapshot(plan, [answer(RunId(namespace_oid), "answer")])
      let flow = replay(Snapshot(..saved, access: AccessDenied))
      // Act
      let actual =
        review_round(
          flow,
          binding(),
          definition(),
          writer(),
          "draft",
          is_accepted,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(WorkflowUnavailable(plan.step.key, AccessDenied))),
      )
      |> or_fail_with("Expected a fresh authorization check")
    }),
    it("record a typed child failure before passing it to the caller", fn() {
      // Arrange
      let events = new_subject()
      let plan = single()
      let child = RunId(namespace_oid)
      let reply = Report(child, Error(failure()))
      let call =
        Begin(plan.step, Single, StoredInput(child_pin(), encode("draft")))
      let base =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [Recorded(child, Available(Error(failure())))]),
          events,
        )
      let flow = with_report(base, reply)

      // Act
      let actual = observe(review(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(failure()), [Loaded(plan), Saved(call, reply), Loaded(plan)]),
      )
      |> or_fail_with(
        "Expected the operation to record a typed child failure before passing it to the caller",
      )
    }),
    it("retain an empty parallel group without invoking the scheduler", fn() {
      // Arrange
      let flow = replay(snapshot(group([]), []))

      // Act
      let actual = run_research(flow, binding(), definition(), [])

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to retain an empty parallel group without invoking the scheduler",
      )
    }),
    it("reject a single invocation relabeled as a parallel group", fn() {
      // Arrange
      let alternate =
        Plan(..single(), inputs: [#(Parallel(0), encode("draft"))])
      let flow = replay(snapshot(alternate, [Unstarted]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a single invocation relabeled as a parallel group",
      )
    }),
    it("refuse a changed input under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(..single(), inputs: [#(Single, encode("changed"))]),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed input under a previously used key",
      )
    }),
    it("refuse a changed child version under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              agent: Pin(child_pin().agent, DefinitionVersion("replacement")),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed child version under a previously used key",
      )
    }),
    it("refuse a changed run under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), run: RunId(max)),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed run under a previously used key",
      )
    }),
    it("refuse a changed organization under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), organization: "elsewhere"),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed organization under a previously used key",
      )
    }),
    it("refuse a changed workflow version under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), workflow: child_pin()),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed workflow version under a previously used key",
      )
    }),
    it("withhold a completed value after revocation", fn() {
      // Arrange
      let access = AccessDenied
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after revocation",
      )
    }),
    it("withhold a completed value after a closed workflow", fn() {
      // Arrange
      let access = RunClosed
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after a closed workflow",
      )
    }),
    it(
      "withhold a completed value after an unavailable registered definition",
      fn() {
        // Arrange
        let access = MissingDefinition
        let flow =
          replay(
            Snapshot(
              ..snapshot(single(), [answer(RunId(nil), "secret")]),
              access:,
            ),
          )

        // Act
        let actual = review(flow)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
        |> or_fail_with(
          "Expected the operation to withhold a completed value after an unavailable registered definition",
        )
      },
    ),
    it("withhold a completed value after a different invocation key", fn() {
      // Arrange
      let access =
        Authorized(WorkflowInvocation(
          create_agent_ref(nil),
          DefinitionVersion("writer-v1"),
          "other",
        ))
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after a different invocation key",
      )
    }),
    it("verify current access again after committing the report", fn() {
      // Arrange
      let loaded =
        Snapshot(
          ..snapshot(single(), [answer(RunId(namespace_oid), "secret")]),
          access: AccessDenied,
        )
      let flow = script(snapshot(single(), [Unstarted]), loaded, new_subject())

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", AccessDenied))))
      |> or_fail_with(
        "Expected the operation to verify current access again after committing the report",
      )
    }),
    it("keep removal terminal without dispatching another child", fn() {
      // Arrange
      let flow = replay(snapshot(single(), [Recorded(RunId(nil), Removed)]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("review"))))
      |> or_fail_with(
        "Expected the operation to keep removal terminal without dispatching another child",
      )
    }),
    it("refuse incomplete history before starting any children", fn() {
      // Arrange
      let flow = replay(history([Unstarted]))

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to refuse incomplete history before starting any children",
      )
    }),
    it("refuse a repeated child identity before invoking any workers", fn() {
      // Arrange
      let flow =
        replay(history([Started(RunId(nil)), answer(RunId(nil), "done")]))

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to refuse a repeated child identity before invoking any workers",
      )
    }),
    it("refuse the parent as its own child", fn() {
      // Arrange
      let flow = replay(snapshot(single(), [Started(parent().run.id)]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse the parent as its own child",
      )
    }),
    it("reject a different child supplied for an existing admission", fn() {
      // Arrange
      let flow =
        script(
          snapshot(single(), [Started(RunId(nil))]),
          snapshot(single(), [Unstarted]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a different child supplied for an existing admission",
      )
    }),
    it("reject a report that names the parent instead of the child", fn() {
      // Arrange
      let flow = with_report(ready(), report(parent().run.id, "bad"))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a report that names the parent instead of the child",
      )
    }),
    it("reject another definition on a fresh report", fn() {
      // Arrange
      let flow =
        with_report(
          ready(),
          Report(RunId(nil), Ok(StoredOutput(parent().run.pin, encode("bad")))),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject another definition on a fresh report",
      )
    }),
    it("reject a committed result recorded under a replaced child", fn() {
      // Arrange
      let child = RunId(namespace_oid)
      let flow =
        script(
          snapshot(single(), [Started(child)]),
          snapshot(single(), [answer(RunId(nil), "bad")]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a committed result recorded under a replaced child",
      )
    }),
    it("detect a changed receipt when joining a sibling", fn() {
      // Arrange
      let before = history([answer(RunId(nil), "one"), Unstarted])
      let after =
        history([
          answer(RunId(nil), "changed"),
          answer(RunId(namespace_oid), "answer"),
        ])
      let flow = script(before, after, new_subject())

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to detect a changed receipt when joining a sibling",
      )
    }),
    it("require a durable result before reporting completion", fn() {
      // Arrange
      let flow =
        script(
          snapshot(single(), [Unstarted]),
          snapshot(single(), [Started(RunId(namespace_oid))]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowIncomplete("review"))))
      |> or_fail_with(
        "Expected the operation to require a durable result before reporting completion",
      )
    }),
    it("return a journal write error without issuing the call again", fn() {
      // Arrange
      let original = ready()
      let flow =
        Workflow(
          ..original,
          runner: Runner(..original.runner, save: fn(_, _, _) {
            Error(failure())
          }),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the operation to return a journal write error without issuing the call again",
      )
    }),
    it("return a runner failure without recording a fabricated result", fn() {
      // Arrange
      let base = ready()
      let flow =
        Workflow(
          ..base,
          runner: Runner(fn(_, _) { Error(failure()) }, fn(_, _, _) {
            panic as "unconfirmed report"
          }),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the operation to return a runner failure without recording a fabricated result",
      )
    }),
    it(
      "require the exact historical registration before reading the step",
      fn() {
        // Arrange
        let flow =
          Workflow(..ready(), load: fn(_, _) {
            panic as "read with incompatible definition"
          })
        let changed = text_definition(DefinitionVersion("missing"))

        // Act
        let actual = run_review(flow, binding(), changed, "draft")

        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            agent_error_to_dream_error(AgentError(
              None,
              None,
              DefinitionUnavailable,
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to require the exact historical registration before reading the step",
        )
      },
    ),
    it("require a known agent before evaluating the input codec", fn() {
      // Arrange
      let flow =
        Workflow(..ready(), load: fn(_, _) { panic as "unregistered read" })
      let other =
        agent(name: "missing")
        |> create_binding(reference: create_agent_ref(max))

      // Act
      let actual = run_review(flow, other, definition(), "draft")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to require a known agent before evaluating the input codec",
      )
    }),
  ])
}

fn binding() -> AgentBinding(String, String, String) {
  agent(name: "researcher")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(namespace_url))
}

fn child_pin() -> Pin {
  Pin(create_agent_ref(namespace_url), DefinitionVersion("research-v1"))
}

fn definition() -> Definition(String, String) {
  text_definition(child_pin().version)
}

fn parent() -> Parent {
  let run =
    Run(
      RunId(namespace_dns),
      RunVersion(nil),
      Automatic,
      SessionId(nil),
      SharedOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("writer-v1")),
      "studio",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("studio", "lee"), []),
    )
  let controls =
    ResolvedControls(
      Shape(depth(3), capacity(20), 10, CountExecuting),
      create_budget(RequestCap(4)),
      [],
    )
  Parent(run, TreeClaim(RunId(max), nil, 1), controls)
}

fn step(key: String) -> StepKey {
  let run = parent().run
  StepKey(run.organization, run.id, run.pin, key)
}

fn single() -> Plan {
  Plan(step("review"), child_pin(), [#(Single, encode("draft"))])
}

fn group(values: List(String)) -> Plan {
  Plan(
    step("research"),
    child_pin(),
    index_map(values, fn(value, index) { #(Parallel(index), encode(value)) }),
  )
}

fn encode(value: String) -> String {
  to_string(string(value))
}

fn snapshot(plan: Plan, progress: List(Progress)) -> Snapshot {
  let pin = plan.step.workflow
  Snapshot(
    plan,
    Authorized(WorkflowInvocation(pin.agent, pin.version, plan.step.key)),
    progress,
  )
}

fn answer(id: RunId, value: String) -> Progress {
  Recorded(id, Available(Ok(StoredOutput(child_pin(), encode(value)))))
}

fn report(child: RunId, body: String) -> Report {
  Report(child, Ok(StoredOutput(child_pin(), encode(body))))
}

fn failure() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    Some(RunId(namespace_oid)),
    Some("researcher"),
    OwnershipLost,
  ))
}

fn problem(cause: WorkflowFailure) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    Some(parent().run.id),
    None,
    WorkflowFailed(cause),
  ))
}

fn script(
  first: Snapshot,
  last: Snapshot,
  events: Subject(Fact),
) -> Workflow(String) {
  let queue = new_subject()
  send(queue, first)
  send(queue, last)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> validate_config
  Workflow(
    parent(),
    registry,
    fn(_, plan) {
      send(events, Loaded(plan))
      Ok(receive_forever(queue))
    },
    Runner(
      fn(_, call) {
        send(events, Ran(call))
        Ok(report(RunId(namespace_oid), "answer"))
      },
      fn(_, call, reply) {
        send(events, Saved(call, reply))
        Ok(Nil)
      },
    ),
    drive,
  )
}

fn drive(jobs: List(Work), run: fn(Work) -> Reply) -> Reply {
  try_fold(jobs, Nil, fn(_, job) { run(job) })
}

fn review(flow: Workflow(String)) -> Result(String, Error(AgentError)) {
  run_review(flow, binding(), definition(), "draft")
}

fn research(flow: Workflow(String)) -> Result(List(String), Error(AgentError)) {
  run_research(flow, binding(), definition(), ["same", "same"])
}

fn history(values: List(Progress)) -> Snapshot {
  snapshot(group(["same", "same"]), values)
}

fn collect(events: Subject(Fact), facts: List(Fact)) -> List(Fact) {
  case receive_forever(events) {
    End -> reverse(facts)
    next -> collect(events, [next, ..facts])
  }
}

fn observe(result: value, events: Subject(Fact)) -> #(value, List(Fact)) {
  send(events, End)
  #(result, collect(events, []))
}

fn forbidden(
  _parent: Parent,
  _call: Invocation,
) -> Result(Report, Error(AgentError)) {
  panic as "Attempted to start a completed or unauthorized step"
}

fn replay(snapshot: Snapshot) -> Workflow(String) {
  let flow = script(snapshot, snapshot, new_subject())
  Workflow(..flow, runner: Runner(..flow.runner, run: forbidden))
}

fn with_report(flow: Workflow(String), answer: Report) -> Workflow(String) {
  Workflow(..flow, runner: Runner(..flow.runner, run: fn(_, _) { Ok(answer) }))
}

fn ready() -> Workflow(String) {
  script(
    snapshot(single(), [Unstarted]),
    snapshot(single(), [answer(RunId(namespace_oid), "answer")]),
    new_subject(),
  )
}

fn run_pair() -> #(Result(List(String), Error(AgentError)), List(Fact)) {
  let events = new_subject()
  let gates = new_subject()
  let completed = new_subject()
  let first = history([Unstarted, Unstarted])
  let last =
    history([answer(RunId(nil), "first"), answer(RunId(namespace_oid), "last")])
  let base = script(first, last, events)
  let runner =
    Runner(
      fn(_, call) {
        let gate = new_subject()
        send(gates, #(call.position, gate))
        Ok(receive_forever(gate))
      },
      base.runner.save,
    )
  let schedule = fn(jobs: List(Work), run: fn(Work) -> Reply) {
    let assert [left, right] = jobs
    let _left = spawn(fn() { send(completed, run(left)) })
    let _right = spawn(fn() { send(completed, run(right)) })
    let first_gate = receive_forever(gates)
    let second_gate = receive_forever(gates)
    let assert #(#(Parallel(0), a), #(Parallel(1), b)) = case first_gate.0 {
      Parallel(0) -> #(first_gate, second_gate)
      _ -> #(second_gate, first_gate)
    }
    send(b, report(RunId(namespace_oid), "last"))
    use Nil <- try(receive_forever(completed))
    send(a, report(RunId(nil), "first"))
    receive_forever(completed)
  }
  observe(research(Workflow(..base, runner:, schedule:)), events)
}

fn count_agent() -> AgentBinding(String, String, Int) {
  agent(name: "count")
  |> model(Model("example", "local", ModelOptions([])))
  |> output(integer_schema())
  |> create_binding(reference: create_agent_ref(namespace_oid))
}

fn report_agent() -> AgentBinding(String, Int, String) {
  agent(name: "describe")
  |> model(Model("example", "local", ModelOptions([])))
  |> input(int_to_string)
  |> create_binding(reference: create_agent_ref(namespace_url))
}

fn measure() -> Definition(String, Int) {
  Definition(
    DefinitionVersion("measure-v1"),
    Codec(string, decode.string),
    Codec(int, decode.int),
  )
}

fn describe_count() -> Definition(Int, String) {
  Definition(
    DefinitionVersion("describe-v1"),
    Codec(int, decode.int),
    Codec(string, decode.string),
  )
}

fn summary() -> Agent(String, String, String) {
  typed_stages(count_agent(), measure(), report_agent(), describe_count())
}

fn stage_config(root: Agent(String, String, String)) -> Config(String) {
  let lead = create_binding(root, reference: parent().run.pin.agent)
  create_config()
  |> add_provider(adapter())
  |> add_agent(lead, definition: text_definition(parent().run.pin.version))
  |> add_agent(count_agent(), definition: measure())
}

fn stage_registry(root: Agent(String, String, String)) -> Registry(String) {
  let assert Ok(registry) =
    stage_config(root)
    |> add_agent(report_agent(), definition: describe_count())
    |> validate_config
  registry
}

fn restore(registry: Registry(String)) -> State(String, StoredOutput) {
  let assert Ok(state) =
    restore_state(
      StoredInput(parent().run.pin, encode("draft")),
      registry,
      reference: uuid_to_string(namespace_dns),
    )
  state
}

fn first_stage() -> Plan {
  Plan(step("1"), Pin(create_agent_ref(namespace_oid), measure().version), [
    #(Stage, encode("draft")),
  ])
}

fn second_stage() -> Plan {
  Plan(
    step("2"),
    Pin(create_agent_ref(namespace_url), describe_count().version),
    [#(Stage, "5")],
  )
}

fn stage_snapshot(plan: Plan, progress: Progress) -> Snapshot {
  let pin = plan.step.workflow
  Snapshot(
    plan,
    Authorized(StageInvocation(pin.agent, pin.version, plan.step.key)),
    [progress],
  )
}

fn completed_stage(plan: Plan, child: RunId, body: String) -> Snapshot {
  stage_snapshot(
    plan,
    Recorded(child, Available(Ok(StoredOutput(plan.agent, body)))),
  )
}

fn stage_flow(
  history: List(Snapshot),
  events: Subject(Fact),
) -> Workflow(String) {
  let queue = new_subject()
  each(history, fn(item) { send(queue, item) })
  send(queue, stage_snapshot(single(), Unstarted))
  Workflow(
    parent(),
    stage_registry(summary()),
    fn(_, plan) {
      send(events, Loaded(plan))
      Ok(receive_forever(queue))
    },
    Runner(
      fn(owner, call) {
        send(events, Dispatched(owner, call))
        execute_stage(call)
      },
      fn(owner, call, answer) {
        send(events, Committed(owner, call, answer))
        Ok(Nil)
      },
    ),
    fn(_, _) { panic as "Sequential work reached the scheduler" },
  )
}

fn execute_stage(call: Invocation) -> Result(Report, Error(AgentError)) {
  case call {
    Begin(step, Stage, input) if step.key == "1" ->
      Ok(Report(RunId(namespace_oid), Ok(StoredOutput(input.pin, "5"))))
    Begin(_, Stage, _) -> Error(failure())
    Continue(_, Stage, input, child) ->
      Ok(Report(child, Ok(StoredOutput(input.pin, encode("five")))))
    _ -> panic as "Unexpected workflow position"
  }
}

fn sequence(
  flow: Workflow(String),
) -> Result(PlanResult(StoredOutput), Error(AgentError)) {
  use second <- try(advance_stage(restore(flow.registry), flow))
  use done <- try(advance_stage(second, flow))
  get_plan(done)
}

fn invalid_registration() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, DefinitionUnavailable))
}

fn stage_reply(
  state: State(String, output),
  value: Json,
) -> Result(State(String, output), Error(AgentError)) {
  let assert Ok(NeedStage(request)) = get_plan(state)
  let work = get_request_input(request)
  let reply = StageResult(work.definition, work.key, value)
  apply_reply(state, create_reply(request, result: Ok(reply)))
}

fn model_then_stage() -> Agent(String, String, String) {
  agent(name: "draft")
  |> model(Model("example", "local", ModelOptions([])))
  |> output(integer_schema())
  |> add_stage(report_agent(), definition: describe_count())
}

fn read_model(
  state: State(String, value),
) -> Result(State(String, value), Error(AgentError)) {
  let assert Ok(NeedModel(request)) = get_plan(state)
  let answer =
    create_text_reply(
      "5",
      message_id: "response",
      usage: Usage(1, 2, 0, 0, 1, 0),
    )
  apply_reply(state, create_reply(request, result: Ok(answer)))
}

fn classifier() -> AgentBinding(String, String, Desk) {
  agent(name: "classifier")
  |> model(Model("example", "local", ModelOptions([])))
  |> output(enum_schema(#("billing", Billing), [#("returns", Returns)]))
  |> create_binding(reference: create_agent_ref(namespace_oid))
}

fn desk_codec() -> Definition(String, Desk) {
  Definition(
    DefinitionVersion("router-v1"),
    Codec(string, decode.string),
    Codec(encode_desk, map(decode.string, decode_desk)),
  )
}

fn encode_desk(desk: Desk) -> Json {
  case desk {
    Billing -> string("billing")
    Returns -> string("returns")
    Unknown -> string("unknown")
  }
}

fn decode_desk(value: String) -> Desk {
  case value {
    "billing" -> Billing
    "returns" -> Returns
    _ -> Unknown
  }
}

fn billing() -> AgentBinding(String, String, String) {
  agent(name: "billing")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(max))
}

fn envelope(value: String) -> Json {
  object([#("ticket", string(value))])
}

fn desk_definition() -> Definition(String, String) {
  let codec = Codec(envelope, field("ticket", decode.string, success))
  Definition(DefinitionVersion("desk-v1"), codec, codec)
}

fn select(desk: Desk) -> Branch(String, String, String) {
  case desk {
    Billing -> Branch(billing(), desk_definition())
    Returns -> Branch(binding(), definition())
    Unknown -> panic as "Undeclared choices cannot select a branch"
  }
}

fn route() -> Agent(String, String, String) {
  let assert Ok(root) = routed_stage(classifier(), desk_codec(), select)
  root
}

fn front_desk() -> Config(String) {
  create_config()
  |> add_provider(adapter())
  |> add_agent(
    create_binding(route(), reference: parent().run.pin.agent),
    definition: text_definition(parent().run.pin.version),
  )
  |> add_agent(classifier(), definition: desk_codec())
  |> add_agent(billing(), definition: desk_definition())
}

fn route_flow(
  records: List(Snapshot),
  events: Subject(Fact),
) -> Workflow(String) {
  let assert Ok(registry) =
    front_desk()
    |> add_agent(binding(), definition: definition())
    |> validate_config
  let initial = stage_flow(records, events)
  Workflow(..initial, registry:)
}

fn classification() -> Plan {
  Plan(
    step("1/choice"),
    Pin(create_agent_ref(namespace_oid), desk_codec().version),
    [#(Stage, encode("draft"))],
  )
}

fn selected() -> Plan {
  let classifier = classification()
  let target = Pin(create_agent_ref(max), desk_definition().version)
  Plan(step("1"), target, [
    #(
      Routed(classifier.agent, classifier.step.key),
      to_string(envelope("draft")),
    ),
  ])
}

fn classified() -> Snapshot {
  completed_stage(classification(), RunId(namespace_oid), encode("billing"))
}

fn routed_call() -> Invocation {
  let plan = selected()
  let assert [#(position, body)] = plan.inputs
  Begin(plan.step, position, StoredInput(plan.agent, body))
}

fn witnessed(plan: StepPlan, fact: StepFact) -> StepSnapshot {
  let key = plan.step
  let pin = key.workflow
  StepSnapshot(
    plan,
    Authorized(WorkflowInvocation(pin.agent, pin.version, key.key)),
    Some(Available(fact)),
  )
}

fn saved_observation(snapshot: StepSnapshot) -> StepJournal {
  StepJournal(parent(), fn(_, _) { Ok(snapshot) }, fn(_, _) {
    panic as "Repeated a recorded or denied step"
  })
}

fn journal(plan: StepPlan, fact: StepFact) -> StepJournal {
  saved_observation(witnessed(plan, fact))
}

fn new_operation(
  initial: StepSnapshot,
  following: StepSnapshot,
  events: Subject(Fact),
) -> StepJournal {
  let queue = new_subject()
  send(queue, initial)
  send(queue, following)
  StepJournal(
    parent(),
    fn(_, plan) {
      send(events, Inspected(plan))
      Ok(receive_forever(queue))
    },
    fn(owner, plan) {
      send(events, Admitted(owner, plan))
      Ok(Nil)
    },
  )
}

fn delay_plan() -> StepPlan {
  StepPlan(step("follow-up"), Delay(seconds(15)))
}

fn desk_question() -> Question {
  OpenUrlQuestion("Check the order", "https://example.test/order")
}

fn owner_plan() -> StepPlan {
  StepPlan(step("owner"), QuestionFor(desk_question(), anyone()))
}

fn refund() -> ToolAction {
  ToolAction(
    create_tool_ref(namespace_url),
    Effect(ActionRef(nil), ActionRevision(max)),
    string("refund"),
    None,
  )
}

fn write_plan() -> StepPlan {
  StepPlan(step("write"), InvokeTool(refund()))
}

fn committed_result() -> ToolResult {
  ToolResult("provider-call", "refund", [ResultText("receipt")], Succeeded)
}

fn writer() -> Writer {
  Writer(
    "studio",
    RunId(nil),
    SessionId(max),
    Pin(create_agent_ref(namespace_dns), DefinitionVersion("writer-v1")),
  )
}

fn review_plan() -> Plan {
  Plan(step("review/round-1"), child_pin(), [
    #(Reviewing(writer()), encode("draft")),
  ])
}

fn is_accepted(verdict: String) -> Bool {
  verdict == "answer"
}

fn saved_review(verdict: String) -> ReviewRound(String, String) {
  let flow =
    replay(snapshot(review_plan(), [answer(RunId(namespace_oid), verdict)]))
  let assert Ok(round) =
    review_round(flow, binding(), definition(), writer(), "draft", is_accepted)
  round
}

fn saved_feedback(round: ReviewRound(String, String)) -> FeedbackReceipt {
  let assert ReturnFeedback(key) = round.action
  FeedbackReceipt(round.step, round.writer, key, 2)
}

fn forbidden_feedback(
  _round: ReviewRound(String, String),
) -> Result(FeedbackReceipt, Error(AgentError)) {
  panic as "Unexpected feedback transaction"
}

fn revised_review() -> ReviewRound(String, String) {
  let original = writer()
  ReviewRound(
    step("review/round-2"),
    Writer(..original, run: RunId(max)),
    "revised draft",
    RunId(namespace_url),
    "answer",
    DraftAccepted,
  )
}

fn rejected_revision() -> ReviewRound(String, String) {
  let revision = revised_review()
  let source = InputSource("workflow_review", uuid_to_string(namespace_url))
  let key = InputKey("studio", revision.writer.session, source)
  ReviewRound(..revision, verdict: "more evidence", action: ReturnFeedback(key))
}

fn committed_review() -> ReviewRecord(String, String) {
  let original = saved_review("cite evidence")
  let writer = Writer(..original.writer, pin: child_pin())
  let round = ReviewRound(..original, writer: writer)
  ReviewRecord(round, Some(saved_feedback(round)))
}

fn revision_plan() -> Plan {
  let record = committed_review()
  let assert Some(receipt) = record.receipt
  Plan(step("writer/round-2"), child_pin(), [
    #(Revising(receipt), encode(record.round.verdict)),
  ])
}

fn review_workflow(
  flow: Workflow(String),
  text: String,
) -> Result(String, Error(AgentError)) {
  run_review(flow, binding(), definition(), text)
}

fn unexpected_workflow(
  _flow: Workflow(String),
  _text: String,
) -> Result(String, Error(AgentError)) {
  panic as "Unexpected workflow selection"
}

fn checked_workflow(
  flow: Workflow(String),
  text: String,
) -> Result(String, Error(AgentError)) {
  let assert True = flow.parent == parent()
  Ok(text)
}

fn unexpected_stop(_: Parent, _: GroupStop) -> Reply {
  panic as "Unexpected cancellation"
}

fn check_pin() -> Pin {
  Pin(create_agent_ref(namespace_oid), DefinitionVersion("quality-v2"))
}

fn checker() -> AgentBinding(String, String, String) {
  agent(name: "quality")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: check_pin().agent)
}

fn checks_list() {
  [
    #(binding(), definition()),
    #(checker(), text_definition(check_pin().version)),
  ]
}

fn checks(progress: List(Progress)) -> Snapshot {
  snapshot(
    Plan(step("checks"), parent().run.pin, [
      #(Assigned(0, child_pin()), encode("draft")),
      #(Assigned(1, check_pin()), encode("draft")),
    ]),
    progress,
  )
}

fn team(flow: Workflow(String)) -> Workflow(String) {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> add_agent(checker(), definition: text_definition(check_pin().version))
    |> validate_config
  Workflow(..flow, registry:)
}

fn publishing_model() -> Agent(String, String, Int) {
  publish_count(Model("example", "local", ModelOptions([])), count_topic())
}

fn count_topic() {
  topic(
    name: "numbers",
    version: DefinitionVersion("v1"),
    schema: integer_schema(),
    to_json: int,
  )
}

fn publishing() -> Agent(String, String, String) {
  agent(name: "summary")
  |> add_stage(count_agent(), definition: measure())
  |> add_publication(to: count_topic())
  |> add_stage(report_agent(), definition: describe_count())
}

fn partial_checks(policy, progress) {
  snapshot(
    Plan(step("checks"), parent().run.pin, [
      #(Partial(0, child_pin(), policy), encode("draft")),
      #(Partial(1, check_pin(), policy), encode("draft")),
    ]),
    progress,
  )
}

fn second_definition() {
  Definition(..desk_definition(), version: check_pin().version)
}

fn parallel_root(rule) {
  let assert Ok(root) =
    parallel_checks(
      [#(binding(), definition()), #(checker(), second_definition())],
      rule,
    )
  root
}

fn group_codec() {
  Definition(
    parent().run.pin.version,
    definition().input,
    Codec(array(_, string), decode.list(decode.string)),
  )
}

fn local_checks(rule) {
  create_state(parallel_root(rule), input: "draft", reference: "local")
}

fn first_answer(result) {
  BranchAnswer(0, child_pin().agent, child_pin().version, result)
}

fn last_answer(result) {
  BranchAnswer(1, check_pin().agent, check_pin().version, result)
}

fn submit_checks(state, answers) {
  let assert Ok(NeedParallel(request)) = get_plan(state)
  apply_reply(state, create_reply(request, result: Ok(answers)))
}

fn second_success() {
  Recorded(
    RunId(namespace_oid),
    Available(Ok(StoredOutput(check_pin(), to_string(envelope("second"))))),
  )
}

fn parallel_plan(rule) {
  let slot = fn(index, pin) {
    case rule {
      AllRequired -> Assigned(index, pin)
      PartialSuccess(policy) -> Partial(index, pin, policy)
    }
  }
  Plan(step("1"), parent().run.pin, [
    #(slot(0, child_pin()), encode("draft")),
    #(slot(1, check_pin()), to_string(envelope("draft"))),
  ])
}

fn parallel_flow(rule, progress) {
  let root =
    create_binding(parallel_root(rule), reference: parent().run.pin.agent)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> add_agent(checker(), definition: second_definition())
    |> add_agent(root, definition: group_codec())
    |> validate_config
  Workflow(..replay(snapshot(parallel_plan(rule), progress)), registry:)
}

fn mapped_registry() -> Registry(String) {
  let root =
    create_binding(
      check_items(binding(), definition()),
      reference: parent().run.pin.agent,
    )
  let list = group_codec().output
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> add_agent(
      root,
      definition: Definition(parent().run.pin.version, list, list),
    )
    |> validate_config
  registry
}

fn mapped_plan(inputs: List(String)) -> Plan {
  Plan(
    step("1"),
    parent().run.pin,
    index_map(inputs, fn(value, index) {
      #(Assigned(index, child_pin()), encode(value))
    }),
  )
}

fn mapped_state(
  inputs: List(String),
  registry: Registry(String),
) -> State(String, StoredOutput) {
  let assert Ok(state) =
    restore_state(
      StoredInput(parent().run.pin, to_string(array(inputs, string))),
      registry,
      reference: uuid_to_string(namespace_dns),
    )
  state
}

fn run_mapped_item(
  _parent: Parent,
  call: Invocation,
) -> Result(Report, Error(AgentError)) {
  case call {
    Begin(_, Assigned(1, _), _) -> Ok(report(RunId(max), "S"))
    Begin(_, Assigned(0, _), _) -> Ok(report(RunId(nil), "N"))
    _ -> panic as "Unexpected item"
  }
}

fn ballot_codec() {
  let decoder = {
    use desk <- field("desk", decode.string)
    use reason <- field("reason", decode.string)
    success(Ballot(decode_desk(desk), reason))
  }
  Definition(
    child_pin().version,
    definition().input,
    Codec(write_ballot, decoder),
  )
}

fn write_ballot(vote: Ballot(Desk, String)) {
  object([#("desk", encode_desk(vote.choice)), #("reason", string(vote.reason))])
}

fn member() {
  let schema =
    enum_schema(#("invoice", Ballot(Billing, "invoice")), [
      #("return", Ballot(Returns, "return")),
    ])
  let worker =
    agent(name: "member")
    |> model(Model("example", "local", ModelOptions([])))
    |> output(schema)
    |> create_binding(reference: child_pin().agent)
  #(worker, ballot_codec())
}

fn vote_answer(index, choice) {
  BranchAnswer(
    index,
    child_pin().agent,
    child_pin().version,
    Ok(write_ballot(Ballot(choice, int_to_string(index)))),
  )
}

fn panel(veto) {
  elect(Voters(member(), [member(), member()]), veto, Unknown)
}

fn local_vote(root, answers) {
  let state = create_state(root, input: "draft", reference: "here")
  use done <- try(submit_checks(state, answers))
  get_plan(done)
}

fn election_plan() {
  Plan(
    step("1"),
    parent().run.pin,
    index_map(["draft", "draft", "draft"], fn(item, index) {
      #(Assigned(index, child_pin()), encode(item))
    }),
  )
}

fn cast(id, choice) {
  Recorded(
    id,
    Available(
      Ok(StoredOutput(
        child_pin(),
        to_string(write_ballot(Ballot(choice, "because"))),
      )),
    ),
  )
}

fn vote_registry(veto) {
  let #(worker, codec) = member()
  let parent_codec =
    Definition(
      parent().run.pin.version,
      definition().input,
      desk_codec().output,
    )
  let root = create_binding(panel(veto), reference: parent().run.pin.agent)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(worker, definition: codec)
    |> add_agent(root, definition: parent_codec)
    |> validate_config
  registry
}

fn election(veto, progress) {
  Workflow(
    ..replay(snapshot(election_plan(), progress)),
    registry: vote_registry(veto),
  )
}

fn count_saved(flow: Workflow(String), order) {
  use done <- try(
    advance_vote(restore(flow.registry), flow, fn(_, _) { Ok(order) }),
  )
  get_plan(done)
}

fn waiting_for_voter(first, second) {
  let flow =
    election([], [cast(first, Billing), cast(second, Returns), Unstarted])
  Workflow(..flow, schedule: fn(_, _) { Ok(Nil) })
}

fn original_draft() {
  Revision(committed_review().round.writer, "draft")
}

fn later_record(verdict: String) {
  let original = revised_review()
  let writer = Writer(..original.writer, pin: child_pin())
  let action = case is_accepted(verdict) {
    True -> DraftAccepted
    False -> rejected_revision().action
  }
  ReviewRecord(ReviewRound(..original, writer:, verdict:, action:), None)
}

fn check_rounds(flow, original, rounds, journal) {
  let target = Branch(binding(), definition())
  review_drafts(flow, original, target, target, is_accepted, rounds, journal)
}

fn private_journal() {
  FeedbackJournal(fn(_, _) { Ok(None) }, fn(_, round) {
    forbidden_feedback(round)
  })
}

fn recovered_journal() {
  FeedbackJournal(
    ..private_journal(),
    load: fn(_, round: ReviewRound(String, String)) {
      case round.step.key {
        "review/round-1" -> Ok(committed_review().receipt)
        _ -> Ok(None)
      }
    },
  )
}

fn review_after_restart(verdict, revised_id, events) {
  let first = committed_review().round
  let second = later_record(verdict).round
  let base = replay(snapshot(single(), []))
  Workflow(..base, load: fn(_, plan) {
    send(events, Loaded(plan))
    review_snapshot(plan.step.key, first, second, revised_id)
  })
}

fn fresh_review(events) {
  let base = ready()
  let saved = new_subject()
  send(saved, Unstarted)
  send(saved, answer(RunId(namespace_oid), "cite evidence"))
  send(saved, Unstarted)
  send(saved, answer(RunId(max), "revised draft"))
  send(saved, Unstarted)
  send(saved, answer(RunId(namespace_url), "answer"))
  let runner =
    Runner(
      fn(_, call) {
        send(events, Ran(call))
        review_report(call.step.key)
      },
      fn(_, _, _) { Ok(Nil) },
    )
  Workflow(..base, runner:, load: fn(_, plan) {
    Ok(snapshot(plan, [receive_forever(saved)]))
  })
}

fn admit_once(events) {
  FeedbackJournal(..private_journal(), commit: fn(parent, round) {
    send(events, AdmittedFeedback(parent, round))
    Ok(saved_feedback(round))
  })
}

fn review_dispatches() {
  let first = committed_review()
  let last = later_record("answer").round
  let assert Some(receipt) = first.receipt
  [
    Ran(Begin(
      first.round.step,
      Reviewing(first.round.writer),
      StoredInput(child_pin(), encode(first.round.draft)),
    )),
    AdmittedFeedback(parent(), first.round),
    Ran(Begin(
      step("writer/round-2"),
      Revising(receipt),
      StoredInput(child_pin(), encode(first.round.verdict)),
    )),
    Ran(Begin(
      last.step,
      Reviewing(last.writer),
      StoredInput(child_pin(), encode(last.draft)),
    )),
  ]
}

fn recycled_writer(base: Workflow(String), parent, plan: Plan) {
  case plan.step.key {
    "writer/round-3" -> Ok(snapshot(plan, [answer(RunId(nil), "old")]))
    _ -> base.load(parent, plan)
  }
}

fn review_snapshot(
  key,
  first: ReviewRound(String, String),
  second: ReviewRound(String, String),
  revised_id,
) {
  case key {
    "review/round-1" ->
      Ok(
        snapshot(
          Plan(first.step, child_pin(), [
            #(Reviewing(first.writer), encode(first.draft)),
          ]),
          [answer(first.reviewer, first.verdict)],
        ),
      )
    "writer/round-2" ->
      Ok(snapshot(revision_plan(), [answer(revised_id, second.draft)]))
    "review/round-2" ->
      Ok(
        snapshot(
          Plan(second.step, child_pin(), [
            #(Reviewing(second.writer), encode(second.draft)),
          ]),
          [answer(second.reviewer, second.verdict)],
        ),
      )
    _ -> panic as "Unexpected review beyond the last verdict"
  }
}

fn review_report(key) {
  case key {
    "review/round-1" -> Ok(report(RunId(namespace_oid), "cite evidence"))
    "writer/round-2" -> Ok(report(RunId(max), "revised draft"))
    "review/round-2" -> Ok(report(RunId(namespace_url), "answer"))
    _ -> panic as "Unexpected review dispatch"
  }
}

fn rejected_history() {
  [committed_review(), later_record("more evidence")]
}

fn decision_step() {
  step("review/round-2/decision")
}

fn review_request() {
  ReviewRequest(
    decision_step(),
    child_pin(),
    role("editor"),
    rejected_history(),
  )
}

fn open_review() {
  let key = decision_step()
  let pin = key.workflow
  ReviewSnapshot(
    Authorized(WorkflowInvocation(pin.agent, pin.version, key.key)),
    Decision(
      DecisionId(max),
      DecisionVersion(nil),
      "studio",
      None,
      None,
      Available(review_request()),
    ),
    None,
  )
}

fn with_review_reply(answer) {
  let pending = open_review()
  ReviewSnapshot(
    ..pending,
    reply: Some(ReviewReply(
      pending.decision.id,
      pending.decision.version,
      answer,
    )),
  )
}

fn read_boundary(result, journal) {
  let branch = Branch(binding(), definition())
  let assert Ok(stage) =
    create_revision_stage(
      branch,
      reviewer: branch,
      accepted: is_accepted,
      rounds: 2,
    )
  decide_draft(
    replay(snapshot(single(), [])),
    stage,
    result,
    role("editor"),
    journal,
  )
}

fn open_boundary(saved) {
  read_boundary(
    ReviewBoundary(rejected_history()),
    ReviewJournal(fn(_, _) { Ok(saved) }),
  )
}

fn changed_boundary() {
  Error(problem(WorkflowChanged(decision_step().key)))
}

fn has_sampled_work(actual: Result(List(Int), Error(AgentError))) -> Bool {
  case actual {
    Error(Failed(
      _,
      AgentError(None, None, WorkflowFailed(ScriptFailed(ReductionLimit(used)))),
    )) -> used >= 5_000_000
    _ -> False
  }
}

fn run_host(source: String) {
  run_host_steps(source, script_journal())
}

fn run_host_steps(source, journal) {
  let assert Ok(budget) =
    create_script_budget(
      duration: milliseconds(2000),
      reductions: 1_000_000_000,
      interval: milliseconds(1),
      heap_words: 100_000,
      string_bytes: 1024,
    )
  run_script_with_journal(
    source,
    key: "demo",
    journal:,
    budget:,
    decoder: decode_list(decode_text),
    evidence: None,
  )
}

fn script_journal() -> ScriptJournal(String) {
  let steps =
    StepJournal(parent(), fn(_, plan) { Ok(script_snapshot(plan)) }, fn(_, _) {
      panic as "Repeated host call"
    })
  let helpers =
    from_list([
      #(
        "r",
        create_script_helper(
          binding(),
          definition: definition(),
          present: script_text,
        ),
      ),
      #(
        "old",
        create_script_helper(
          binding(),
          definition: text_definition(DefinitionVersion("old")),
          present: script_text,
        ),
      ),
    ])
  ScriptJournal(steps, mapped_registry(), helpers, start_script_child)
}

fn script_snapshot(plan: StepPlan) {
  case plan.step.key {
    "demo/lua/3" ->
      witnessed(StepPlan(step("demo/lua/3"), RecordNote("ok")), NoteRecorded)
    "demo/lua/4" ->
      witnessed(
        StepPlan(step("demo/lua/4"), ReadTime),
        ObservedTime(from_unix_seconds(7)),
      )
    _ -> witnessed(plan, ObservedRandom(<<>>))
  }
}

fn start_script_child(owner, key, dispatch, reply) {
  let assert True = owner == parent()
  let pin = child_pin()
  case dispatch {
    AssignGroup(children) -> {
      let assert True = key == step("demo/lua/1")
      let assert True =
        children
        == [ScriptAssignment("r", pin, "a"), ScriptAssignment("r", pin, "b")]
      Ok(spawn(fn() { reply(Ok([script_body("A"), script_body("B")])) }))
    }
    AssignOne(child) -> start_script_single(key, child, reply)
  }
}

fn start_script_single(key, child: ScriptAssignment, reply) {
  case child.message {
    "a" -> start_script_answer(key, reply)
    "gone" -> Ok(spawn(fn() { Nil }))
    "missing" -> Ok(spawn(fn() { reply(Ok([])) }))
    "failed" -> Ok(spawn(fn() { reply(Error(Nil)) }))
    "big" ->
      Ok(
        spawn(fn() { reply(Ok([script_body(gleam_string_repeat("x", 1025))])) }),
      )
    "self" -> Ok(self())
    _ -> Error(Nil)
  }
}

fn start_script_answer(key, reply) {
  let assert True = key == step("demo/lua/2")
  Ok(spawn(fn() { reply(Ok([script_body("A")])) }))
}

fn lua_access(key) {
  let pin = parent().run.pin
  Authorized(WorkflowInvocation(pin.agent, pin.version, key))
}

fn saved_child() {
  ScriptAssignment("r", child_pin(), "a")
}

fn lua_definition(source) {
  ScriptDefinition(DefinitionVersion("script-v1"), source)
}

fn lua_history(source, facts) {
  ScriptHistory(
    step("demo"),
    Available(lua_definition(source)),
    lua_access("demo"),
    index_map(facts, create_lua_record),
  )
}

fn create_lua_record(fact, index) {
  let key = "demo/lua/" <> int_to_string(index + 1)
  ScriptRecord(step(key), lua_access(key), Available(fact))
}

fn run_lua_replay(definition: ScriptDefinition, history: ScriptHistory) {
  let assert Ok(budget) =
    create_script_budget(
      duration: milliseconds(2000),
      reductions: 1_000_000_000,
      interval: milliseconds(1),
      heap_words: 100_000,
      string_bytes: 1024,
    )
  run_script_replay(
    definition,
    key: "demo",
    load: fn(_, _) { Ok(history) },
    journal: script_journal(),
    budget:,
    decoder: decode_list(decode_text),
    evidence: None,
  )
}

fn script_text(value: String) {
  value
}

fn script_body(value) {
  StoredOutput(child_pin(), encode(value))
}

fn desk_journal() {
  let assert Ok(registry) =
    front_desk()
    |> add_agent(binding(), definition: definition())
    |> validate_config
  let helper =
    create_script_helper(
      classifier(),
      definition: desk_codec(),
      present: format_desk,
    )
  ScriptJournal(
    ..script_journal(),
    registry:,
    helpers: from_list([#("classify", helper)]),
    start: start_desk,
  )
}

fn format_desk(value) {
  case value {
    Billing -> "accounts"
    Returns -> "service"
    Unknown -> panic as "unexpected"
  }
}

fn start_desk(_, key, dispatch, reply) {
  let pin = Pin(create_agent_ref(namespace_oid), desk_codec().version)
  let reports = get_reports(dispatch, key, pin)
  Ok(spawn(fn() { reply(Ok(reports)) }))
}

fn get_reports(dispatch, key, pin) {
  case dispatch {
    AssignOne(child) -> get_desk_answer(child, key, pin)
    AssignGroup(_) -> get_desk_group(key, pin)
  }
}

fn get_desk_answer(child: ScriptAssignment, key, pin) {
  let assert True = key == step("demo/lua/1")
  get_desk_report(child.message, pin)
}

fn get_desk_report(message, pin) {
  case message {
    "mismatch" -> [script_body("billing")]
    "malformed" -> [StoredOutput(pin, "")]
    _ -> [StoredOutput(pin, encode("billing"))]
  }
}

fn get_desk_group(key, pin) {
  let assert True = key == step("demo/lua/2")
  [StoredOutput(pin, encode("billing")), StoredOutput(pin, encode("returns"))]
}

fn get_versioned_routes(wire, latest) {
  let channel = create_text_topic(name: "reports", version: wire)
  let pin = parent().run.pin
  let original =
    create_binding(route(), reference: pin.agent)
    |> add_subscription(to: channel)
  let active =
    agent(name: "current")
    |> model(Model("example", "local", ModelOptions([])))
    |> create_binding(reference: pin.agent)
    |> add_subscription(to: channel)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_historical_agent(original, definition: text_definition(pin.version))
    |> add_historical_agent(classifier(), definition: desk_codec())
    |> add_historical_agent(billing(), definition: desk_definition())
    |> add_agent(binding(), definition: definition())
    |> add_agent(active, definition: text_definition(latest))
    |> add_agent(billing(), definition: text_definition(latest))
    |> validate_config
  registry
}

@external(erlang, "dream_agent_model_step_fixture", "serialize")
fn fixture_key(plan: Plan) -> String

fn resume_parallel(rule, exchange) {
  let plan = parallel_plan(rule)
  let value = exchange(fixture_key(plan) <> " second")
  let saved =
    Recorded(
      RunId(nil),
      Available(Ok(StoredOutput(check_pin(), to_string(envelope(value))))),
    )
  let child = RunId(namespace_oid)
  let events = new_subject()
  let flow =
    Workflow(
      ..script(
        snapshot(plan, [Started(child), saved]),
        snapshot(plan, [answer(child, "answer"), saved]),
        events,
      ),
      registry: parallel_flow(rule, [Unstarted, saved]).registry,
    )
  let assert Ok(done) =
    advance_checks(restore(flow.registry), flow, unexpected_stop)
  let assert #(
    Ok(Produced(StoredOutput(_, "[\"answer\",\"second\"]"))),
    [Loaded(_), Ran(Continue(_, _, _, found)), Saved(_, _), Loaded(_)],
  ) = observe(get_plan(done), events)
  let assert True = found == child
  Nil
}

fn resume_items(exchange) {
  let inputs = ["same", "same", "same"]
  let plan = mapped_plan(inputs)
  let first = answer(RunId(nil), exchange(fixture_key(plan) <> " first"))
  let last = answer(RunId(max), exchange(fixture_key(plan) <> " last"))
  let child = RunId(namespace_oid)
  let events = new_subject()
  let flow =
    Workflow(
      ..script(
        snapshot(plan, [first, Started(child), last]),
        snapshot(plan, [first, answer(child, "answer"), last]),
        events,
      ),
      registry: mapped_registry(),
    )
  let assert Ok(done) =
    advance_checks(mapped_state(inputs, flow.registry), flow, unexpected_stop)
  let assert #(
    Ok(Produced(StoredOutput(_, "[\"first\",\"answer\",\"last\"]"))),
    [
      Loaded(_),
      Ran(Continue(_, Assigned(1, _), _, found)),
      Saved(_, _),
      Loaded(_),
    ],
  ) = observe(get_plan(done), events)
  let assert True = found == child
  Nil
}

fn resume_ballots(exchange) {
  let key = fixture_key(election_plan())
  let ids = [RunId(nil), RunId(max), RunId(namespace_oid)]
  let progress =
    index_map(ids, fn(id, index) {
      let ballot = exchange(key <> " " <> to_string(int(index)))
      cast(id, read_ballot(ballot))
    })
  let assert Ok(Produced(StoredOutput(_, "\"billing\""))) =
    count_saved(election([], progress), ids)
  Nil
}

fn read_ballot(ballot) {
  case ballot {
    "billing" -> Billing
    "returns" -> Returns
    _ -> panic as "Unknown ballot"
  }
}
