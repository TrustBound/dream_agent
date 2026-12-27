//// Reauthorize a journal snapshot through the public history API.

import anthropic_fixture.{request}
import dream_access.{
  type Actor, type AudienceAccess, Actor, AllRows, AsItself, ForPerson, GrantId,
  NoAudience, OwnedRows, Principal, SharedAccess, StandingInFor, allow,
  authorize_audience, create_agent_ref, owner, permission, role, rules,
}
import dream_agent/anthropic.{
  BufferedSummary, ClearAtLeast, ClearInputs, ClearedThinking, ClearedTools,
  Continuation, InputTokens, KeepInputs, KeepRecent, NoMinimum,
  OmitSchemaForSummary, ProviderDefault, ProviderRetention, RejectSchema,
  StreamedSummary, ToolUses, create_tool_clearing, serialize_edited_request,
  serialize_request,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  InvalidProviderData, InvalidRequest, StateMismatch, UnsupportedContext,
  UnsupportedOutput,
}
import dream_agent/history.{
  type Entry, type History, type Origin, type ReplyPart, type Selection,
  type Source, type Sourced, type StateRecord, CachePrefix, Derived, Exchange,
  Input, Original, PrivateItem, Reflection, Reply, Selection, Source, Sourced,
  StateRecord, Text, Untraceable, get_messages, get_sources, load_history,
}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/message.{
  type Message, type ResultPart, AssistantMessage, AssistantText, Denied, Notice,
  ProviderItem, Reasoning, ResultText, Succeeded, ToolResult, ToolResultMessage,
  ToolUse, UserMessage, UserText, create_provider_data, get_provider_payload,
}
import dream_agent/openai.{
  Stateless, create_openai_model, create_request,
  serialize_request as serialize_responses,
}
import dream_agent/outcome.{AmbiguousToolCalls, HistoryDenied, RunNotFound}
import dream_agent/provider.{
  type ModelRequest, HighEffort, LongCache, Model, ModelRequest, NoCache,
  ProviderState, ShortCache,
}
import dream_errors.{type Error, Failed, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, v5}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{object, string, to_string}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/set.{from_list}
import gleam/string.{contains, replace, split_once}
import snippets/authorized_input.{authorized_input}
import snippets/authorized_state.{authorized_state}
import snippets/context_receipt.{read_edits, read_summary}
import snippets/continue_summary.{continue_summary}
import snippets/edited_continuation.{edited_continuation}
import snippets/edited_messages.{edited_messages}
import snippets/fallback_request.{fallback_request}
import snippets/request_summary.{request_summary}
import snippets/reuse_prefix.{reuse_prefix}

type Operation {
  Read
}

pub fn tests() -> TestSuite {
  describe("Journal input for the current audience", [
    it("delegate both counts only on explicit selection", fn() {
      // Arrange
      let input = request(allowed_messages())
      let assert Ok(body) = serialize_request(input)
      let assert Ok(#("", rest)) = split_once(body, "{")
      // Act
      let actual =
        serialize_edited_request(
          input,
          create_tool_clearing(
            ProviderDefault,
            ProviderRetention,
            NoMinimum,
            KeepInputs,
          ),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Continuation(
          #("anthropic-beta", "context-management-2025-06-27"),
          "{\"context_management\":{\"edits\":[{\"type\":\"clear_tool_uses_20250919\",\"clear_tool_inputs\":false}]},"
            <> rest,
        )),
      )
      |> or_fail_with(
        "Expected to delegate both counts only on explicit selection",
      )
    }),
    it("encode a tool count without introducing a savings minimum", fn() {
      // Arrange
      let input = request(allowed_messages())
      let assert Ok(body) = serialize_request(input)
      let assert Ok(#("", rest)) = split_once(body, "{")
      // Act
      let actual =
        serialize_edited_request(
          input,
          create_tool_clearing(
            ToolUses(4),
            KeepRecent(1),
            NoMinimum,
            ClearInputs,
          ),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Continuation(
          #("anthropic-beta", "context-management-2025-06-27"),
          "{\"context_management\":{\"edits\":[{\"type\":\"clear_tool_uses_20250919\",\"clear_tool_inputs\":true,\"trigger\":{\"type\":\"tool_uses\",\"value\":4},\"keep\":{\"type\":\"tool_uses\",\"value\":1}}]},"
            <> rest,
        )),
      )
      |> or_fail_with(
        "Expected to encode a tool count without introducing a savings minimum",
      )
    }),
    it("preserve a protected tool and the exact token settings", fn() {
      // Arrange
      let input = request(allowed_messages())
      let assert Ok(body) = serialize_request(input)
      let assert Ok(#("", rest)) = split_once(body, "{")
      // Act
      let actual =
        edited_messages(
          input,
          InputTokens(37),
          KeepRecent(2),
          ClearAtLeast(5),
          KeepInputs,
          "lookup",
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Continuation(
          #("anthropic-beta", "context-management-2025-06-27"),
          "{\"context_management\":{\"edits\":[{\"type\":\"clear_tool_uses_20250919\",\"clear_tool_inputs\":false,\"trigger\":{\"type\":\"input_tokens\",\"value\":37},\"keep\":{\"type\":\"tool_uses\",\"value\":2},\"clear_at_least\":{\"type\":\"input_tokens\",\"value\":5},\"exclude_tools\":[\"lookup\"]}]},"
            <> rest,
        )),
      )
      |> or_fail_with(
        "Expected to preserve a protected tool and the exact token settings",
      )
    }),
    it("reject a zero input token trigger", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          InputTokens(0),
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a zero input token trigger")
    }),
    it("reject a negative input token trigger", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          InputTokens(-1),
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a negative input token trigger")
    }),
    it("reject a zero tool use trigger", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ToolUses(0),
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a zero tool use trigger")
    }),
    it("reject a negative tool use trigger", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ToolUses(-1),
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a negative tool use trigger")
    }),
    it("reject a zero protected result count", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ProviderDefault,
          KeepRecent(0),
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a zero protected result count")
    }),
    it("reject a negative protected result count", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ProviderDefault,
          KeepRecent(-1),
          NoMinimum,
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a negative protected result count")
    }),
    it("reject a zero savings minimum", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ProviderDefault,
          ProviderRetention,
          ClearAtLeast(0),
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a zero savings minimum")
    }),
    it("reject a negative savings minimum", fn() {
      // Arrange
      let policy =
        create_tool_clearing(
          ProviderDefault,
          ProviderRetention,
          ClearAtLeast(-1),
          KeepInputs,
        )
      // Act
      let actual = serialize_edited_request(request(allowed_messages()), policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected to reject a negative savings minimum")
    }),
    it(
      "keep the authorized signature and attach both edit and continuation headers",
      fn() {
        // Arrange
        let assert Ok(original) = shared_history()
        let journal = source("summary")
        let assert Ok(receipt) =
          read_summary(saved_summary(), original, journal)
        let policy =
          create_tool_clearing(
            ProviderDefault,
            ProviderRetention,
            NoMinimum,
            KeepInputs,
          )
        let view =
          continuation_view(receipt.entry, [journal, ..get_sources(original)])
        let assert Ok(wire) = continue_summary(view, request)
        let assert Ok(#("", rest)) = split_once(wire.body, "{")
        // Act
        let actual = edited_continuation(view, request, policy)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Continuation(
            #(
              "anthropic-beta",
              "compact-2026-09-04,context-management-2025-06-27",
            ),
            "{\"context_management\":{\"edits\":[{\"type\":\"clear_tool_uses_20250919\",\"clear_tool_inputs\":false}]},"
              <> rest,
          )),
        )
        |> or_fail_with(
          "Expected to keep the authorized signature and attach both edit and continuation headers",
        )
      },
    ),
    it("refuse an edit after the summary loses its source", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let journal = source("summary")
      let assert Ok(receipt) = read_summary(saved_summary(), original, journal)
      let policy =
        create_tool_clearing(
          ProviderDefault,
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      let view = continuation_view(receipt.entry, [])
      // Act
      let actual = edited_continuation(view, request, policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected to refuse an edit after the summary loses its source",
      )
    }),
    it("refuse substituted messages before applying an edit", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let journal = source("summary")
      let assert Ok(receipt) = read_summary(saved_summary(), original, journal)
      let policy =
        create_tool_clearing(
          ProviderDefault,
          ProviderRetention,
          NoMinimum,
          KeepInputs,
        )
      let view =
        continuation_view(receipt.entry, [journal, ..get_sources(original)])
      // Act
      let actual = edited_continuation(view, fn(_) { request([]) }, policy)
      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected to refuse substituted messages before applying an edit",
      )
    }),
    it("send only permitted evidence to Messages after adding a reader", fn() {
      // Arrange
      let assert Ok(expected) = serialize_request(request(allowed_messages()))
      let target = request(all_messages())
      // Act
      let actual = serialize_request(rebuild_for_reader(target))
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Expected only current Messages evidence")
    }),
    it(
      "rebuild evaluation input without a prior Responses handle or unavailable sources",
      fn() {
        // Arrange
        let target =
          ModelRequest(
            ..request(all_messages()),
            model: create_openai_model("sample"),
          )
        let permitted = ModelRequest(..target, messages: allowed_messages())
        let assert Ok(expected) =
          serialize_responses(create_request(permitted, Stateless))
        // Act
        let actual =
          serialize_responses(create_request(
            rebuild_for_reader(target),
            Stateless,
          ))
        // Assert
        actual
        |> should
        |> be_equal(Ok(expected))
        |> or_fail_with("Expected only current Responses evidence")
      },
    ),
    it("reauthorize the same handle after the audience changes", fn() {
      // Arrange
      let turn = request([])
      let record = saved_state()
      let old = audience([])
      let current = audience([Some(reader())])
      let read = fn(_, access) { state_for(record, access) }
      // Act
      let actual = #(
        authorized_state(record.state, turn, old, read),
        authorized_state(record.state, turn, current, read),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Some(record.state)), Ok(None)))
      |> or_fail_with(
        "A hidden contributor prevents reuse of the whole summary",
      )
    }),
    it("refuse unavailable or substituted provider records", fn() {
      // Arrange
      let record = saved_state()
      let turn = request([])
      let other = Model(..turn.model, id: "new")
      let stale = ProviderState(..record.state, response_id: "other")
      let mismatches = [
        StateRecord(..record, state: stale),
        StateRecord(..record, model: other),
        StateRecord(..record, inputs: []),
        StateRecord(..record, inputs: [Sourced(Untraceable, "summary")]),
      ]
      // Act
      let missing =
        authorized_state(record.state, turn, audience([]), fn(_, _) { Ok(None) })
      let actual = map(mismatches, fn(row) { check_stored_state(row) })
      // Assert
      #(missing, actual)
      |> should
      |> be_equal(#(Ok(None), map(mismatches, fn(_) { Ok(None) })))
      |> or_fail_with("Require a fresh record matching every label and source")
    }),
    it(
      "refuse a provider switch or an unbound handle before reading private state",
      fn() {
        // Arrange
        let previous = saved_state().state
        let invalid = [
          ProviderState(..previous, provider: "other"),
          ProviderState(..previous, cache_key: "elsewhere"),
          ProviderState(..previous, response_id: ""),
          ProviderState(..previous, sources: []),
        ]
        // Act
        let actual = map(invalid, fn(value) { check_without_lookup(value) })
        // Assert
        actual
        |> should
        |> be_equal(map(invalid, fn(_) { Ok(None) }))
        |> or_fail_with("Never transfer opaque state to another provider")
      },
    ),
    it(
      "prepare independent judge input without an old response or hidden source",
      fn() {
        // Arrange
        let original =
          Input(origin("entry"), [
            question(),
            Sourced(origin("secret"), UserText("withheld")),
          ])
        let judge =
          ModelRequest(
            ..request([UserMessage([UserText("stale")])]),
            state: Some(saved_state().state),
          )
        // Act
        let assert Ok(actual) =
          fallback_request(
            [original],
            read_for_audience,
            audience([Some(reader())]),
            judge,
          )
        // Assert
        #(actual.state, actual.messages)
        |> should
        |> be_equal(#(None, [UserMessage([UserText("Question")])]))
        |> or_fail_with("Only transfer currently permitted messages")
      },
    ),
    it(
      "reuse a matching fork only while all current readers can read every input",
      fn() {
        // Arrange
        let prefix = cache_prefix()
        let access = audience([Some(reader())])
        let reads = new_subject()
        let readable = fn(sources, view) {
          send(reads, #(sources, view))
          Ok(from_list(sources))
        }
        // Act
        let matched = reuse_prefix(prefix, prefix, access, readable)
        let changed =
          reuse_prefix(prefix, prefix, access, fn(_, _) {
            Ok(from_list(public_sources()))
          })
        let actual = #(matched, changed, receive_forever(reads))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(True),
          Ok(False),
          #([source("entry"), source("summary"), source("secret")], access),
        ))
        |> or_fail_with(
          "Check all roles and transitive dependencies in one read",
        )
      },
    ),
    it(
      "reject changed encoding, policy, model, scope and incomplete lineage before lookup",
      fn() {
        // Arrange
        let prefix = cache_prefix()
        let other = Model(..prefix.model, provider: "different")
        let changes = [
          CachePrefix(..prefix, bytes: <<"changed":utf8>>),
          CachePrefix(..prefix, policy: LongCache),
          CachePrefix(..prefix, scope: "other"),
          CachePrefix(..prefix, model: other),
          CachePrefix(..prefix, origins: [origin("entry")]),
        ]
        let invalid = [
          CachePrefix(..prefix, policy: NoCache),
          CachePrefix(..prefix, bytes: <<>>),
          CachePrefix(..prefix, scope: ""),
          CachePrefix(..prefix, origins: []),
          CachePrefix(..prefix, origins: [Untraceable]),
          CachePrefix(..prefix, origins: [Derived(source("entry"), [])]),
        ]
        // Act
        let a = map(changes, fn(value) { compare_without_read(prefix, value) })
        let b = map(invalid, fn(value) { compare_without_read(value, value) })
        // Assert
        #(a, b)
        |> should
        |> be_equal(#(
          map(changes, fn(_) { Ok(False) }),
          map(invalid, fn(_) { Ok(False) }),
        ))
        |> or_fail_with("Never infer reuse from the cache key")
      },
    ),
    it("compare direct provider bytes with the selected lifetime", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([UserMessage([UserText("Question")])]),
          cache: ShortCache,
        )
      let assert Ok(short) = serialize_request(input)
      let assert Ok(long) =
        serialize_request(ModelRequest(..input, cache: LongCache))
      let previous = CachePrefix(..cache_prefix(), bytes: <<short:utf8>>)
      let current = CachePrefix(..previous, bytes: <<long:utf8>>)
      // Act
      let actual = #(
        contains(short, "\"ttl\":\"5m\""),
        contains(long, "\"ttl\":\"1h\""),
        compare_without_read(previous, current),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(True, True, Ok(False)))
      |> or_fail_with("Effective provider marks are part of the bytes")
    }),
    it("reject structured output before preparing the summary wire body", fn() {
      // Arrange
      let assert Ok(view) = shared_history()
      let turn =
        ModelRequest(..request(get_messages(view)), output: Some(object([])))
      // Act
      let actual =
        request_summary(view, fn(_) { turn }, BufferedSummary, RejectSchema)
      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedOutput)))
      |> or_fail_with("Expected an explicit incompatibility")
    }),
    it("omit only the summary format while preserving normal output", fn() {
      // Arrange
      let assert Ok(view) = shared_history()
      let turn =
        ModelRequest(..request(get_messages(view)), output: Some(object([])))
      let assert Ok(normal) = serialize_request(turn)
      // Act
      let assert Ok(wire) =
        request_summary(
          view,
          fn(_) { turn },
          BufferedSummary,
          OmitSchemaForSummary,
        )
      // Assert
      #(
        contains(normal, "json_schema"),
        contains(wire.body, "json_schema"),
        contains(wire.body, "medium"),
      )
      |> should
      |> be_equal(#(True, False, True))
      |> or_fail_with("Expected only the summary to omit the schema")
    }),
    it("compact the signed block and newer messages without older inputs", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let journal = source("summary")
      let assert Ok(receipt) = read_summary(saved_summary(), original, journal)
      let view =
        continuation_view(receipt.entry, [journal, ..get_sources(original)])
      // Act
      let assert Ok(wire) =
        request_summary(view, request, BufferedSummary, RejectSchema)
      let assert Ok(#(prefix, suffix)) =
        split_once(wire.body, "\"signature\":\"proof\"")
      // Assert
      #(
        contains(prefix, "Question"),
        contains(suffix, "follow up"),
        contains(wire.body, "summarize"),
      )
      |> should
      |> be_equal(#(False, True, True))
      |> or_fail_with(
        "Expected a reauthorized signed block before later history",
      )
    }),
    it("rebuild a summary from permitted originals after a reader change", fn() {
      // Arrange
      let original =
        Input(origin("entry"), [
          question(),
          Sourced(origin("secret"), UserText("withheld")),
        ])
      let assert Ok(prior) =
        load_history([original], read_for_audience, for: audience([]))
      let assert Ok(old) =
        read_summary(saved_summary(), prior, source("summary"))
      let unknown =
        Reply(origin("reply"), [Sourced(Untraceable, Text("unverified"))])
      let assert Ok(clean) =
        load_history(
          [Input(origin("entry"), [question()])],
          read_for_audience,
          for: audience([Some(reader())]),
        )
      let assert Ok(expected) =
        request_summary(clean, request, BufferedSummary, RejectSchema)
      let fresh = source("replacement")
      let response = replace(saved_summary(), "private", "permitted")
      // Act
      let assert Ok(view) =
        load_history(
          [old.entry, original, unknown],
          read_for_audience,
          for: audience([Some(reader())]),
        )
      let assert Ok(wire) =
        request_summary(view, request, BufferedSummary, RejectSchema)
      let assert Ok(rebuilt) = read_summary(response, view, fresh)
      let actual = #(wire, rebuilt.entry.origin, get_messages(view))
      // Assert
      actual
      |> should
      |> be_equal(
        #(expected, Derived(fresh, [source("entry"), source("question")]), [
          UserMessage([UserText("Question")]),
        ]),
      )
      |> or_fail_with(
        "Expected only the permitted question and its original journal coordinates",
      )
    }),
    it("request a buffered summary of exactly the authorized transcript", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let assert Ok(turn) = serialize_request(request(get_messages(original)))
      let expected =
        replace(
          turn,
          "\"stream\":true",
          "\"stream\":false,\"compaction\":{\"type\":\"summarize\"}",
        )
      // Act
      let assert Ok(wire) =
        request_summary(original, request, BufferedSummary, RejectSchema)
      // Assert
      #(wire.header, wire.body, contains(wire.body, "summarize"))
      |> should
      |> be_equal(#(#("anthropic-beta", "compact-2026-09-04"), expected, True))
      |> or_fail_with("Expected only the separate summary parameters to differ")
    }),
    it(
      "preserve streamed summary delivery and exclude private routing data",
      fn() {
        // Arrange
        let assert Ok(original) = shared_history()
        // Act
        let assert Ok(wire) =
          request_summary(original, request, StreamedSummary, RejectSchema)
        // Assert
        #(
          contains(wire.body, "\"stream\":true"),
          contains(wire.body, "private-scope"),
          contains(wire.body, "Question"),
        )
        |> should
        |> be_equal(#(True, False, True))
        |> or_fail_with(
          "Expected an explicitly streamed summary without the private cache key",
        )
      },
    ),
    it("reject substituted messages before summarizing", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      // Act
      let actual =
        request_summary(
          original,
          fn(_) { request([]) },
          BufferedSummary,
          RejectSchema,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with("Expected the exact projected messages")
    }),
    it("reject inherited provider state on a summary request", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let stale = ProviderState("other", "lab", "old-id", [])
      // Act
      let actual =
        request_summary(
          original,
          fn(messages) { ModelRequest(..request(messages), state: Some(stale)) },
          BufferedSummary,
          RejectSchema,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected inherited state to remain outside the summary request",
      )
    }),
    it(
      "rebuild a fallback from portable shared evidence at the selected effort",
      fn() {
        // Arrange
        let data =
          create_provider_data(
            provider: "other",
            kind: "compaction",
            payload: object([]),
          )
        let private = Sourced(origin("text"), PrivateItem(data))
        let reasoning =
          Sourced(origin("text"), Reflection("hidden reasoning", data))
        let journal = [
          Reply(origin("reply"), [private]),
          Reply(origin("reply"), [
            reasoning,
            Sourced(origin("text"), Text("visible")),
            private,
          ]),
          ..conversation()
        ]
        let stale = ProviderState("other", "lab", "old-id", [])
        let destination =
          ModelRequest(
            ..request([UserMessage([UserText("stale")])]),
            effort: HighEffort,
            state: Some(stale),
          )
        let expected = [
          AssistantMessage([AssistantText("visible")]),
          ..messages(allowed_entries())
        ]
        // Act
        let assert Ok(next) =
          fallback_request(
            journal,
            read_for_audience,
            audience([Some(reader())]),
            destination,
          )
        let assert Ok(body) = serialize_request(next)
        // Assert
        #(next, contains(body, "\"effort\":\"high\""))
        |> should
        |> be_equal(#(
          ModelRequest(..destination, messages: expected, state: None),
          True,
        ))
        |> or_fail_with(
          "Expected fresh shared messages, paired tools and destination effort",
        )
      },
    ),
    it("propagate a failed fallback read without reusing cached input", fn() {
      // Arrange
      let access = audience([Some(reader())])
      // Act
      let actual = fallback_request(Nil, unavailable, access, request([]))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "Journal unavailable",
          AgentError(None, None, RunNotFound),
        )),
      )
      |> or_fail_with("Expected the journal failure")
    }),
    it(
      "keep the complete signed block and usage after an authorized replay",
      fn() {
        // Arrange
        let assert Ok(original) = shared_history()
        let journal = source("summary")
        let assert Ok(receipt) =
          read_summary(saved_summary(), original, journal)
        // Act
        let replayed =
          replay_summary(receipt.entry, [journal, ..get_sources(original)])
        let assert [AssistantMessage([ProviderItem(data)])] = replayed
        let assert Some(#("compaction", payload)) =
          get_provider_payload(data, for: "anthropic")
        let body = to_string(payload)
        let actual = #(
          receipt.id,
          contains(body, "\"signature\":\"proof\""),
          contains(body, "\"extra\":true"),
          contains(to_string(receipt.usage), "\"input_tokens\":12"),
        )
        // Assert
        actual
        |> should
        |> be_equal(#("receipt", True, True, True))
        |> or_fail_with(
          "Expected provider proof, extension data and complete usage",
        )
      },
    ),
    it("withhold the summary after losing a source or the summary itself", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let journal = source("summary")
      let assert Ok(receipt) = read_summary(saved_summary(), original, journal)
      let assert [_, ..rest] = get_sources(original)
      // Act
      let hidden = replay_summary(receipt.entry, [journal, ..rest])
      let removed = replay_summary(receipt.entry, get_sources(original))
      // Assert
      #(hidden, removed)
      |> should
      |> be_equal(#([], []))
      |> or_fail_with(
        "Expected no mixed or unavailable summary to reach a reader",
      )
    }),
    it(
      "retain ordered edit receipts without altering the earlier summary",
      fn() {
        // Arrange
        let report =
          "{\"applied_edits\":[{\"type\":\"clear_thinking_20251015\",\"cleared_thinking_turns\":2,\"cleared_input_tokens\":50},{\"type\":\"clear_tool_uses_20250919\",\"cleared_tool_uses\":4,\"cleared_input_tokens\":25}]}"
        // Act
        let actual = read_edits(report)
        // Assert
        actual
        |> should
        |> be_equal(Ok([ClearedThinking(2, 50), ClearedTools(4, 25)]))
        |> or_fail_with("Expected separate edit categories in provider order")
      },
    ),
    it("reject an unsigned block, an ordinary stop and a missing summary", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let body = saved_summary()
      let at = source("summary")
      // Act
      let bad =
        read_summary(replace(body, "signature", "missing"), original, at)
      let stop =
        read_summary(replace(body, "compaction", "end_turn"), original, at)
      let empty =
        read_summary(
          replace(
            body,
            "[{\"type\":\"compaction\",\"content\":\"private\",\"signature\":\"proof\",\"extra\":true}]",
            "[]",
          ),
          original,
          at,
        )
      // Assert
      let assert Error(InvalidProviderData(_)) = bad
      let assert Error(InvalidProviderData(_)) = stop
      let assert Error(InvalidProviderData(_)) = empty
      read_edits("{\"applied_edits\":[]}")
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected an explicitly empty observation to remain distinct from a malformed response",
      )
    }),
    it("reject unrecognized edit evidence", fn() {
      // Act
      let result =
        read_edits(
          "{\"applied_edits\":[{\"type\":\"unknown\",\"cleared_input_tokens\":3}]}",
        )
      let actual = case result {
        Error(InvalidProviderData(_)) -> True
        _ -> False
      }
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected an unknown edit to fail decoding")
    }),
    it(
      "send the signed summary before the authorized follow-up with its header",
      fn() {
        // Arrange
        let assert Ok(original) = shared_history()
        let journal = source("summary")
        let assert Ok(receipt) =
          read_summary(saved_summary(), original, journal)
        let view =
          continuation_view(receipt.entry, [journal, ..get_sources(original)])
        // Act
        let assert Ok(wire) = continue_summary(view, request)
        let assert Ok(#(prefix, suffix)) =
          split_once(wire.body, "\"signature\":\"proof\"")
        let actual = #(
          wire.header,
          contains(prefix, "follow up"),
          contains(suffix, "follow up"),
          contains(wire.body, "Question"),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          #("anthropic-beta", "compact-2026-09-04"),
          False,
          True,
          False,
        ))
        |> or_fail_with(
          "Expected a signed summary and follow-up without replaced history",
        )
      },
    ),
    it("reject lost context and an unauthorized message substitution", fn() {
      // Arrange
      let assert Ok(original) = shared_history()
      let journal = source("summary")
      let assert Ok(receipt) = read_summary(saved_summary(), original, journal)
      let view =
        continuation_view(receipt.entry, [journal, ..get_sources(original)])
      let denied = continuation_view(receipt.entry, [])
      // Act
      let absent = continue_summary(denied, request)
      let replaced = continue_summary(view, fn(_) { request([]) })
      // Assert
      #(absent, replaced)
      |> should
      |> be_equal(#(Error(StateMismatch), Error(StateMismatch)))
      |> or_fail_with(
        "Expected no outgoing request after a missing summary or changed messages",
      )
    }),
    it("reject an unrelated private item as compaction proof", fn() {
      // Arrange
      let journal = source("summary")
      let input = source("part")
      let origin = Derived(journal, [input])
      let data =
        create_provider_data(
          provider: "other",
          kind: "compaction",
          payload: object([]),
        )
      let entry = Reply(origin, [Sourced(origin, PrivateItem(data))])
      // Act
      let actual =
        continue_summary(continuation_view(entry, [journal, input]), request)
      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with("Expected a provider-bound summary")
    }),

    it(
      "preserve original coordinates when a fork reuses an item identifier",
      fn() {
        // Arrange
        let original = source("question")
        let fork =
          Source(
            ..original,
            session: SessionId(v5(nil, "fork")),
            run: RunId(v5(nil, "branch")),
          )
        let local = Sourced(Original(fork), UserText("Fork message"))
        let prefix =
          Input(origin("entry"), [
            question(),
            Sourced(origin("secret"), UserText("Private")),
          ])
        let branch = Input(Original(fork), [local])
        let entries = [prefix, branch]
        let selection =
          Selection(entries, from_list([source("entry"), original]))
        // Act
        let assert Ok(view) =
          load_history(
            selection,
            read_selection,
            for: audience([Some(reader())]),
          )
        let actual = #(get_sources(view), get_messages(view))
        // Assert
        actual
        |> should
        |> be_equal(
          #([source("entry"), original], [UserMessage([UserText("Question")])]),
        )
        |> or_fail_with(
          "Expected the original item alone even when the fork reuses its identifier",
        )
      },
    ),
    it("recheck a handoff after clearing the remaining tool result", fn() {
      // Arrange
      let entries = conversation()
      let assert Ok(previous) =
        load_history(entries, read_for_audience, for: audience([]))
      let assert Ok(shared) =
        load_history(
          entries,
          read_for_audience,
          for: audience([Some(reader())]),
        )
      let current =
        Selection(
          entries,
          from_list([
            source("entry"),
            source("question"),
            source("notice"),
            source("reply"),
            source("text"),
            source("call"),
            source("outcome"),
            source("summary"),
          ]),
        )
      // Act
      let assert Ok(after_clear) =
        load_history(current, read_selection, for: audience([Some(reader())]))
      let actual = #(
        get_messages(previous),
        get_messages(shared),
        get_messages(after_clear),
        get_sources(after_clear),
      )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          all_messages(),
          allowed_messages(),
          [
            UserMessage([UserText("Question"), Notice("peer", "received")]),
            AssistantMessage([AssistantText("Start")]),
          ],
          [
            source("entry"),
            source("question"),
            source("notice"),
            source("reply"),
            source("text"),
          ],
        ),
      )
      |> or_fail_with(
        "Expected the handoff to withhold the private summary, cleared tool exchange and their source references",
      )
    }),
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

pub fn fallback_journal() -> #(List(Entry), AudienceAccess) {
  #(conversation(), audience([Some(reader())]))
}

pub fn read_for_audience(
  entries: List(Entry),
  access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  case access == SharedAccess(AllRows(author()), []) {
    True ->
      Ok(Selection(entries, from_list([source("secret"), ..public_sources()])))
    False -> read_shared(entries, access)
  }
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

fn saved_summary() -> String {
  "{\"id\":\"receipt\",\"role\":\"assistant\",\"type\":\"message\",\"stop_reason\":\"compaction\",\"content\":[{\"type\":\"compaction\",\"content\":\"private\",\"signature\":\"proof\",\"extra\":true}],\"usage\":{\"iterations\":[{\"type\":\"compaction\",\"input_tokens\":12}]}}"
}

fn replay_summary(entry: Entry, readable: List(Source)) -> List(Message) {
  let assert Ok(history) =
    load_history(
      [entry],
      fn(entries, _) { Ok(Selection(entries, from_list(readable))) },
      for: audience([Some(reader())]),
    )
  get_messages(history)
}

fn continuation_view(entry: Entry, readable: List(Source)) -> History {
  let turn = Original(source("later"))
  let later = Input(turn, [Sourced(turn, UserText("follow up"))])
  let assert Ok(view) =
    load_history(
      [entry, later],
      fn(entries, _) {
        Ok(Selection(entries, from_list([source("later"), ..readable])))
      },
      for: audience([Some(reader())]),
    )
  view
}

fn cache_prefix() {
  let input = request([])
  CachePrefix(input.model, ShortCache, input.cache_key, <<"ordered":utf8>>, [
    origin("entry"),
    Derived(source("summary"), [source("secret")]),
  ])
}

fn compare_without_read(first, second) {
  reuse_prefix(first, second, audience([]), fn(_, _) { panic })
}

fn saved_state() {
  let turn = request([])
  let previous =
    ProviderState(turn.model.provider, turn.cache_key, "stored", ["summary"])
  StateRecord(
    turn.model,
    previous,
    [Sourced(Derived(source("summary"), [source("secret")]), "summary")],
    from_list([source("summary"), source("secret")]),
  )
}

fn state_for(record: StateRecord, access) {
  case access == audience([]) {
    True -> Ok(Some(record))
    False ->
      Ok(Some(StateRecord(..record, readable: from_list(public_sources()))))
  }
}

fn check_stored_state(row) {
  authorized_state(saved_state().state, request([]), audience([]), fn(_, _) {
    Ok(Some(row))
  })
}

fn check_without_lookup(value) {
  authorized_state(value, request([]), audience([]), fn(_, _) { panic })
}

fn rebuild_for_reader(target: ModelRequest) {
  let stale =
    ProviderState(target.model.provider, target.cache_key, "old-response", [
      "secret",
    ])
  let journal = [
    Reply(origin("reply"), [Sourced(Untraceable, Text("unknown"))]),
    ..conversation()
  ]
  let assert Ok(next) =
    fallback_request(
      journal,
      read_for_audience,
      audience([Some(reader())]),
      ModelRequest(..target, state: Some(stale)),
    )
  next
}
