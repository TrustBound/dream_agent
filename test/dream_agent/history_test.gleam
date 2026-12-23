//// Reauthorize a journal snapshot through the public history API.

import dream_access.{
  type Actor, type AudienceAccess, Actor, AllRows, AsItself, ForPerson, GrantId,
  NoAudience, OwnedRows, Principal, SharedAccess, StandingInFor, allow,
  authorize_audience, create_agent_ref, owner, permission, role, rules,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/history.{
  type Entry, type History, type Origin, type ReplyPart, type Selection,
  type Source, type Sourced, Derived, Exchange, Input, Original, PrivateItem,
  Reflection, Reply, Selection, Source, Sourced, Text, Untraceable, get_messages,
  load_history,
}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/message.{
  type Message, type ResultPart, AssistantMessage, AssistantText, Denied, Notice,
  ProviderItem, Reasoning, ResultText, Succeeded, ToolResult, ToolResultMessage,
  ToolUse, UserMessage, UserText, create_provider_data,
}
import dream_agent/outcome.{AmbiguousToolCalls, HistoryDenied, RunNotFound}
import dream_errors.{type Error, Failed, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, v5}
import gleam/json.{object, string}
import gleam/option.{type Option, None, Some}
import gleam/set.{from_list}
import snippets/authorized_input.{authorized_input}

type Operation {
  Read
}

pub fn tests() -> TestSuite {
  describe("Journal input for the current audience", [
    it("retain all source identities when only the author reads", fn() {
      // Arrange
      let entries = conversation()

      // Act
      let actual = authorized_input(entries, read_for_audience, audience([]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(#(entries, all_messages())))
      |> or_fail_with(
        "Expected the operation to retain all source identities when only the author reads",
      )
    }),
    it(
      "preserve only permitted parts in journal order after adding a reader",
      fn() {
        // Arrange
        let entries = conversation()
        let assert Ok(_) =
          authorized_input(entries, read_for_audience, audience([]))

        // Act
        let actual =
          authorized_input(
            entries,
            read_for_audience,
            audience([Some(reader())]),
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(#(allowed_entries(), allowed_messages())))
        |> or_fail_with(
          "Expected the operation to preserve only permitted parts in journal order after adding a reader",
        )
      },
    ),
    it(
      "deny the whole read before calling the store if a reader is missing",
      fn() {
        // Arrange
        let denied = audience([None])
        let assert NoAudience(reason) = denied

        // Act
        let actual = load_history(Nil, unavailable, for: denied)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Failed(
            "History access denied",
            AgentError(None, None, HistoryDenied(reason)),
          )),
        )
        |> or_fail_with(
          "Expected the operation to deny the whole read before calling the store if a reader is missing",
        )
      },
    ),
    it("reject an inconsistent organization before loading content", fn() {
      // Arrange
      let foreign = Actor(ForPerson(Principal("m", "elsewhere", [])), [])
      let wrong = SharedAccess(AllRows(author()), [OwnedRows(foreign)])

      // Act
      let actual = load_history(Nil, unavailable, for: wrong)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "History access denied",
          AgentError(
            None,
            None,
            HistoryDenied("Readers belong to different organizations"),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an inconsistent organization before loading content",
      )
    }),
    it("propagate a store failure without substituting prior content", fn() {
      // Act
      let actual = load_history(Nil, unavailable, for: audience([]))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "Journal unavailable",
          AgentError(None, None, RunNotFound),
        )),
      )
      |> or_fail_with(
        "Expected the operation to propagate a store failure without substituting prior content",
      )
    }),
    it("read an empty journal", fn() {
      // Act
      let actual = authorized_input([], read_for_audience, audience([]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(#([], [])))
      |> or_fail_with("Expected the operation to read an empty journal")
    }),
    it("exclude a hidden envelope even if the part can be read", fn() {
      // Act
      let actual =
        messages([
          Input(origin("hidden"), [
            Sourced(origin("question"), UserText("private")),
          ]),
        ])

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to exclude a hidden envelope even if the part can be read",
      )
    }),
    it(
      "refuse an identically keyed item from another organization even if supplied by the store",
      fn() {
        // Act
        let actual =
          messages([
            Input(origin("entry"), [
              Sourced(Original(foreign()), UserText("foreign")),
            ]),
          ])

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with(
          "Expected the operation to refuse an identically keyed item from another organization even if supplied by the store",
        )
      },
    ),
    it(
      "distinguish the source step from an item with the same identifier elsewhere",
      fn() {
        // Arrange
        let other = Source(..source("question"), sequence: 2)

        // Act
        let actual =
          messages([
            Input(origin("entry"), [Sourced(Original(other), UserText("other"))]),
          ])

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with(
          "Expected the operation to distinguish the source step from an item with the same identifier elsewhere",
        )
      },
    ),
    it("exclude missing lineage self references and untraceable parts", fn() {
      // Arrange
      let entry =
        Reply(origin("reply"), [
          Sourced(Derived(source("summary"), []), Text("missing")),
          Sourced(Derived(source("summary"), [source("summary")]), Text("self")),
          Sourced(Untraceable, Text("unknown")),
        ])

      // Act
      let actual = messages([entry])

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to exclude missing lineage self references and untraceable parts",
      )
    }),
    it(
      "require the summary itself to be visible even when all inputs are permitted",
      fn() {
        // Arrange
        let entry =
          Reply(origin("reply"), [
            Sourced(
              Derived(source("unavailable"), [source("question")]),
              Text("unavailable"),
            ),
          ])

        // Act
        let actual = messages([entry])

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with(
          "Expected the operation to require the summary itself to be visible even when all inputs are permitted",
        )
      },
    ),
    it("keep visible original text when the call itself is private", fn() {
      // Arrange
      let entry =
        Reply(origin("reply"), [
          Sourced(origin("hidden"), exchange("x", [])),
          Sourced(origin("text"), Text("safe")),
        ])

      // Act
      let actual = messages([entry])

      // Assert
      actual
      |> should
      |> be_equal([AssistantMessage([AssistantText("safe")])])
      |> or_fail_with(
        "Expected the operation to keep visible original text when the call itself is private",
      )
    }),
    it(
      "hide the call and its body if the outcome carries a private reason",
      fn() {
        // Arrange
        let outcome =
          Sourced(origin("hidden"), Denied("admin", "private reason"))
        let entry =
          Reply(origin("reply"), [
            Sourced(
              origin("call"),
              Exchange("x", "lookup", object([]), outcome, [observation()]),
            ),
          ])

        // Act
        let actual = messages([entry])

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with(
          "Expected the operation to hide the call and its body if the outcome carries a private reason",
        )
      },
    ),
    it("omit an exchange when all body parts are unavailable", fn() {
      // Arrange
      let entry =
        Reply(origin("reply"), [
          Sourced(origin("call"), exchange("x", [restricted()])),
        ])

      // Act
      let actual = messages([entry])

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to omit an exchange when all body parts are unavailable",
      )
    }),
    it(
      "preserve an observed empty result and call order across multiple calls",
      fn() {
        // Arrange
        let entry =
          Reply(origin("reply"), [
            Sourced(origin("call"), exchange("b", [])),
            Sourced(origin("text"), Text("here")),
            Sourced(origin("another"), exchange("a", [observation()])),
          ])

        // Act
        let actual = messages([entry])

        // Assert
        actual
        |> should
        |> be_equal([
          AssistantMessage([
            ToolUse("b", "lookup", object([])),
            AssistantText("here"),
            ToolUse("a", "lookup", object([])),
          ]),
          ToolResultMessage([
            ToolResult("b", "lookup", [], Succeeded),
            ToolResult("a", "lookup", [ResultText("public")], Succeeded),
          ]),
        ])
        |> or_fail_with(
          "Expected the operation to preserve an observed empty result and call order across multiple calls",
        )
      },
    ),
    it("reject duplicate call identifiers within a single reply", fn() {
      // Arrange
      let entry =
        Reply(origin("reply"), [
          Sourced(origin("call"), exchange("x", [])),
          Sourced(origin("another"), exchange("x", [])),
        ])

      // Act
      let actual = load_history([entry], read_for_audience, for: audience([]))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Ambiguous tool calls in history",
          AgentError(None, None, AmbiguousToolCalls),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject duplicate call identifiers within a single reply",
      )
    }),
    it("scope provider call identifiers to their own turn", fn() {
      // Arrange
      let entry =
        Reply(origin("reply"), [Sourced(origin("call"), exchange("x", []))])
      let proposal = AssistantMessage([ToolUse("x", "lookup", object([]))])
      let result = ToolResultMessage([ToolResult("x", "lookup", [], Succeeded)])

      // Act
      let actual = messages([entry, entry])

      // Assert
      actual
      |> should
      |> be_equal([proposal, result, proposal, result])
      |> or_fail_with(
        "Expected the operation to scope provider call identifiers to their own turn",
      )
    }),
    it("require lineage for private provider parts as well as text", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "demo",
          kind: "state",
          payload: string("value"),
        )
      let entry =
        Reply(origin("reply"), [
          Sourced(
            Derived(source("summary"), [source("text")]),
            Reflection("summary", data),
          ),
          Sourced(Untraceable, PrivateItem(data)),
          Sourced(origin("text"), PrivateItem(data)),
        ])

      // Act
      let actual = messages([entry])

      // Assert
      actual
      |> should
      |> be_equal([
        AssistantMessage([Reasoning("summary", data), ProviderItem(data)]),
      ])
      |> or_fail_with(
        "Expected the operation to require lineage for private provider parts as well as text",
      )
    }),
    it("respect the organization of an agent and a delegated reader", fn() {
      // Arrange
      let person = Principal("sam", "studio", [])
      let agent = create_agent_ref(nil)
      let self = Actor(AsItself(agent, "studio", [person]), [])
      let stand_in = Actor(StandingInFor(person, GrantId("grant")), [agent])
      let access = SharedAccess(AllRows(self), [OwnedRows(stand_in)])
      let entries =
        Selection(
          [Input(origin("entry"), [question()])],
          from_list(public_sources()),
        )

      // Act
      let actual = authorized_input(entries, read_selection, access)

      // Assert
      actual
      |> should
      |> be_equal(Ok(#(entries.entries, [UserMessage([UserText("Question")])])))
      |> or_fail_with(
        "Expected the operation to respect the organization of an agent and a delegated reader",
      )
    }),
  ])
}

pub fn shared_history() -> Result(History, Error(AgentError)) {
  load_history(
    conversation(),
    read_for_audience,
    for: audience([Some(reader())]),
  )
}

pub fn allowed_messages() -> List(Message) {
  [
    UserMessage([UserText("Question"), Notice("peer", "received")]),
    AssistantMessage([
      AssistantText("Start"),
      ToolUse("listed", "lookup", object([])),
    ]),
    ToolResultMessage([
      ToolResult("listed", "lookup", [ResultText("public")], Succeeded),
    ]),
  ]
}

pub fn authorized_turn(turn: Message) -> List(Message) {
  let assert AssistantMessage([
    Reasoning(first, first_data),
    ProviderItem(redacted),
    Reasoning(second, second_data),
    AssistantText(text),
    ToolUse(id, name, arguments),
  ]) = turn
  let entry =
    Reply(origin("reply"), [
      Sourced(origin("summary"), Reflection(first, first_data)),
      Sourced(origin("notice"), PrivateItem(redacted)),
      Sourced(origin("another"), Reflection(second, second_data)),
      Sourced(origin("text"), Text(text)),
      Sourced(
        origin("call"),
        Exchange(id, name, arguments, Sourced(origin("outcome"), Succeeded), [
          observation(),
        ]),
      ),
    ])
  messages([entry])
}

fn author() -> Actor {
  Actor(ForPerson(Principal("a", "studio", ["author"])), [])
}

fn reader() -> Actor {
  Actor(ForPerson(Principal("b", "studio", [])), [])
}

fn audience(readers: List(Option(Actor))) -> AudienceAccess {
  let policy =
    rules()
    |> allow(role("author"), to: permission(Read))
    |> allow(owner(), to: permission(Read))
  authorize_audience(policy, Read, by: author(), readers:)
}

fn source(name: String) -> Source {
  Source(
    "studio",
    SessionId(v5(nil, "session")),
    RunId(v5(nil, "run")),
    1,
    v5(nil, name),
  )
}

fn foreign() -> Source {
  Source(..source("question"), organization: "other")
}

fn origin(name: String) -> Origin {
  Original(source(name))
}

fn public_sources() -> List(Source) {
  [
    source("entry"),
    source("question"),
    source("notice"),
    source("reply"),
    source("text"),
    source("summary"),
    source("call"),
    source("another"),
    source("outcome"),
    source("result"),
    foreign(),
  ]
}

// Deliberately include hostile candidates to check the framework's own
// source verification even if the integration supplies extra parts.
fn read_for_audience(
  entries: List(Entry),
  access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  case access == SharedAccess(AllRows(author()), []) {
    True ->
      Ok(Selection(entries, from_list([source("secret"), ..public_sources()])))
    False -> read_shared(entries, access)
  }
}

fn read_shared(
  entries: List(Entry),
  access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  case access == SharedAccess(AllRows(author()), [OwnedRows(reader())]) {
    True -> Ok(Selection(entries, from_list(public_sources())))
    False -> unavailable(Nil, access)
  }
}

fn read_selection(
  selection: Selection,
  _access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  Ok(selection)
}

fn unavailable(
  _journal: Nil,
  _access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  Error(NotFound("Journal unavailable", AgentError(None, None, RunNotFound)))
}

fn messages(entries: List(Entry)) -> List(Message) {
  let assert Ok(view) =
    load_history(entries, read_for_audience, for: audience([Some(reader())]))
  get_messages(view)
}

fn question() {
  Sourced(origin("question"), UserText("Question"))
}

fn report() {
  Sourced(origin("notice"), Notice("peer", "received"))
}

fn observation() -> Sourced(ResultPart) {
  Sourced(origin("result"), ResultText("public"))
}

fn restricted() -> Sourced(ResultPart) {
  Sourced(origin("secret"), ResultText("restricted"))
}

fn exchange(id: String, parts: List(Sourced(ResultPart))) -> ReplyPart {
  Exchange(
    id,
    "lookup",
    object([]),
    Sourced(origin("outcome"), Succeeded),
    parts,
  )
}

fn conversation() -> List(Entry) {
  [
    Input(origin("entry"), [
      question(),
      Sourced(origin("secret"), Notice("peer", "private")),
      report(),
    ]),
    Reply(origin("reply"), [
      Sourced(origin("text"), Text("Start")),
      Sourced(
        Derived(source("summary"), [source("question"), source("secret")]),
        Text("mixed"),
      ),
      Sourced(origin("another"), exchange("hidden", [restricted()])),
      Sourced(origin("call"), exchange("listed", [restricted(), observation()])),
    ]),
  ]
}

fn allowed_entries() -> List(Entry) {
  [
    Input(origin("entry"), [question(), report()]),
    Reply(origin("reply"), [
      Sourced(origin("text"), Text("Start")),
      Sourced(origin("call"), exchange("listed", [observation()])),
    ]),
  ]
}

fn all_messages() -> List(Message) {
  [
    UserMessage([
      UserText("Question"),
      Notice("peer", "private"),
      Notice("peer", "received"),
    ]),
    AssistantMessage([
      AssistantText("Start"),
      AssistantText("mixed"),
      ToolUse("hidden", "lookup", object([])),
      ToolUse("listed", "lookup", object([])),
    ]),
    ToolResultMessage([
      ToolResult("hidden", "lookup", [ResultText("restricted")], Succeeded),
      ToolResult(
        "listed",
        "lookup",
        [ResultText("restricted"), ResultText("public")],
        Succeeded,
      ),
    ]),
  ]
}
