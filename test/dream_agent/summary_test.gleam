//// Reach summaries only through the public history and model interfaces.

import dream_access.{
  type AudienceAccess, Actor, ForPerson, Principal, allow, authorize_audience,
  permission, role, rules,
}
import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/history.{
  type Entry, type History, type Selection, type Source, Derived, Exchange,
  Input, Original, Reply, Selection, Source, Sourced, Text, get_entries,
  get_messages, load_history,
}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/limit.{ReportedSpend}
import dream_agent/message.{
  AssistantText, Notice, Reasoning, ResultText, Succeeded, ToolUse, UserMessage,
  UserText, create_provider_data,
}
import dream_agent/mock_model.{Closed, Exchange as Scripted, create_text_reply}
import dream_agent/outcome.{BudgetNotSet, HistoryDenied}
import dream_agent/provider.{
  type BudgetEntry, type ModelReceipt, type ModelResponse, Admission,
  BudgetEntry, BudgetRefused, MediumEffort, ModelReceipt, ModelReceived,
  ModelRequest, ModelResponse, NoCache, OutputTokensReached, Recorded,
  Unreconciled,
}
import dream_agent/summary.{
  type BeforeCompaction, type SummaryRequest, type SummaryResult,
  type SummaryWrite, Compact, CompactKeeping, SkipCompaction, SkippedSummary,
  StoredSummary, SummaryDriver, SummaryRequest, SummaryWrite, UnsettledSummary,
  UnstoredSummary, UnusableSummary,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error, Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil, v5}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{object, string}
import gleam/list.{append, filter, reverse}
import gleam/option.{None}
import gleam/set.{from_list}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/source_chain.{source_chain}
import snippets/summarize_prefix.{summarize_prefix}

type Operation {
  Read
}

type Event {
  Checked
  Entered
  Admitted(AttemptId)
  Settled
  Saved(SummaryWrite)
  End
}

type Fixture {
  Fixture(
    hook: Result(BeforeCompaction, Error(AgentError)),
    reply: ModelResponse,
    budget: Result(List(BudgetEntry(String)), Error(AgentError)),
    settlement: Result(Nil, Error(AgentError)),
    write: Result(Nil, Error(AgentError)),
  )
}

pub fn tests() -> TestSuite {
  describe("Summarize authorized history", [
    it(
      "identify every envelope, result, outcome and transitive source once",
      fn() {
        // Act
        let actual = source_chain(prefix())

        // Assert
        actual
        |> should
        |> be_equal(sources())
        |> or_fail_with(
          "Expected the operation to identify every envelope, result, outcome and transitive source once",
        )
      },
    ),
    it("commit a derived notice only after admission and settlement", fn() {
      // Act
      let actual = observe(prefix(), job(), fixture())

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(StoredSummary(record("Short"))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
          Saved(record("Short")),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to commit a derived notice only after admission and settlement",
      )
    }),
    it("retain an attributed fact even if the model omits it", fn() {
      // Arrange
      let config =
        Fixture(..fixture(), hook: Ok(CompactKeeping("Fact", source("result"))))

      // Act
      let actual = observe(prefix(), job(), config)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(StoredSummary(record("Short\nFact"))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
          Saved(record("Short\nFact")),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to retain an attributed fact even if the model omits it",
      )
    }),
    it("combine text in order and omit private reasoning", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "mock",
          kind: "private",
          payload: string("secret"),
        )
      let reply =
        ModelResponse(..fixture().reply, parts: [
          AssistantText("Brief"),
          Reasoning("hidden", data),
          AssistantText("ly"),
        ])

      // Act
      let actual = observe(prefix(), job(), Fixture(..fixture(), reply:))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(StoredSummary(record("Briefly"))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
          Saved(record("Briefly")),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to combine text in order and omit private reasoning",
      )
    }),
    it("skip an empty authorized prefix before the hook", fn() {
      // Act
      let actual = observe(view(original(), []), job(), fixture())

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(SkippedSummary), []))
      |> or_fail_with(
        "Expected the operation to skip an empty authorized prefix before the hook",
      )
    }),
    it("let a hook decline the entire operation", fn() {
      // Act
      let actual =
        observe(prefix(), job(), Fixture(..fixture(), hook: Ok(SkipCompaction)))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(SkippedSummary), [Checked]))
      |> or_fail_with(
        "Expected the operation to let a hook decline the entire operation",
      )
    }),
    it("stop when a hook fails", fn() {
      // Act
      let actual =
        observe(prefix(), job(), Fixture(..fixture(), hook: Error(failure())))

      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure()), [Checked]))
      |> or_fail_with("Expected the operation to stop when a hook fails")
    }),
    it("reject unverified hook material before admission", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          job(),
          Fixture(
            ..fixture(),
            hook: Ok(CompactKeeping("hidden", source("outside"))),
          ),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "History access denied",
            AgentError(None, None, HistoryDenied("Unverified hook source")),
          )),
          [Checked],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject unverified hook material before admission",
      )
    }),
    it("refuse a circular summary dependency", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          SummaryRequest(..job(), envelope: source("call")),
          fixture(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "History access denied",
            AgentError(
              None,
              None,
              HistoryDenied("Invalid summary source identity"),
            ),
          )),
          [Checked],
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse a circular summary dependency",
      )
    }),
    it("require a separate summary body identity", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          SummaryRequest(..job(), part: source("new")),
          fixture(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "History access denied",
            AgentError(
              None,
              None,
              HistoryDenied("Invalid summary source identity"),
            ),
          )),
          [Checked],
        ),
      )
      |> or_fail_with(
        "Expected the operation to require a separate summary body identity",
      )
    }),
    it("reject a cross-organization destination", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          SummaryRequest(
            ..job(),
            envelope: Source(..source("new"), organization: "other"),
          ),
          fixture(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "History access denied",
            AgentError(
              None,
              None,
              HistoryDenied("Invalid summary source identity"),
            ),
          )),
          [Checked],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a cross-organization destination",
      )
    }),
    it("reject a separate run for the summary body", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          SummaryRequest(
            ..job(),
            part: Source(..source("part"), run: RunId(nil)),
          ),
          fixture(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "History access denied",
            AgentError(
              None,
              None,
              HistoryDenied("Summary body belongs to another step"),
            ),
          )),
          [Checked],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a separate run for the summary body",
      )
    }),
    it("preserve a budget refusal without writing a summary", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          SummaryRequest(..job(), attempt: AttemptId(max)),
          Fixture(..fixture(), budget: Error(failure())),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(UnsettledSummary(Recorded(BudgetRefused(failure())))), [
          Checked,
          Entered,
          Admitted(AttemptId(max)),
          Settled,
        ]),
      )
      |> or_fail_with(
        "Expected the operation to preserve a budget refusal without writing a summary",
      )
    }),
    it("keep the original receipt when accounting is unsettled", fn() {
      // Act
      let actual =
        observe(
          prefix(),
          job(),
          Fixture(..fixture(), settlement: Error(failure())),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(
            UnsettledSummary(Unreconciled(
              ModelReceived(
                [BudgetEntry("run", ReportedSpend)],
                receipt(fixture().reply),
              ),
              failure(),
            )),
          ),
          [Checked, Entered, Admitted(AttemptId(nil)), Settled],
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep the original receipt when accounting is unsettled",
      )
    }),
    it("reject an incomplete model response", fn() {
      // Arrange
      let reply = ModelResponse(..fixture().reply, stop: OutputTokensReached)

      // Act
      let actual = observe(prefix(), job(), Fixture(..fixture(), reply:))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(UnusableSummary(receipt(reply))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
        ]),
      )
      |> or_fail_with(
        "Expected the operation to reject an incomplete model response",
      )
    }),
    it("reject tool proposals even with a completed status", fn() {
      // Arrange
      let reply =
        ModelResponse(..fixture().reply, parts: [
          AssistantText("Early"),
          ToolUse("call", "lookup", object([])),
        ])

      // Act
      let actual = observe(prefix(), job(), Fixture(..fixture(), reply:))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(UnusableSummary(receipt(reply))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
        ]),
      )
      |> or_fail_with(
        "Expected the operation to reject tool proposals even with a completed status",
      )
    }),
    it("refuse an empty summary", fn() {
      // Arrange
      let reply = ModelResponse(..fixture().reply, parts: [])

      // Act
      let actual = observe(prefix(), job(), Fixture(..fixture(), reply:))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(UnusableSummary(receipt(reply))), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
        ]),
      )
      |> or_fail_with("Expected the operation to refuse an empty summary")
    }),
    it("keep the settled attempt link if the journal write fails", fn() {
      // Act
      let actual =
        observe(prefix(), job(), Fixture(..fixture(), write: Error(failure())))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(UnstoredSummary(record("Short"), failure())), [
          Checked,
          Entered,
          Admitted(AttemptId(nil)),
          Settled,
          Saved(record("Short")),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep the settled attempt link if the journal write fails",
      )
    }),
    it("reuse an intact notice only with its complete readable origin", fn() {
      // Arrange
      let write = stored()

      // Act
      let actual = get_messages(view([write.entry], visible()))

      // Assert
      actual
      |> should
      |> be_equal([UserMessage([Notice("summary", "Short")])])
      |> or_fail_with(
        "Expected the operation to reuse an intact notice only with its complete readable origin",
      )
    }),
    it(
      "drop a mixed summary after losing an indirect source and keep unrelated input",
      fn() {
        // Arrange
        let write = stored()
        let other =
          Input(Original(source("other")), [
            Sourced(Original(source("fact")), UserText("independent")),
          ])
        let entries = [write.entry, other]
        let permitted = [
          source("other"),
          source("fact"),
          ..filter(visible(), fn(item) { item != source("ancestor") })
        ]

        // Act
        let actual = get_messages(view(entries, permitted))

        // Assert
        actual
        |> should
        |> be_equal([UserMessage([UserText("independent")])])
        |> or_fail_with(
          "Expected the operation to drop a mixed summary after losing an indirect source and keep unrelated input",
        )
      },
    ),
    it("invalidate the entire summary when a result is removed", fn() {
      // Arrange
      let write = stored()
      let permitted = filter(visible(), fn(item) { item != source("result") })

      // Act
      let actual = get_entries(view([write.entry], permitted))

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to invalidate the entire summary when a result is removed",
      )
    }),
    it("leave the original inputs independently inspectable", fn() {
      // Arrange
      let history = prefix()
      let assert #(Ok(StoredSummary(_)), _) = observe(history, job(), fixture())

      // Act
      let actual = get_entries(history)

      // Assert
      actual
      |> should
      |> be_equal(original())
      |> or_fail_with(
        "Expected the operation to leave the original inputs independently inspectable",
      )
    }),
  ])
}

fn source(name: String) -> Source {
  Source(
    "org",
    SessionId(v5(nil, "session")),
    RunId(v5(nil, "run")),
    1,
    v5(nil, name),
  )
}

fn sources() -> List(Source) {
  [
    source("input"),
    source("question"),
    source("ancestor"),
    source("reply"),
    source("text"),
    source("call"),
    source("outcome"),
    source("result"),
  ]
}

fn original() -> List(Entry) {
  [
    Input(Original(source("input")), [
      Sourced(
        Derived(source("question"), [source("ancestor"), source("input")]),
        UserText("Question"),
      ),
    ]),
    Reply(Original(source("reply")), [
      Sourced(Original(source("text")), Text("Checking")),
      Sourced(
        Original(source("call")),
        Exchange(
          "id",
          "lookup",
          object([]),
          Sourced(Original(source("outcome")), Succeeded),
          [Sourced(Original(source("result")), ResultText("Fact"))],
        ),
      ),
    ]),
  ]
}

fn view(entries: List(Entry), visible: List(Source)) -> History {
  let actor = Actor(ForPerson(Principal("reader", "org", ["authorized"])), [])
  let policy = rules() |> allow(role("authorized"), to: permission(Read))
  let audience = authorize_audience(policy, Read, by: actor, readers: [])
  let assert Ok(history) =
    load_history(
      Selection(entries, from_list(visible)),
      read_selection,
      for: audience,
    )
  history
}

fn read_selection(
  selection: Selection,
  _access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  Ok(selection)
}

fn prefix() -> History {
  view(original(), sources())
}

fn job() -> SummaryRequest {
  SummaryRequest(
    AttemptId(nil),
    "private-reference",
    scripted_model(),
    [],
    MediumEffort,
    50,
    NoCache,
    "private-scope",
    source("new"),
    source("part"),
  )
}

fn fixture() -> Fixture {
  let reply =
    create_text_reply(
      "Short",
      message_id: "response",
      usage: Usage(2, 1, 0, 0, 1, 0),
    )
  Fixture(
    Ok(Compact),
    reply,
    Ok([BudgetEntry("run", ReportedSpend)]),
    Ok(Nil),
    Ok(Nil),
  )
}

fn failure() -> Error(AgentError) {
  Invalid("Budget not set", AgentError(None, None, BudgetNotSet))
}

fn receipt(reply: ModelResponse) -> ModelReceipt {
  ModelReceipt("private-reference", scripted_model().provider, "orders", reply)
}

fn record(text: String) -> SummaryWrite {
  let part =
    Sourced(Derived(source("part"), sources()), Notice("summary", text))
  SummaryWrite(
    AttemptId(nil),
    "response",
    Input(Derived(source("new"), sources()), [part]),
  )
}

fn observe(
  history: History,
  job: SummaryRequest,
  config: Fixture,
) -> #(Result(SummaryResult(String), Error(AgentError)), List(Event)) {
  let events = new_subject()
  let expected =
    ModelRequest(..request(get_messages(history)), model: scripted_model())
  let provider_events = new_subject()
  let #(script, provider) =
    scenario([Scripted(expected, Ok(config.reply))], provider_events, fn(_) {
      capabilities()
    })
  let gate =
    Admission(
      enter: fn(attempt) {
        send(events, Entered)
        Ok(attempt.id)
      },
      admit: fn(attempt, _turn) {
        send(events, Admitted(attempt.id))
        config.budget
      },
      finish: fn(_attempt, _turn, _outcome) {
        send(events, Settled)
        config.settlement
      },
    )
  let driver =
    SummaryDriver(
      before_compaction: fn(_history) {
        send(events, Checked)
        config.hook
      },
      provider:,
      admission: gate,
      events: new_subject(),
      save: fn(write) {
        send(events, Saved(write))
        config.write
      },
    )
  let result = summarize_prefix(history, job, driver)
  finish_fixture(script)
  case config.budget {
    Error(_) -> {
      let assert [Closed([Scripted(_, _)])] =
        load_script_events(provider_events)
      Nil
    }
    Ok(_) -> Nil
  }
  send(events, End)
  #(result, get_events(events, []))
}

fn get_events(events: Subject(Event), seen: List(Event)) -> List(Event) {
  case receive_forever(events) {
    End -> reverse(seen)
    event -> get_events(events, [event, ..seen])
  }
}

fn stored() -> SummaryWrite {
  let assert #(
    Ok(StoredSummary(_)),
    [Checked, Entered, Admitted(_), Settled, Saved(write)],
  ) = observe(prefix(), job(), fixture())
  write
}

fn visible() -> List(Source) {
  append([source("new"), source("part")], sources())
}
