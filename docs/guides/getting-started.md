# Getting started with Dream Agent

[Run the support inbox](route-a-ticket.html) with local data or [connect a model](connect-a-model.html).

[Usage](#usage) · [Examples](#examples) · [Install the durable schema](#install-the-durable-schema) · [Configure managed startup](#configure-managed-startup) · [Drain a runtime](#drain-a-runtime) · [Plan recovery without dispatch](#plan-recovery-without-dispatch) · [Register versioned agents](#register-versioned-agents) · [Read a provider event stream](#read-a-provider-event-stream) · [Rebuild authorized history](#rebuild-authorized-history) · [Describe operations for tracing](#describe-operations-for-tracing) · [Prepare an Anthropic request](#prepare-an-anthropic-request) · [Read a streamed Anthropic response](#read-a-streamed-anthropic-response) · [Use structured replies and strict tools](#use-structured-replies-and-strict-tools) · [Plan a review](#plan-a-review) · [Ask for data](#ask-for-data) · [Admit a model attempt](#admit-a-model-attempt) · [Encode Responses input](#encode-responses-input) · [Read a Responses stream](#read-a-responses-stream) · [Resume a stored response](#resume-a-stored-response) · [Clear old tool output](#clear-old-tool-output) · [Fork a session with an edit](#fork-a-session-with-an-edit) · [Recover a fork](#recover-a-fork) · [Summarize authorized history](#summarize-authorized-history) · [Sign a Bedrock request](#sign-a-bedrock-request) · [Read a Bedrock event stream](#read-a-bedrock-event-stream) · [Use Claude on Bedrock](#use-claude-on-bedrock) · [Run a Bedrock provider](#run-a-bedrock-provider) · [Discover durable wake-ups](#discover-durable-wake-ups) · [Protect complete text fields](#protect-complete-text-fields) · [Resolve run controls](#resolve-run-controls) · [Record and play model calls](#record-and-play-model-calls) · [Recover a model step](#recover-a-model-step) · [Deliver run events](#deliver-run-events) · [Run protected tool batches](#run-protected-tool-batches) · [Account for a run tree](#account-for-a-run-tree) · [Share organization budgets](#organization-budgets) · [Drive a managed run](#drive-a-managed-run) · [Run a helper](#helper-journals) · [Message a helper](#message-a-helper) · [Compose a team](#typed-teams) · [Share team tasks](#team-tasks) · [Team mailbox](#team-mail) · [Background reports](#background-reports) · [Recover a run](#recover-a-run) · [Prove reservation coverage](#prove-reservation-coverage) · [Open a decision](#open-a-decision) · [Save an answer](#save-an-answer) · [Consume an answer](#consume-an-answer) · [Decision timers](#decision-timers) · [Decision assignment](#decision-assignment) · [Renew a tree lease](#renew-a-tree-lease) · [Decision audit](#decision-audit) · [Store predicates](#store-predicates) · [Managed authority](#managed-authority) · [Helper questions](#helper-questions) · [Transaction scope](#transaction-scope) · [Permission modes](#permission-modes) · [Journal workflow steps](#workflow-steps) · [Recover workflow observations](#workflow-observations) · [Compose stages](#typed-stages) · [Route a request](#route-a-request) · [Draw an agent](#draw-an-agent) · [Preserve workflow versions](#definition-history) · [Call a remote agent](#remote-agent) · [Correlate MCP messages](#mcp-messages) · [Discover the MCP protocol](#mcp-discovery) · [Receive MCP HTTP replies](#mcp-http) · [Connect sandboxed MCP stdio](#mcp-stdio) · [Own a sandbox session](#sandbox-session) · [Use a remote sandbox](#remote-sandbox)

<a id="usage"></a>

## Usage

Standalone turns require no database. For durable integration, the package includes the Dream Migrate file `priv/migrations/1_sessions_runs_steps.sql`. The host controls migration and supplies the effective session order, run driver, definition version and authority. Create the run tree and its root in the same transaction. Its actual root is checked at commit. Store the initial step payload reference separately from its eventual result reference. A finish can supply the result and finish time once. Removing a body leaves the journal fact intact.

The second migration, `2_decisions_timers.sql`, records a role or a versioned harness review policy. The caller supplies the timeline. An empty timeline creates no timer. Each decision timer identifies the decision version it was scheduled against. Before firing, the driver must compare that version with the locked current decision. A new proposal can refer to a new revision without transferring an earlier approval. The schema records evidence references. The application and driver must still verify that evidence and recheck current authority before acting.

The third migration, `3_usage_audit_outbox.sql`, ties each billable attempt to the step that requested it. Record the attempt before dispatch. A missing receipt may leave an unknown cost. For each cost or token cap, its owner must choose `reported_spend` or `reservation`. The migration creates no budget and performs no admission checks.

Audit records and feed entries point to removable content. A feed position orders the lead and its children together. The writer must allocate positions under the feed lock through commit. A step number identifies the source within a session. The visibility field distinguishes public updates from developer diagnostics. Readers must still check authorization before returning any content.

The fourth migration, `4_journal_transactions.sql`, adds the PostgreSQL writer. Call `agent_start_step` with the current owner and generation. It derives the session and definition from the run, allocates the next position under the session lock and records the supplied billable dispatches. Commit the start, authorization and any reservation before sending the request. A returned row is provisional until commit.

In a separate transaction, `agent_finish_step` checks ownership again. Supply the step position, result reference and arrays of charges, audit facts, feed events and work targets. Use empty arrays for absent effects. A failure rolls back the finish and its associated writes. Each target records a durable wake-up for this tree. The functions run with the caller's privileges and acquire locks through commit. They do not claim leases, schedule workers, check business authorization or deliver events.

The fifth migration, `5_run_ancestry.sql`, checks every parent link against the same organization and root. A root has depth zero. A child has its parent's depth plus one, even in a different session. A cycle cannot satisfy these relationships. This invariant is independent of any configured depth budget. The migration validates existing rows and does not rewrite a malformed hierarchy.

The sixth migration, `6_fork_sources.sql`, adds `agent_load_history` and `agent_fork_session`. The trusted adapter supplies the organization, session and currently readable source runs for the audience. Resolve those grants again on every read. Never use a list submitted by an end user as proof of access. An empty set returns no steps. Check content permissions separately when resolving references.

A fork keeps immutable links through an accessible position. New work uses its own local sequence. The history position includes the inherited prefix and stays stable when access changes. Each item identifies its original session, run and sequence, including through nested forks. If a source finishes after the fork, its new result stays out of that snapshot. Before dispatch, reconcile actual effects and approvals against the original records. A snapshot cannot authorize another write.

The seventh migration, `7_driver_state.sql`, provides `agent_load_driver` to reload the driver, execution status, run version and definition version after reconnecting. A run keeps the driver chosen at entry. A manual run stays manual through a wait. The caller chooses return timing separately.

Supply a fresh run version when changing status, turn, definition, agent or terminal result. A version retired by a committed transition cannot become current again on that run. The writer needs select and insert privileges on `agent_retired_run_versions`. The transition must still compare the expected run version under lock and check the tree lease. An ownership change alone does not identify a new execution state.

The eighth migration, `8_review_evidence.sql`, binds a harness evidence reference to an organization, decision, reviewed version, policy identity and version, and the exact action revision where applicable. Keep private material in the harness. Register the reference in `agent_review_evidence` and append the decision record inside the same authorized transaction. Supply the effective decision version and policy on each new record. The writer needs read and insert access to evidence and records, plus permission to lock the decision row for share.

New events capture the effective action from the locked decision. An earlier screen can identify that same action through recorded history. The harness decides whether that screen is still acceptable. A stored reference cannot approve a decision or dispatch an effect. Recheck authority and disposition at save and before use. Rejected submissions can retain the attempted details separately without citing mismatched evidence as verified.

Pre-upgrade references remain in their original history. Never infer an earlier action from the latest decision or reuse an old unbound reference. A downgrade removes the new bindings and action snapshots. Existing role assignments and timers stay intact. An empty timeline needs no timer.

The ninth migration, `9_topic_delivery.sql`, separates publication, delivery and subject mappings from outbound feeds. Store the organization from trusted context. Supply the message key and codec version and keep the body behind `data_ref`. The publisher reference identifies the trusted publication source. For a schedule it points to occurrence metadata without granting anyone a principal. The lookup index supports the host's deduplication policy. The schema sets no deduplication window.

Install migration 41 before relying on the session ordering default. Omit `input_order` when creating a session to share one inbound order across sources, or pass `per_source` to order inputs within each source. Explicit `shared` has the same effect as omission. SQL NULL is invalid. Existing sessions keep their stored choice.

Read the session's ordering on reconnect and handoff. Update `active_agent` without changing `input_order`. A conflicting update fails as a whole. This setting does not order outbound feed events.

Install migration 48 to keep the active speaker through handoff. In the authorized transaction, lock the tree and run, protect the selected binding and update the run with the new pin and version. Call `agent_save_speaker` with the organization, run ID, current worker and generation, newly stored version and expected prior speaker. Supply NULL for a previously unset speaker. Commit the handoff journal, speaker and audit together. A stale version, prior speaker or lease rejects the change.

On a fresh text request, authenticate the caller and check current access to the exact session. Construct `agent_session_authority` inside that transaction from its transaction ID, caller, session, permission evidence reference and verdict. Never accept this proof from a client. Call `agent_load_session_request` with the authenticated caller, session and proof. It locks the session and returns its active reference and order. Withhold the session on denial or a missing result. Resolve a compatible registered text agent and recheck the current audience before using any history. Keep the permission source protected through acceptance. To find pending items, join acceptance to processing on organization, session and accepted position and select those without a processing record.

Install migration 45 to record inbound positions. Grant the trusted writer SELECT and INSERT on `agent_session_inputs` and `agent_input_processing` and permission to lock the session. Call `agent_accept_input` in the authorized acceptance transaction with the organization, session ID, stable source UUID and source item UUID. Reuse the same pair on redelivery. Save the removable content and durable trigger with acceptance. Keep credentials and content out of both identifiers.

Under the session lock, the driver checks eligibility using the stored order and current waits. For shared order compare accepted positions across all sources. For per-source order compare positions within each source. Call `agent_record_processing` with the organization, session ID, accepted position and disposition in the transaction that applies the selection. Processing positions show the actual interleaving. An accepted input without a processing record remains pending. These receipts record the driver's selection. They do not authorize dispatch or choose among eligible sources.

A repeated selection with the same disposition returns the original receipt. Changing that disposition fails with SQLSTATE `55000`. If either position would overflow PostgreSQL `bigint`, roll back the transaction on SQLSTATE `22003`. Existing receipts remain readable.

Install migration 43 for the PostgreSQL publication transaction. In the same transaction, authorize the publisher and call `agent_lock_publication` with the organization, topic and key before reading the accepted history. Resolve duplicate eligibility under the configured policy while holding that lock. Recheck authority before committing. Supply the accepted ID to `agent_save_publication` for reuse, or an explicit new identity and delivery plan for new work.

Each accepted delivery creates a durable wake-up with its message and delivery IDs. A duplicate returns the original ID without another delivery. If delivery creation fails, roll back the publication. Keep payload persistence, session acceptance and audit writes in the same transaction. This storage operation does not choose a deduplication window or implement the session acceptance adapter. Use a trusted writer for the lock and publication tables. Direct inserts bypass this protocol.

Use the opaque subscriber UUID in `agent_ref`. Resolve the session by organization, subscriber and subject. A subjectless message needs a new session. The driver supplies that session. The active agent can change on handoff without changing the original subscription or session order. The delivery trigger reads the publication, so the writer needs read access to `agent_topic_messages` in the same scope.

Under the current tree lease, insert the new run with `caused_by_message` and bind its pending delivery in the same transaction. The database checks the organization, message, subscriber, session and run together at commit. A rollback leaves the original delivery pending. The dispatcher still owns admission, ordering, wake-ups and any related feed entries. Applying the migration starts no work.

The tenth migration, `10_journal_batches.sql`, adds two ways to flush a collected batch. In both, pass the ordered arrays of `agent_batch_start` and `agent_batch_finish`. Use explicit empty arrays for absent work or effects. Each item keeps its trusted organization, run, original worker and generation from collection. A stale claim, duplicate finish or invalid related fact aborts the entire batch. The two arrays of step rows follow the respective input orders. Only a previously committed start can finish.

Install migration 46 for successful execution completion. Start a `run_finished` step under the current tree claim and commit its start before finishing it. Supply `agent_complete_run` with the terminal `agent_batch_finish`, expected run version and fresh version. Keep the original owner and generation on all buffered entries. Flush preceding journal work and complete the run in one transaction. Lock the affected trees in the same order as the batch. Write any required completion publication before commit. A completed execution leaves goal assessment to the evaluator.

The transaction locks the tree, verifies the running version and checks ownership again after updating the run. A lost claim raises SQLSTATE `55000`. Roll back the entire transaction, including charges, audit, feed and wake-ups. Discard stale buffers. The current owner reconstructs pending work from committed history. Use the crash and cancellation paths for their respective outcomes.

Use `agent_flush_journal` inside a transaction to combine the journal writes with authorization, reservations or other required changes. Use transaction-local scope and a trusted database role. Keep the returned rows private and provisional. Release them to callers and allow dispatch only after a successful commit.

For an independent flush, a trusted runtime connection can use a [top-level CALL](https://www.postgresql.org/docs/current/sql-call.html) to `agent_commit_journal`. Supply the two input arrays and null placeholders for its two outputs. The procedure sets runtime scope locally for the existing `agent_runtime` role and commits before returning either array. Both entry points preserve invoker privileges and row security. Report a rejected transaction to every affected caller. If the connection fails around commit, reconcile durable evidence before deciding whether to repeat any operation.

The host still owns admission, collection, caller notification and reconciliation. These SQL routines schedule no work and choose no batch size or interval.

Keep the organization predicate in each user query. Bind the authenticated organization using [transaction scope](#transaction-scope). Only the trusted `agent_runtime` role with transaction-local `dream_agent.scope` set to `runtime` receives the cross-organization path. The application provisions its roles and grants. The host must confine journal writes to trusted code. Direct table writes do not validate worker ownership. See [PostgreSQL row security](https://www.postgresql.org/docs/current/ddl-rowsecurity.html).

One dollar is 1,000,000 microdollars. Add charges before converting. The sample conversion counts whole credits and discards a partial credit by integer division. Supply a different function to choose different rounding. Persist the original amount alongside the converted result for audit.

<a id="examples"></a>

## Examples

### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{add_cost, cents, dollars, format_dollars}

pub fn total() -> String {
  dollars(1) |> add_cost(cents(25)) |> format_dollars()
  // -> "$1.25"
}
```

### Save the exact count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/exact.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{microdollars, microdollars_to_int}

pub fn exact() -> Int {
  microdollars(1250) |> microdollars_to_int()
  // -> 1250
}
```

### Convert once after adding charges <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credits.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{
  type ConvertedCost, type Microdollars, apply_conversion, conversion,
  microdollars, microdollars_to_int,
}

pub fn credits() -> ConvertedCost {
  let rate =
    conversion(unit: "credits", version: "2026-11", convert: cost_to_credits)
  apply_conversion(microdollars(25_000), rate)
  // -> ConvertedCost(2, "credits", "2026-11")
}

fn cost_to_credits(cost: Microdollars) -> Int {
  microdollars_to_int(cost) / 10_000
}
```

Supply disjoint ordinary input, output, cache write and cache read counts. Rates are illustrative and belong to your application. The calculation rounds up each category to whole microdollars. Preserve the price and version alongside each receipt. A missing price leaves the cost unknown. This helper prices tokens only. Track other charges separately.

For Anthropic Messages streams, price the completed response once. Each reported cache counter replaces its prior value. An omitted counter keeps its previous value, while an explicit zero clears it. With the example rates below, seven ordinary input tokens, twelve output tokens, four cache writes and ten cache reads cost 21 + 180 + 15 + 3 = 219 microdollars. Earlier updates reporting two writes and six reads add no separate charge.

For OpenAI Responses streams, the reported input count includes cached tokens. Use the disjoint counts on the completed response. If all ten input tokens are cache reads, ordinary input is zero. With four output tokens and the example rates below, the charge is 3 + 60 = 63 microdollars.

### Configure a versioned price table <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/rates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{dollars, microdollars}
import dream_agent/usage.{type Prices, per_million, price, prices, set_price}

pub fn rates() -> Prices {
  prices(version: "catalog-v1")
  |> set_price(
    provider: "example",
    model: "demo",
    price: price(
      input: per_million(dollars(3)),
      output: per_million(dollars(15)),
      cache_write: per_million(microdollars(3_750_000)),
      cache_read: per_million(microdollars(300_000)),
    ),
  )
}
```

### Distinguish unknown cost from a free request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/usage.{type Cost, Usage, prices, usage_to_cost}

pub fn receipt() -> Cost {
  let usage = Usage(10, 2, 0, 0, 1, 0)
  let table = prices(version: "catalog-v1")
  usage_to_cost(usage, table, provider: "example", model: "demo")
  // -> PriceNotSet("example", "demo", "catalog-v1", usage)
}
```

Use the field builders to describe a static record. Declare each field once and finish with `build_schema`. Field continuations run while the definition is constructed. Use them only to assemble a value. Branching on a field or doing I/O inside a continuation changes what is being described. The internal construction values never become defaults for missing properties.

The generated JSON closes every object. An optional field may be absent. Its declared type still applies when present. The provider adapter can translate this definition into its own strict wire format. Handle `Invalid` before submitting the definition. Its `ConfigInvalid` reason names a duplicate field, a duplicate choice label or a field chain that did not finish with an object.

### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/schema.{
  type Schema, add_optional_field, build_schema, field, integer_schema,
  string_schema,
}
import gleam/option.{type Option}

pub type RefundInput {
  RefundInput(order_id: String, amount_cents: Int, note: Option(String))
}

pub fn refund_input() -> Schema(RefundInput) {
  use order_id <- field("order_id", string_schema(), "The order to refund")
  use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
  use note <- add_optional_field(
    "note",
    string_schema(),
    "Shown to the approver",
  )
  build_schema(RefundInput(order_id:, amount_cents:, note:))
}
```

### Describe a list of verdicts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/choices.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/schema.{type Schema, enum_schema, list_schema}

pub type Verdict {
  Approve
  Block
  Escalate
}

pub fn verdicts() -> Schema(List(Verdict)) {
  enum_schema(#("approve", Approve), [
    #("block", Block),
    #("escalate", Escalate),
  ])
  |> list_schema()
}
```

### Export a schema to JSON <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/schema.{integer_schema, schema_to_json}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn document() -> Result(Json, Error(AgentError)) {
  schema_to_json(integer_schema())
}
```

Pass the original definition to parse_input. A ConfigInvalid identifies a broken definition. An AnswerInvalid locates a bad value with exact keys and zero-based array indices. An omitted optional key gives None. An explicit null fails its declared string or integer type. Treat parser diagnostics and field names as private data.

### Read a typed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/schema.{build_schema, field, integer_schema, parse_input}
import dream_errors.{type Error}

pub fn answers() -> Result(Int, Error(AgentError)) {
  let schema = {
    use amount <- field("amount_cents", integer_schema(), "Amount in cents")
    build_schema(amount)
  }
  parse_input("{\"amount_cents\":250}", using: schema)
}
```

Use the journal codec for private message content. Keep provenance and authorization alongside the payload. Provider matching prevents accidental routing across adapters. It conveys no read permission. JSON objects retain their values and may change key order. Preserve signed bytes inside strings. A Notice remains data from its source and an OutcomeUnknown still requires evidence.

### Read a provider item <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/message.{create_provider_data, get_provider_payload}
import gleam/json.{type Json, string}
import gleam/option.{type Option}

pub fn provider() -> Option(#(String, Json)) {
  let data =
    create_provider_data(
      provider: "example",
      kind: "signature",
      payload: string("abc"),
    )
  get_provider_payload(data, for: "example")
}
```

### Round-trip a message <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, ToolUse, deserialize_message,
  serialize_message,
}
import dream_errors.{type Error}
import gleam/json.{object}

pub fn journal() -> Result(Message, Error(AgentError)) {
  AssistantMessage([
    AssistantText("Checking"),
    ToolUse("c1", "lookup", object([])),
  ])
  |> serialize_message
  |> deserialize_message
}
```

Create the agent independently of authentication. A managed StartCommand carries a binding, a typed input and a current Dream Access principal. The harness authenticates this principal and the runtime must check authority. Creating a command performs no work. Execution summaries omit private content and say nothing about goal achievement. Import reason constructors from dream_agent/outcome and use dream_agent/error for the shared error envelope.

### Report the category of a refusal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refusal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{AgentError, agent_error_to_dream_error, format_error}
import dream_agent/outcome.{AnswerRefused, WrongOrganization}
import dream_errors.{get_kind_name}
import gleam/option.{None}

pub fn refusal() -> #(String, String) {
  let cause = AgentError(None, None, AnswerRefused(WrongOrganization))
  let error = agent_error_to_dream_error(cause)
  #(get_kind_name(error), format_error(cause))
}
```

### Name a standalone agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standalone.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent, get_name}

pub fn standalone() -> String {
  let helper: Agent(Nil, String, String) = agent(name: "helper")
  get_name(helper)
}
```

### Separate execution from assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/outcome.{
  type ExecutionSummary, Completed, TextOutput, outcome_to_summary,
}

pub fn summary() -> ExecutionSummary {
  outcome_to_summary(Completed(TextOutput("private")))
}
```

A provider supplies its own settings and named send and capability functions. The illustrated adapter reports synthetic capabilities and rejects unauthenticated sends. Supply generation settings explicitly. Use a separate private event subject per request. Check provider state against currently permitted sources before reuse. Matching a cache key alone grants no access. Keep settings, raw events and failure details out of public feeds. Treat remaining quota and reset times as observations, never as authorization to send more work.

### Describe an independent adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/adapter.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
import dream_agent/provider.{
  type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
  type Provider, type ProviderSettings, Capabilities, create_settings,
  get_capabilities, provider,
}
import gleam/erlang/process.{type Subject}

pub fn adapter() -> Provider {
  provider(
    name: "example",
    settings: create_settings(),
    send: send_request,
    describe: features,
  )
}

pub fn capabilities() -> Capabilities {
  get_capabilities(adapter(), "example-model")
}

fn features(_model_id: String) -> Capabilities {
  Capabilities(
    context_tokens: 8192,
    forced_tool_use: False,
    structured_output: True,
    automatic_cache: False,
    server_compaction: False,
    holds_state: False,
  )
}

fn send_request(
  _settings: ProviderSettings,
  _request: ModelRequest,
  _events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  Error(CredentialsRejected)
}
```

### Read an explicit endpoint <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{create_settings, get_base_url, set_base_url}
import gleam/option.{type Option}

pub fn settings() -> Option(String) {
  create_settings() |> set_base_url("https://example.invalid") |> get_base_url
}
```

### Pass credentials to the adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{
  add_secret_header, create_settings, get_secret_headers,
}

pub fn headers(token: String) -> List(#(String, String)) {
  create_settings()
  |> add_secret_header("authorization", token)
  |> get_secret_headers
}
```

### Correlate an adapter response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/provider.{
  type ModelEvent, type ModelReceipt, type ModelRequest, type Provider,
  run_request,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn dispatch(
  request: ModelRequest,
  adapter: Provider,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  run_request(request, adapter, events: events)
}
```

## Bind a managed agent

Use a stable UUID from a trusted registration. Keep it when the display name changes and issue a distinct identity for a different agent, even if the name is reused. Save the UUID with the run and resolve it in the current scope for the selected definition version. A missing or ambiguous binding fails lookup. The typed error retains the reference and its public message omits it.

Pass a binding to StartCommand. The harness checks whether the reference is registered and whether the current actor may act through it. A UUID supplied by a client proves neither. A standalone definition needs no registration.

### Use the same identity for a delegation rule and its actor <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registration.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{
  type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
  create_agent_ref, through,
}
import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
import dream_uuid.{type Uuid}

pub fn registration(
  stored_id: Uuid,
  by person: Principal,
) -> #(Matcher, Actor) {
  let definition: Agent(Nil, String, String) = agent(name: "Support")
  let support =
    create_binding(definition, reference: create_agent_ref(stored_id))
  let key = get_agent_ref(support)
  #(through(anyone(), key), Actor(ForPerson(person), [key]))
}
```

### Look up a definition in the current registry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/resolve_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn resolve_agent(
  reference: AgentRef,
  in bindings: List(AgentBinding(services, input, output)),
) -> Result(String, Error(AgentError)) {
  use binding <- try(find_binding(reference, in: bindings))
  Ok(get_name(get_agent(binding)))
}
```

## Run typed tools

Register a named handler together with its input schema. A single tool definition can serve many calls. The harness verifies authority, binds the effective arguments to the approved revision and supplies the invocation and services independently. Run the handler only after these checks. The provider sees the definition alone.

Reuse an ActionRef for the same intended effect across attempts or runs. Issue a new reference for a second intentional effect even if the arguments match. A provider call ID only correlates a message. The integration must send the right key and check business preconditions at the destination. The framework cannot guarantee those external checks.

The execution helper returns a typed schema error before invoking the handler on bad input. A handler refusal is a Rejected reply. No retry is scheduled. Authorize a lookup separately. Its callback reads evidence without invoking the write. Missing evidence and a missing callback are distinct. The chosen evaluator remains responsible for judging the goal.

### Inject a greeting per call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/echo_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
  text_output, tool,
}

pub fn echo_tool() -> Tool(String) {
  tool(
    name: "greet",
    description: "Greet a person",
    input: string_schema(),
    run: greet,
  )
  |> set_read_only
}

fn greet(
  name: String,
  _call: ToolCall,
  greeting: String,
) -> Result(ToolOutput, ToolFailure) {
  Ok(text_output(greeting <> " " <> name))
}
```

### Inspect independent destination guarantees <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarantees.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/action.{type DestinationCapabilities}
import dream_agent/tool.{
  type Tool, type ToolContract, IdempotentByKey, get_contract,
  set_destination_capabilities, set_idempotency,
}

pub fn guarantees(
  operation: Tool(services),
  destination: DestinationCapabilities,
) -> ToolContract {
  operation
  |> set_idempotency(IdempotentByKey)
  |> set_destination_capabilities(destination)
  |> get_contract
}
```

### Register a separate status reader <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/status_reader.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/action.{
  type ActionRef, type Lookup, type LookupContext, Inconclusive, Observed,
}
import dream_agent/goal.{type EvidenceRef}
import dream_agent/tool.{type Tool, type ToolFailure, set_action_status}
import gleam/dict.{type Dict, get}

pub type Receipts =
  Dict(ActionRef, EvidenceRef)

pub fn status_reader(operation: Tool(Receipts)) -> Tool(Receipts) {
  set_action_status(operation, read: read_receipt)
}

fn read_receipt(
  action: ActionRef,
  _context: LookupContext,
  receipts: Receipts,
) -> Result(Lookup, ToolFailure) {
  case get(receipts, action) {
    Ok(receipt) -> Ok(Observed([receipt]))
    Error(Nil) -> Ok(Inconclusive([]))
  }
}
```

### Inspect the provider definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advertisement.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/tool.{type Tool, get_definition}
import dream_errors.{type Error}

pub fn advertisement(
  operation: Tool(services),
) -> Result(ToolDefinition, Error(AgentError)) {
  get_definition(operation)
}
```

### Run an authorized tool call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/invocation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolOutput, type ToolReply, run_tool,
}
import dream_errors.{type Error}

pub fn invocation(
  operation: Tool(services),
  call: ToolCall,
  services: services,
  input: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  run_tool(operation, call, services, arguments: input)
}
```

### Read the status of an authorized action <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/action.{type ActionRef, type Lookup, type LookupContext}
import dream_agent/tool.{type Tool, type ToolReply, run_lookup}

pub fn observation(
  operation: Tool(services),
  action: ActionRef,
  context: LookupContext,
  services: services,
) -> ToolReply(Lookup) {
  run_lookup(operation, action, context, services)
}
```

### Encode a JSON result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/structured_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/tool.{type ToolOutput, json_output}
import gleam/json.{int, object}

pub fn structured_output(amount: Int) -> ToolOutput {
  json_output(object([#("amount", int(amount))]))
}
```

## Inspect a model-backed definition

A model value describes the provider, model ID and options. Construct it without credentials or a live runtime. Call validate_agent to inspect the model-facing instructions, ordered tool definitions and optional output schema. Inspection performs no model call or tool invocation. Validate every tool and the answer schema before dispatch.

The text model begins with a string input and a string output. Give it a pure input function to describe a different type or a schema to parse a structured answer. The prompt description can be lossy. Persist the original typed input separately when the harness requires recovery.

The same definition can be bound to a registered reference for managed work. Resolve that reference and authorize the caller before invoking anything. Validation alone makes no assertion about registration, permission or completed work.

### Define a text agent without starting a provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/assistant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent, instructions, model}
import dream_agent/provider.{Model, ModelOptions}

pub fn assistant() -> Agent(Nil, String, String) {
  agent(name: "translator")
  |> model(Model("example", "small", ModelOptions([])))
  |> instructions("Translate the given sentence.")
}
```

### Describe a typed input and require an integer response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/calculator.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent, input, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import gleam/int.{to_string}

pub fn calculator(selected: Model) -> Agent(Nil, Int, Int) {
  agent(name: "double")
  |> model(selected)
  |> input(describe_number)
  |> output(integer_schema())
}

fn describe_number(number: Int) -> String {
  "Double " <> to_string(number)
}
```

### Inspect tools with the same service type <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/equipped.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_tool, get_tools}
import dream_agent/tool.{type Tool}

pub fn equipped(
  definition: Agent(services, input, output),
  action: Tool(services),
) -> List(Tool(services)) {
  definition |> add_tool(action) |> get_tools
}
```

### Inspect a managed definition locally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/inspect_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{
  type AgentBinding, type ModelDefinition, get_agent, validate_agent,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn inspect_definition(
  binding: AgentBinding(services, input, output),
) -> Result(ModelDefinition, Error(AgentError)) {
  validate_agent(get_agent(binding))
}
```

### Prepare the model input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, format_input}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn question(
  definition: Agent(services, input, output),
  value: input,
) -> Result(String, Error(AgentError)) {
  format_input(definition, value)
}
```

### Read the typed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, parse_output}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn answer(
  definition: Agent(services, input, output),
  raw: String,
) -> Result(output, Error(AgentError)) {
  parse_output(definition, raw)
}
```

## Script provider exchanges

Use a fresh script per test. Supply the complete expected request and either a response or a typed provider failure for each exchange. The caller supplies capabilities and usage. Inspect the observed requests in a private test process. The scripted adapter provides terminal responses and performs no external work. Provider routing and prior-state checks still happen before the adapter.

The provider compares the complete typed request in order. JSON fields use the encoded representation supplied by the fixture. Use matching encoders when building requests. An unexpected request leaves the expected exchange pending. A scripted failure consumes its exchange. Exhaustion always returns a typed failure. No real provider is consulted.

The script is owned by the creating test process. Stop it explicitly for earlier cleanup. Check the observer’s Closed event for unconsumed exchanges. A stopped script cannot fall back to a live request.

### Route to a local model <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scripted_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/mock_model.{create_mock_model}
import dream_agent/provider.{type Model, ModelOptions}

pub fn scripted_model() -> Model {
  create_mock_model(id: "orders", options: ModelOptions([]))
}
```

### Use a private observer for a scripted provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scenario.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/mock_model.{
  type Exchange, type Script, type ScriptEvent, create_mock_provider,
  start_script,
}
import dream_agent/provider.{type Capabilities, type Provider}
import gleam/erlang/process.{type Subject}

pub fn scenario(
  exchanges: List(Exchange),
  observed: Subject(ScriptEvent),
  describe: fn(String) -> Capabilities,
) -> #(Script, Provider) {
  let script = start_script(exchanges, observed:)
  #(script, create_mock_provider(script, describe:))
}
```

### Stop a script when the test is done <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/finish_fixture.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/mock_model.{type Script, stop_script}

pub fn finish_fixture(script: Script) -> Nil {
  stop_script(script)
}
```

### Expect a text response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/final_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/mock_model.{type Exchange, Exchange, create_text_reply}
import dream_agent/provider.{type ModelRequest}
import dream_agent/usage.{type Usage}

pub fn final_exchange(expected: ModelRequest, usage: Usage) -> Exchange {
  let response =
    create_text_reply("Order shipped.", message_id: "answer", usage:)
  Exchange(expected, Ok(response))
}
```

### Script a tool proposal without running it <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/mock_model.{type Exchange, Exchange, create_tool_reply}
import dream_agent/provider.{type ModelRequest}
import dream_agent/usage.{type Usage}
import gleam/json.{type Json}

pub fn tool_exchange(
  expected: ModelRequest,
  arguments: Json,
  usage: Usage,
) -> Exchange {
  let response =
    create_tool_reply(
      name: "lookup",
      arguments:,
      call_id: "call",
      message_id: "proposal",
      usage:,
    )
  Exchange(expected, Ok(response))
}
```

## Inspect a pending step

The caller supplies a distinct reference for each local execution. Creating a state validates the model definition and prepares the first prompt with the author's pure formatter. Repeated inspection of this snapshot performs no work. A model plan carries ordered messages and schemas. The harness owns credentials, dispatch, spending and authorization.

A request fixes the answer type. A matching answer or a typed failure can be wrapped in a reply without advancing the original state. Treat all proposed work as private. The durable driver must verify identity and authority independently.

### Inspect the first plan without a runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/first_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type Plan, create_state, get_plan}
import dream_errors.{type Error}

pub fn first_plan(
  agent: Agent(services, input, output),
  value: input,
  reference reference: String,
) -> Result(Plan(output), Error(AgentError)) {
  create_state(agent, input: value, reference:) |> get_plan
}
```

### Read the proposed model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/inspect_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{type ModelResponse}
import dream_agent/turn.{type ModelWork, type StepRequest, get_request_input}

pub fn inspect_work(
  request: StepRequest(ModelWork, ModelResponse),
) -> ModelWork {
  get_request_input(request)
}
```

### Bind an observed response to the request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/model_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{type ModelResponse}
import dream_agent/turn.{
  type ModelWork, type Reply, type StepRequest, create_reply,
}

pub fn model_answer(
  request: StepRequest(ModelWork, ModelResponse),
  answer: ModelResponse,
) -> Reply {
  create_reply(request, result: Ok(answer))
}
```

Use the exact request returned by `get_plan`. A newly created state has a fresh local identity, even with the same reference and an identical public schema. Keep the state and the request together. After recovery, rebuild the request against the pinned definition and check the recorded evidence before constructing a new reply. Keep the original state if `apply_reply` returns an error. Save the successor on success. An immutable copy of an earlier state can still be advanced independently. Your driver owns serialization and duplicate protection.

### Inspect the successor after a reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type Plan, type Reply, type State, apply_reply, get_plan,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn advance(
  current: State(services, output),
  reply: Reply,
) -> Result(Plan(output), Error(AgentError)) {
  use next <- try(apply_reply(current, reply))
  get_plan(next)
}
```

Inspect the provider stop reason in the harness. A complete turn combines the assistant text in order and passes it to the agent’s output reader. A tool request exposes the proposals in order, with the available declarations. Keep reasoning and provider-specific data out of the final value. Refusals, paused or incomplete generations and inconsistent stop reasons cannot produce a final value. Handle them in the harness. Submitting one as a complete answer returns `IncompatibleAnswer`. A provider error supplied through `create_reply` retains its original typed cause. A local request key changes on every transition, including separate branches from one state.

For structured model output, the same schema describes the request and reads the answer. Choose `NoCorrections` to validate only the original answer without a feedback function. Choose `AllowCorrections(count, feedback)` to permit additional answers. Zero and negative counts fail before planning. Keep the returned turn across calls so that tools and repeated inspections do not replenish the allowance.

### Check a reply with a correction policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type CheckedStep, type CorrectionPolicy, type Plan, type Reply, type State,
  apply_checked_reply, create_checked_turn, get_checked_plan,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn check_answer(
  state: State(services, output),
  corrections: CorrectionPolicy,
  answer: fn(Plan(output)) -> Reply,
) -> Result(CheckedStep(services, output), Error(AgentError)) {
  use turn <- try(create_checked_turn(state, corrections:))
  use plan <- try(get_checked_plan(turn))
  apply_checked_reply(turn, answer(plan))
}
```

Use `get_checked_plan` after each `NextTurn`. Recheck access, budgets, input safety and cancellation for every model call. When enabling corrections, supply a pure feedback function that selects safe guidance from the field path and fault. Treat unknown field names and parser diagnostics as untrusted. The correction plan keeps the original schema and adds only the returned guidance. It excludes the invalid draft. Return an error to withhold feedback.

On `InvalidOutput`, persist the `OutputInvalid` outcome with the number of answers including the initial one. Keep the fault private. Publish only the authorized execution summary. A transport failure, guardrail refusal or mismatched reply stays an error. Plain `apply_reply` retains its original validation behavior.

Answer every proposal exactly once with its call ID and tool name. Include refusals, failures, cancellations and unknown outcomes as individual results. The transition checks the complete set before building a new model request. It restores proposal order and retains the assistant message that requested the batch. A missing, duplicate or foreign result returns `InvalidToolResults` and leaves the batch pending. The harness still owns authorization, dispatch and any external reconciliation.

For an interrupted batch, authorize the transcript and match durable action evidence to the original proposals. Use `RecordedResult` for known results, `NotDispatched` only for confirmed non-starts and `UnconfirmedEffect` when a write might have happened. Never infer non-dispatch from a missing receipt. Reconstruct against the current local request with `create_interrupted_reply`. Persist the evidence separately. A reply cannot restart a cancelled run. Resume requires an explicit authorized transition.

### Reconstruct a cancelled tool batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/interrupted_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type Interruption, type Reply, type StepRequest, type ToolBatch,
  type ToolBatchResult, create_interrupted_reply,
}
import dream_errors.{type Error}

pub fn interrupted_reply(
  request: StepRequest(ToolBatch, ToolBatchResult),
  evidence: List(Interruption),
) -> Result(Reply, Error(AgentError)) {
  create_interrupted_reply(request, evidence: evidence)
}
```

A harness can prepare a standalone stage or a suspended question. Resolve the stage operation and schema together from your versioned registry. The state retains that schema in memory. Check the result against the request's definition version, step key and schema by calling `apply_reply`. A different version or key returns `IncompatibleAnswer`. Invalid data retains the typed schema fault. Rebuilding a state creates a new local identity. For input, derive the displayed schema and reader from the same typed definition. A successful answer supplies data only. Check permission separately before invoking a tool.

### Prepare a stage with its pinned answer type <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{DefinitionVersion}
import dream_agent/schema.{string_schema}
import dream_agent/turn.{type State, StageWork, create_stage_state}
import gleam/json.{int}

pub fn order_stage(
  order: Int,
  reference reference: String,
) -> State(Nil, String) {
  let work =
    StageWork(
      DefinitionVersion("orders-v1"),
      "lookup",
      "order_status",
      int(order),
    )
  create_stage_state(work, output: string_schema(), reference:)
}
```

### Ask for data independently of approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/schema.{integer_schema}
import dream_agent/turn.{type State, create_input_state}

pub fn order_question(reference reference: String) -> State(Nil, Int) {
  create_input_state(
    question: "Which order?",
    answer: integer_schema(),
    reference:,
  )
}
```

<a id="install-the-durable-schema"></a>

## Install the durable schema

Run `gleam run -m dream_agent/migration -- copy --to priv/migrations` in the host project with its migration folder in place. Review and commit the new files, then use Dream Migrate to apply them. The command never connects to a database. Each new file gets the next UTC second in package order, starting at the time of the copy. It identifies previous copies by their Dream Agent number and leaves their bytes alone. A future stamp or a collision with the first new stamp produces a typed error before writing. Dream Migrate requires unique timestamps.

Before starting workers, read the single version from `agent_schema_version` and pass it to `validate_schema`. Both older and newer versions return `SchemaOutOfDate` with the installed and required versions. Treat an unreadable or absent row as a storage failure. Standalone turns require no schema.

### Check the installed schema <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/installed.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/migration.{validate_schema}
import dream_errors.{type Error}

pub fn installed(version: Int) -> Result(Nil, Error(AgentError)) {
  validate_schema(version)
}
```

### Preview the UTC migration names <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/planned.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/migration.{type Copy, build_copies}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn planned(
  names: List(String),
  at now: Timestamp,
) -> Result(List(Copy), Error(AgentError)) {
  build_copies(names, at: now)
}
```

### Copy into an application folder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/copied.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/migration.{copy_migrations}
import dream_errors.{type Error}

pub fn copied(folder: String) -> Result(List(String), Error(AgentError)) {
  copy_migrations(folder)
}
```

### Call the copy command from a host CLI <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/command_copy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/migration.{run_command}
import dream_errors.{type Error}

pub fn command_copy(folder: String) -> Result(List(String), Error(AgentError)) {
  run_command(["copy", "--to", folder])
}
```

<a id="configure-managed-startup"></a>

## Configure managed startup

Use `validate_runtime` for a standalone preflight. It validates the supervision settings and agent registrations before invoking the schema reader. On success it returns the registry without starting a process. Standalone agent steps need no runtime configuration.

Supply both supervision settings. Use `StopOnFirstRestart(period_seconds: period)` to shut down the supervisor the first time a child needs a restart. Use `AllowRestarts(restarts: count, period_seconds: period)` to allow a positive count of restarts. Both require a positive period in seconds. They never authorize replaying a model request or tool action. Choose `NoShutdownGrace` to send the shutdown signal without waiting or `ShutdownGrace(milliseconds: duration)` for a positive grace interval. It is separate from the deadline for draining a run. The [OTP supervisor contract](https://www.erlang.org/doc/apps/stdlib/supervisor.html) describes these settings.

Give the schema reader read access to `agent_schema_version`. Read the committed `version` on every start, including after a restart. Return a typed error if the read fails. The startup check never applies migrations.

After validating the schema, the managed runtime calls `run_isolation_probe` before registration on each start. Use migration 27 and call `agent_probe_isolation` with a fresh UUID on a clean connection under the actual scoped role. The role needs permission to insert and read sessions. If protected queries use multiple roles or pools, check each one before reporting success. Keep this check out of standalone agent steps.

The invoker function writes a synthetic session, verifies that its own organization can read it and then switches to a different organization. It deliberately reads by ID alone. It also checks forced row security on the session table. An inner rollback removes the test row and restores both settings. Keep the role and search path identical to ordinary operation. The probe checks the live session policy. Migration tests inspect all tenant tables.

Map the database result `isolated` to `Isolated`, `hidden` to `Unsafe(HiddenProbe)`, `exposed` to `Unsafe(ExposedProbe)` and `inactive` to `Unsafe(InactivePolicy)`. Preserve database errors, missing results or decoding failures as typed errors. Never reuse an earlier success. A failure prevents registration and preserves its cause. Stop callers of the probe before rolling back migration 27.

Supply `idle` explicitly in every `RuntimeConfig`. Choose `ParkImmediately` or `KeepWarmFor(duration)`. The duration must be positive. Zero and negative durations return `InvalidWarmDuration` before the runtime checks storage or isolation. Use the committed wait and original worker identity to schedule parking. An old wake timer must not park a resumed run or a different wait. Flush required journal entries and commit the park before discarding local state. Keep renewing the tree lease while another worker remains active or warm.

### Read the worker idle policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/idle_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/runtime.{type IdlePolicy, type Runtime, get_idle_policy}

pub fn idle_policy(runtime: Runtime(services)) -> IdlePolicy {
  get_idle_policy(runtime)
}
```

Call `get_idle_action` after the wait commits and on timer delivery. Measure elapsed time from the original wait with a monotonic clock. For `StayWarm`, schedule the remaining duration. Discard `IgnoreTimer` without touching the worker. For `ParkWorker`, pass the original identity to `agent_park_process` under current authorization. A timer result is never evidence that a worker still owns the tree.

### Check a waiting worker before parking <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parking.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/runtime.{
  type IdleAction, type Runtime, type WaitingWorker, get_idle_action,
}
import gleam/option.{type Option}
import gleam/time/duration.{type Duration}

pub fn parking(
  runtime: Runtime(services),
  original: WaitingWorker,
  current: Option(WaitingWorker),
  elapsed: Duration,
) -> IdleAction {
  get_idle_action(runtime, waiting: original, current:, elapsed:)
}
```

### Validate managed startup before starting processes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/runtime_preflight.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Config, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type IdlePolicy, type Isolation, type RegistryShutdown, type RestartPolicy,
  RuntimeConfig, validate_runtime,
}
import dream_errors.{type Error}

pub fn runtime_preflight(
  agents: Config(services),
  services: services,
  load_schema_version: fn(services) -> Result(Int, Error(AgentError)),
  run_isolation_probe: fn(services) -> Result(Isolation, Error(AgentError)),
  restart: RestartPolicy,
  registry_shutdown: RegistryShutdown,
  idle: IdlePolicy,
) -> Result(Registry(services), Error(AgentError)) {
  RuntimeConfig(
    agents:,
    services:,
    load_schema_version:,
    run_isolation_probe:,
    restart:,
    registry_shutdown:,
    idle:,
  )
  |> validate_runtime
}
```

Create a name once at boot for each configured runtime. A name binds the validated registrations and the services to one local OTP process group scope. Creating a name allocates an atom that lives for the life of the VM. Keep names within the trusted application and reuse them across restarts. Only supervisor process IDs enter the group.

For a script or worker, call `start_runtime`. Its parent monitors the calling process and isolates startup failures. For a hosted service, give the child specification to the application's supervisor. Its restart policy applies to the runtime root. Either path checks the installed schema at each start. Supply services the reader can use from a different process. The OTP child interface reports a safe startup message. Direct callers get the typed error.

Use the name for lookup and the returned handle to stop a particular instance. A host configured to restart the root may immediately replace it. To retire a hosted runtime, remove it through the host supervisor. Keep run draining and durable ownership checks separate from process shutdown.

### Name a runtime at boot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/named_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type RuntimeConfig, type RuntimeName, create_runtime_name,
}
import dream_errors.{type Error}

pub fn named_definition(
  config: RuntimeConfig(services),
) -> Result(RuntimeName(services), Error(AgentError)) {
  create_runtime_name(config)
}
```

### Start a runtime for the calling process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, type RuntimeName, start_runtime}
import dream_errors.{type Error}

pub fn local_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  start_runtime(name)
}
```

### Attach the runtime to an application tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hosted_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/runtime.{type RuntimeName, build_runtime_child}
import gleam/otp/static_supervisor.{type Supervisor}
import gleam/otp/supervision.{type ChildSpecification, type Restart}

pub fn hosted_runtime(
  name: RuntimeName(services),
  restart: Restart,
) -> ChildSpecification(Supervisor) {
  build_runtime_child(name, restart:)
}
```

### Locate the current runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/locate_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, type RuntimeName, find_runtime}
import dream_errors.{type Error}

pub fn locate_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  find_runtime(name)
}
```

### Read the registrations for a turn <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/runtime_snapshot.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Registry}
import dream_agent/runtime.{type Runtime, get_registry}

pub fn runtime_snapshot(runtime: Runtime(services)) -> Registry(services) {
  get_registry(runtime)
}
```

### Stop a selected runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stop_selected.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, stop_runtime}
import dream_errors.{type Error}

pub fn stop_selected(
  runtime: Runtime(services),
) -> Result(Nil, Error(AgentError)) {
  stop_runtime(runtime)
}
```

<a id="drain-a-runtime"></a>

## Drain a runtime

Install migration 37. Give each live runtime instance a unique owner ID. In the trusted driver, take the shared admission lock with `agent_require_admission` before accepting a run, a new message or a claim. Keep that transaction open through acceptance. Only the runtime role in runtime scope can change the server record. Keep this role and direct writes to the coordination tables out of application users, models and tools.

### Close runtime intake <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/close_intake.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type DrainReceipt, type DrainStore, type Runtime, start_drain,
}
import dream_errors.{type Error}

pub fn close_intake(
  runtime: Runtime(services),
  store: DrainStore(services, transaction),
  operator: Principal,
) -> Result(ManagedResult(DrainReceipt), Error(AgentError)) {
  start_drain(runtime, store, by: operator)
}
```

Use `DrainStore` with the live authority store. In its transaction bind the exact runtime handle to the owner ID, verify current authority over the **whole server** and persist the audit reference with `agent_begin_drain`. Organization access alone is insufficient on a shared server. Reject a stale binding. Roll back on error. A repeated authorized request returns the original receipt. A replacement instance gets a new ID.

After commit, `start_drain` confirms closed intake. It does not wait for processes to stop. Keep renewing the tree while a child finishes, even with its lead parked. Finish admitted work, persist completed steps, costs and any remaining triggers, and record each process ending under the current generation. Use `drained` only for a clean exit. A process death without release requires crash accounting.

Use migration 49 to park a waiting process independently of a server drain. A warm process retains its registration. When the driver decides to park, flush the journal and call `agent_park_process` with organization, run, server, generation, run version and process identity. Commit before discarding local state. A false result records the exit and retains the lease for other work. Keep renewing while another process runs or stays warm. True records the release of the whole tree. Stop renewing after commit. Neither case changes the crash count.

Run renewal from the tree owner independently of the lead process. During a drain, an open child registration still prevents release. Record each child exit with its own process ID and current run version. Replaying a confirmed death charges that run once. The same exit cannot later be reported as clean. On rollback keep renewing under the original claim. After a committed release a new owner must claim a new generation before continuing.

To reactivate a fully parked tree, authorize the committed trigger, verify the specific wait, session order and capacity under lock and use `agent_claim_parked_work` in the same transaction. Supply the tree, new server, explicit lease duration, trigger and automatic target with its current run version. The claim and wake-up commit together. A missing, uncommitted or already claimed trigger cannot start work. Use the returned generation only after commit. Rebuild from authorized durable history. A manual run still requires an explicit step.

Call `agent_release_tree` with the remaining automatic work. The transaction checks all members for live processes, returns claimed wake-ups to the queue, requires ready work for each runnable automatic member, records the release and clears the lease. Keep manual runs under caller control. Preserve existing waits. If the transaction fails, the ownership and queue changes roll back together.

Install migration 51 for shared cost admission. In the trusted writer transaction, lock the current tree, check authority, load every applicable budget and record the billable attempt. Pass its organization, attempt ID, worker, generation, price version and complete array of `agent_budget_charge` values to `agent_admit_budgets`. Each entry carries the exact budget terms and conversion evidence. Derive bounds from trusted pricing. The database cannot discover omitted harness policy or validate provider promises. Roll back the dispatch transaction on error. Send only after commit.

Admission locks budgets in ID order across independent trees. Reservations include outstanding exposure and require a bound. Reported spending checks receipts alone, so concurrent work can overshoot. Keep all receipts visible. Resolve incompatible historical units before admitting more work. A fixed snapshot can receive a serialization error under contention. Never treat it as approval.

Migration 60 adds `agent_settle_charge(tenant, member, worker, claim, charge)`. Authenticate the caller, verify the provider receipt against the original attempt, and use the original pricing and conversion versions. Bind the organization and hold current tree ownership even when the run has finished. A new owner can reconcile a late charge without resuming the run. Keep unresolved exposure until verified amounts are available. Use the same transaction as the journal write when settling ordinary work. The trusted writer needs read access to attempts and usage, insert on usage and the budget and exposure update privileges used for accounting.

Replay identical evidence to recover the original usage ID after an uncertain commit. A conflicting report fails. Use `agent_charge_breaches(tenant, attempt)` to inspect actual charges above their original bounds. Retain both the usage and its exposure basis. A breach never reduces a charge to the reserved amount.

Install migration 53 for ordered topic delivery. Grant trusted publishers insert and select on `agent_delivery_sources`. All writers that bind delivery sessions need select on those sources. Ordered writers also need the session lock and input receipt privileges. Under the same publication lock and current authorization, pass `agent_save_ordered_publication` the original publication information and an array of `agent_ordered_delivery` values. Each adds the harness's stable source reference to the delivery ID, subscriber and optional session. Supply the prior publication ID only after verifying reuse under the configured policy.

A bound delivery takes its session position in the publication transaction. Resolve unbound subjects under lock and set the session on the pending delivery before evaluating its position. The first binding records the position with the original source and delivery ID. Processing remains separate. The older publication function does not add these receipts. Preserve its earlier delivery history without inventing a source.

Install migration 52 before accepting remote waits. Grant transition writers insert and authorized observers select on `agent_wait_history`. Keep direct writes private to trusted journal code. Pass the original accepted run version and the caller’s explicit return condition to `agent_observe_run` after checking the accepted state itself. Recheck current access on each fresh snapshot, including after reconnect. Load the authorized run at the returned version, never the latest state as a substitute. A missing result supplies no evidence of a matching transition. Keep the previous observer for waits accepted before installation because missing history cannot be inferred.

An `on_pause_or_finish` observer can recover the first committed pause after a rapid resume. An `on_finish` observer continues through pauses. The function returns version identifiers only, without changing the driver or authorizing disclosure. Do not depend on notification delivery.

For existing run targets, install migration 50. Reserve actual capacity in the trusted driver before claiming work. Under current authorization and session eligibility checks construct `agent_work_admission` with this transaction ID, organization, worker, tree, trigger, target, run version, observed generation, reservation reference and eligibility. Hold those checks and the reservation through commit. Never construct admission from a notification or caller input. The database checks the proof and locks the target. The driver enforces its configured capacity and owns reservation accounting.

Call `agent_claim_eligible_work` with the admission and explicit lease duration. A missing reservation, blocked row, ineligible target or mismatched claim returns NULL. Return unused capacity and leave the target discoverable. Recheck when capacity returns. A live owner can claim another trigger without changing its generation. An expired claim can transfer unfinished work. After commit, use the returned generation. Keep a manual target ready for explicit advance. Continue to observe the original caller's return choice independently of the worker that acquired the claim.

A successor needs its own valid tree claim. Under the new generation, verify capacity, permissions and session eligibility before `agent_claim_wakeup`. An empty result means no ready work was taken. Reuse the committed journal, including a completed model result. Reconcile any outstanding effect before dispatch. The driver controls shutdown and scheduling separately.

<a id="plan-recovery-without-dispatch"></a>

## Inspect local workers

In the managed worker, wrap each active operation in `run_with_activity`. Use the trusted run snapshot and its registered operational path. Supply only approved identifiers and names. Keep prompts, arguments, results and exception text out of labels. The runtime masks its configured secrets in paths and activity labels before registration.

### Report a provider wait while the worker is live <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/provider_activity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/outcome.{ProviderTurn}
import dream_agent/runtime.{type Runtime, WaitingFor, run_with_activity}
import dream_errors.{type Error}

pub fn provider_activity(
  run: Run,
  runtime: Runtime(services),
  wait: fn() -> value,
) -> Result(value, Error(AgentError)) {
  run_with_activity(
    run,
    runtime,
    path: "lead/helper",
    doing: WaitingFor(ProviderTurn),
    during: wait,
  )
}
```

Use `run_traced_activity` in place of `run_with_activity` for a model or tool operation with an explicit parent trace. Supply `TraceModel(model)` or `TraceTool(name, call_id)` from the authorized dispatch. Pass the resulting context to any helper. Registration precedes the span. A refused registration starts neither the span nor the callback. The runtime filters configured secrets before the exporter applies its own filter. The span receives operational labels only, even with checked content enabled. The call ID stays in the local registry.

### Trace a live model or tool operation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/traced_activity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/runtime.{
  type Runtime, type TracedActivity, run_traced_activity,
}
import dream_agent/trace.{type Trace}
import dream_errors.{type Error}

pub fn traced_activity(
  run: Run,
  runtime: Runtime(services),
  parent: Trace(handle),
  activity: TracedActivity,
  work: fn(Trace(handle)) -> Result(value, Error(AgentError)),
) -> Result(value, Error(AgentError)) {
  run_traced_activity(
    run,
    runtime,
    path: "lead/helper",
    doing: activity,
    parent: parent,
    during: work,
  )
}
```

Leave the scope when the worker parks or finishes. Waiting for a provider while still running is visible. A parked run has no live worker and remains available through authorized durable lookup. Returning, raising an exception or losing the process removes the observation. Use a fresh scope when work resumes.

For inspection, supply a `LiveAccess` with a transaction handle, a loader for the authenticated operator and the audit writer. The loader must resolve the current identity, delegation and rules for this request. Never use roles remembered at login as current authority. Dream Agent checks `Operate`, preserves denials and review requirements and records the decision before reading process measurements. Commit that record before exposing any rows.

### Read local activity under current operator authority <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_workers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type LiveAccess, type LiveRun, type Runtime, get_live_runs,
}
import dream_errors.{type Error}

pub fn observe_workers(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  operator: Principal,
) -> Result(ManagedResult(List(LiveRun)), Error(AgentError)) {
  get_live_runs(runtime, access, by: operator)
}
```

Only `Applied` carries rows. The snapshot covers live work on this runtime and node within the operator's organization. A replaced or stopped runtime returns `RuntimeNotFound`. The counters describe the worker process. Memory is in bytes, waiting messages counts queued messages and work done counts BEAM reductions. The start time belongs to the activity. These observations may change during a read and are independent of execution history, admission and ownership.

## Plan recovery without dispatch

Read each journal fact under current permissions. Use the original registration and definition version, including the invocation key for workflow steps. Resolve that binding independently against the trusted registry. Pass the resulting access check to `build_replay`. Never accept these facts or grants from an untrusted request.

A finished step with a removed body stays finished. For an interrupted operation, check existing receipts first. `CheckStatus` identifies a read-only lookup. A lookup can be unsupported or inconclusive. Even a provider observation can describe a pending or failed result. Only supply `Confirmed` after the integration verifies the receipt against the organization, action and revision. A matching receipt with a missing body still establishes the effect. The harness decides whether more evidence is needed to assess its goal.

The planner never issues an external request. It does not restart terminal runs, approve a new attempt or consume a decision answer. Before acting, recheck current authorization, content and lease ownership in the durable driver.

### Plan recovery for an unfinished effect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_effect.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/replay.{
  type Access, type Binding, type Effect, type Evidence, type Replay,
  PendingEffect, build_replay,
}

pub fn recover_effect(
  effect: Effect,
  evidence: Evidence(output),
  pinned binding: Binding,
  under access: Access,
) -> Replay(output) {
  build_replay(PendingEffect(effect, evidence), pinned: binding, under: access)
}
```

<a id="register-versioned-agents"></a>

## Register versioned agents

Use a separate configuration for each trusted scope. Register adapters and typed bindings in any order. Validate the complete configuration before serving requests. A model names its provider. The provider name must be unique among adapters. Active agent names must also be unique for routing. Only an opaque agent reference identifies the agent. One active binding can coexist with historical versions, including versions that used a different name or a different input type.

Treat the agent reference and definition version as durable run metadata. Select a trusted binding and its definition before writing the input. Keep the private body separately removable. The input description for a model can be lossy. Supply a reversible codec for each stored type and test that it round-trips. The compiler checks both types. Only the harness can establish semantic compatibility when two codecs use the same type. Change the version when the representation changes.

Resolve the recorded pin before decoding or reading tools. Recovering an initial turn executes no model or tool. Rebuild any later progress from the authorized journal and check the original receipts. Check permissions again before any dispatch. The harness authenticates storage metadata, validates the acting chain and controls access to providers and private output.

### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Definition, type Registry, Codec, Definition, add_agent,
  add_historical_agent, add_provider, create_config, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/provider.{type Provider}
import dream_errors.{type Error}
import gleam/dynamic/decode
import gleam/json

pub fn text_definition(
  version: DefinitionVersion,
) -> Definition(String, String) {
  let text = Codec(json.string, decode.string)
  Definition(version, text, text)
}

pub fn registered(
  active: AgentBinding(services, String, String),
  previous: AgentBinding(services, String, String),
  provider: Provider,
  current version: DefinitionVersion,
  prior historical: DefinitionVersion,
) -> Result(Registry(services), Error(AgentError)) {
  create_config()
  |> add_provider(provider)
  |> add_agent(active, definition: text_definition(version))
  |> add_historical_agent(previous, definition: text_definition(historical))
  |> validate_config
}
```

### Register a lead and its children <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_tree.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Config, type Definition, add_child, add_registration, create_registration,
}

pub fn register_tree(
  config: Config(services),
  lead: AgentBinding(services, String, String),
  text: Definition(String, String),
  helper: AgentBinding(services, Int, Int),
  numbers: Definition(Int, Int),
) -> Config(services) {
  let child = create_registration(helper, definition: numbers)
  let tree = create_registration(lead, definition: text) |> add_child(child)
  add_registration(config, tree)
}
```

Build a registration for each managed agent with its own typed binding and definition. Attach a child with `add_child` before adding the root to the configuration. Children can have their own children. All share the service type. Their inputs and outputs can differ.

Call `validate_config` or pass the configuration to the runtime. Validation checks every node against the other active names and references in this scope. Keep earlier versions available with `add_historical_agent` for exact recovery. A historical entry is absent from active routing. Registration neither schedules work nor grants permission to delegate.

### Look up an active version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/current_pin.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/config.{type Registry, find_active_pin}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn current_pin(
  reference: AgentRef,
  registry: Registry(services),
) -> Result(DefinitionVersion, Error(AgentError)) {
  use pin <- try(find_active_pin(reference, registry))
  Ok(pin.version)
}
```

### Resolve an adapter for a selected model <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Registry, find_provider}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type Model, get_name}
import dream_errors.{type Error}
import gleam/result.{map}

pub fn registered_provider(
  model: Model,
  registry: Registry(services),
) -> Result(String, Error(AgentError)) {
  find_provider(model, registry) |> map(get_name)
}
```

### Look up the original tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/pinned_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Pin, type Registry, find_tools}
import dream_agent/error.{type AgentError}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}

pub fn pinned_tools(
  pin: Pin,
  registry: Registry(services),
) -> Result(List(Tool(services)), Error(AgentError)) {
  find_tools(pin, registry)
}
```

### Encode a typed private input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/persist_text.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type StoredInput, serialize_input}

pub fn persist_text(
  value: String,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> StoredInput {
  serialize_input(value, binding, definition:)
}
```

### Restore a turn under its original registration <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  type Registry, type StoredInput, type StoredOutput, restore_state,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn recover_turn(
  input: StoredInput,
  registry: Registry(services),
  reference reference: String,
) -> Result(State(services, StoredOutput), Error(AgentError)) {
  restore_state(input, registry, reference:)
}
```

### Read a typed private output <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_text.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Definition, type StoredOutput, deserialize_output,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn read_text(
  value: StoredOutput,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> Result(String, Error(AgentError)) {
  deserialize_output(value, binding, definition:)
}
```

### Project a typed turn result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mapped_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/turn.{type State, create_mapped_state}
import gleam/int.{to_string}

pub fn mapped_turn(
  agent: Agent(services, Int, Int),
  value: Int,
  reference reference: String,
) -> State(services, String) {
  create_mapped_state(agent, input: value, reference:, transform: to_string)
}
```

<a id="read-a-provider-event-stream"></a>

## Read a provider event stream

Make one reader per request. Pass each transport chunk to `apply_chunk` as it arrives. The example folds a list to simulate a connection. A live adapter can pass the returned stream directly to the next read. Keep received text and tool arguments private.

The reader implements [server-sent event framing](https://html.spec.whatwg.org/multipage/server-sent-events.html#parsing-an-event-stream). It joins data lines, carries event IDs and recognizes line feeds, carriage returns and their pairs. It rejects malformed UTF-8 in completed lines to protect the original payload. A transport hint cannot cause a retry. A failed transport remains a failure even after complete events.

Each adapter defines its own terminal signal. The example uses an illustrative finish event. A real adapter should validate the complete provider result before returning `ResponseReady`. Check `get_stream_result` only on clean transport completion. An incomplete event, an absent terminal signal or data after a declared terminal signal fails the response. A failure does not establish whether the provider processed the request.

### Decode private provider events incrementally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receive_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
import dream_agent/provider.{
  type ServerEvent, type StreamStep, Reading, ResponseReady, apply_chunk,
  create_event_stream, get_stream_result,
}
import gleam/list.{reverse, try_fold}
import gleam/result.{try}

pub fn receive_events(
  chunks: List(BitArray),
) -> Result(List(ServerEvent), ProviderFailure) {
  let reader = create_event_stream([], handle: handle_event)
  use final <- try(try_fold(chunks, reader, apply_chunk))
  get_stream_result(final)
}

fn handle_event(
  previous: List(ServerEvent),
  event: ServerEvent,
) -> Result(StreamStep(List(ServerEvent), List(ServerEvent)), ProviderFailure) {
  case event.name, event.data {
    "finish", "done" -> Ok(ResponseReady(reverse(previous)))
    "fault", _ -> Error(ResponseUnreadable("Invalid example response"))
    _, _ -> Ok(Reading([event, ..previous]))
  }
}
```

<a id="rebuild-authorized-history"></a>

## Rebuild authorized history

For each request, call `dream_access.authorize_audience` with the accountable actor and the current membership of every intended reader. The harness supplies these identities. A missing reader or a denied audience stops the read. Keep the resulting history private to this request. Repeat the read after a fork, recovery, handoff or audience change.

Supply a trusted store function as `read`. In one query, require each reader to qualify independently for each source, including ownership conditions. Apply the check before retrieving bodies. For the packaged schema, `agent_load_history` supplies the ordered positions and original step keys. Run access alone cannot authorize individual parts. Resolve each item's stable ID against current permissions and availability in that same snapshot. Return a `Selection` of sourced entries in journal order and the set of readable sources. The framework depends on the store for accurate grants, complete lineage and authentic payloads.

Identify the envelope and its parts separately. Use `Original` for independent material. A `Derived` item needs its own permission and a nonempty list of all sources it incorporates, including indirect inputs. Use `Untraceable` for uncertain provenance. The view excludes mixed summaries and retains permitted originals. For a withheld tool outcome or a fully withheld body, omit the exchange. Keep permitted siblings in order. Distinguish a genuinely empty result from a removed body in the store. Mark a missing result as unavailable, even if the original call remains visible.

Keep `get_entries` for transformations that need origins. Pass only `get_messages` to the model as conversation history. Check provider compatibility separately. Never attach a cached continuation on the strength of this read alone.

When switching providers, supply the complete journal and freshly authorized destination settings, including instructions, tools, effort and cache scope. The fallback read replaces any supplied messages, clears continuation state and excludes private reasoning and provider blocks. Retain original evidence so an opaque summary is never the only record. The harness chooses when to switch and whether to dispatch after admission checks.

When your policy selects a fallback, reconcile the previous exposure and record the route change during admission. Give `run_fallback_attempt` a fresh attempt ID, the destination's own instructions, tools, cache scope and effort, and the current audience. It replaces supplied messages and clears provider continuation state before entering the destination gate. Recheck authority and charge the applicable budgets at admission. Inspect the returned outcome before taking any further action. A lost completion acknowledgement requires reconciliation by attempt ID.

If ownership changes before the budget callback receives confirmation, return the ownership error from admission and from the failed finalization. The old worker gets `Unreconciled` and sends nothing. A `BudgetRefused` outcome tells you the adapter did not send the request. The database may still hold a reservation. Recover it by destination attempt ID before deciding what to do next.

Install migration 57 for managed provider switches. Grant trusted writers select and insert on `agent_model_switches` and authorized recovery readers select in the migration transaction. During budget admission verify the current failure evidence, route policy, prior exposure, audience and exact rebuilt input under lock. Bind the target, pricing catalog and all applicable charges to an `agent_fallback_grant` for the current transaction. Call `agent_start_fallback` with the current owner and generation. Commit before sending. After an uncertain response, recover by organization and destination attempt ID. A switch records admission only. Reconcile dispatch and settlement under current authority before deciding what to do next.

Use `run_fallback` for an authorized, recorded failure. The harness loads the original step and selects a new attempt or declines the switch. The selector receives the scoped key, original attempt ID, model, private failure and guidance. A terminal error, budget refusal or success skips selection. Reconcile a started attempt before making a new routing decision.

The driver resolves the chosen provider from the supplied registry and rebuilds the request under the current audience. At admission verify the source failure, prior exposure, previous switches, live ownership, permissions and destination under lock using `agent_start_fallback`. Keep the destination ID even if settlement fails. The driver schedules no retry.

Use `run_managed_step` with the resolved shape and the original request settings. Load `Primary` for a normal step. Once a switch commits, load `Switched` with both attempts from the authorized journal. Recheck all sources and the original switch receipt before returning the actual destination input. A missing destination outcome yields `Reconcile` without another provider call.

A switched tool response continues with the destination model, declarations and authorized messages. The original typed output reader still validates the final result. Supply the destination settings for subsequent steps. Replay each completed tool batch to rebuild the agent's turn count. New work checks that count before acquiring a provider turn. Recheck the live allowance under lock at admission. An existing attempt can still be reconciled.

### Recover a managed model step under its resolved controls <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_step.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/driver.{
  type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
  type RequestSettings, run_managed_step,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type Shape}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn managed_step(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  scope: ModelScope,
  settings: RequestSettings,
  shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_managed_step(state, load, scope:, settings:, shape:)
}
```

Use `run_managed_task` to run the same transition in a monitored worker. Scope its stop handle to the current run version.

### Run a managed step in a monitored worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_task.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/driver.{
  type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
  type ModelTask, type RequestSettings, run_managed_task,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type Shape}
import dream_agent/turn.{type State}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn managed_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope: ModelScope,
  settings: RequestSettings,
  shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_managed_task(state, load, started, scope:, settings:, shape:)
}
```

Use `run_hedge` only when the harness has configured a second attempt. Give each candidate a distinct ID, an authorized request and its own gate and accounting callbacks. Build the secondary from currently readable portable history. Recheck permissions, ownership, exact inputs and all budgets at admission.

The trusted clock registers the private signal, sends Nil when due and cleans up its timer. A primary result before the signal skips the second call. The first private delta or successful response wins before settlement. Commit selection and cancellation intent together in `select`. Record any losing exposure in `reconcile` by attempt ID, including work interrupted in admission or settlement. An interrupted worker cannot retract a remote request. Keep unconfirmed charges outstanding.

Apply only a confirmed successful selected result. A selected stream may fail. Never substitute the other result after output. On an uncertain return recover from the journal before further work. Keep both sets of raw events private.

### Start a hedge on a controlled signal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/race.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/hedge.{
  type Candidate, type HedgeControl, type HedgeResult, run_hedge,
}
import dream_errors.{type Error}

pub fn race(
  primary: Candidate(turn, budget),
  secondary: Candidate(turn, budget),
  control: HedgeControl,
) -> Result(HedgeResult(budget), Error(AgentError)) {
  run_hedge(primary, secondary, control:)
}
```

### Select a fallback for a recorded failure <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/selected_fallback.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/action.{type AttemptId}
import dream_agent/driver.{type FallbackStore, type ModelKey, run_fallback}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type AttemptResult, type ModelEvent}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option}

pub fn selected_fallback(
  key: ModelKey,
  store: FallbackStore(services, journal, turn, budget),
  audience: AudienceAccess,
  events: Subject(ModelEvent),
) -> Result(Option(#(AttemptId, AttemptResult(budget))), Error(AgentError)) {
  run_fallback(key, store, for: audience, events:)
}
```

### Admit a fallback with fresh provider input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/fallback_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Selection, run_fallback_attempt}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelAttempt, type ModelEvent,
  type Provider,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn fallback_dispatch(
  destination: ModelAttempt,
  provider: Provider,
  admission: Admission(turn, budget),
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
  events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  run_fallback_attempt(
    destination,
    provider,
    admission,
    journal:,
    read:,
    for: audience,
    events:,
  )
}
```

### Rebuild input for a different provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/fallback_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Selection, load_fallback_request}
import dream_agent/provider.{type ModelRequest}
import dream_errors.{type Error}

pub fn fallback_request(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
  destination: ModelRequest,
) -> Result(ModelRequest, Error(AgentError)) {
  load_fallback_request(journal, read, for: audience, destination: destination)
}
```

### Read a fresh view for one model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Entry, type Selection, get_entries, get_messages, load_history,
}
import dream_agent/message.{type Message}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn authorized_input(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
) -> Result(#(List(Entry), List(Message)), Error(AgentError)) {
  use view <- try(load_history(journal, read, for: audience))
  Ok(#(get_entries(view), get_messages(view)))
}
```

<a id="describe-operations-for-tracing"></a>

## Describe operations for tracing

The `trace` module builds metadata for your own instrumentation. It uses [OpenTelemetry GenAI v0.1.0](https://github.com/open-telemetry/semantic-conventions-genai/tree/v0.1.0/docs/gen-ai) for [agent runs](https://github.com/open-telemetry/semantic-conventions-genai/blob/v0.1.0/docs/gen-ai/gen-ai-agent-spans.md), [model calls](https://github.com/open-telemetry/semantic-conventions-genai/blob/v0.1.0/docs/gen-ai/client-inference.md) and [tool calls](https://github.com/open-telemetry/semantic-conventions-genai/blob/v0.1.0/docs/gen-ai/execute-tool.md). Run ID, agent path and cost are Dream Agent extensions. Your harness controls span lifetime, nesting, export and access.

Use registered, non-sensitive names and paths. The helper leaves model options out of the description. Keep run IDs out of span names. Attach usage when reported and cost when known, including an explicit zero for a free call. Cache reads and writes contribute to total input once. The optional cache breakdown follows the convention for nonzero counts. Describing an operation sends no data.

### Describe a model call for a tracing adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/span_metadata.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{type RunId}
import dream_agent/money.{type Microdollars}
import dream_agent/provider.{type Model}
import dream_agent/trace.{
  type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
}
import dream_agent/usage.{type Usage}

pub fn span_metadata(
  model: Model,
  run: RunId,
  usage: Usage,
  cost: Microdollars,
) -> SpanDescription {
  build_span(ModelCall(model))
  |> set_run(run, path: "research")
  |> set_usage(usage)
  |> set_cost(cost)
}
```

### Trace work in a nested scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/trace_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/event.{type ReleasedText}
import dream_agent/protection.{type Secrets}
import dream_agent/trace.{
  type Capture, type Exporter, type Operation, type Trace, create_trace,
  run_span,
}
import gleam/option.{type Option}

pub fn root_context(
  adapter: Exporter(handle),
  secrets: Secrets,
  capture: Capture,
) -> Trace(handle) {
  create_trace(adapter, secrets:, capture:)
}

pub fn trace_work(
  context: Trace(handle),
  operation: Operation,
  text: Option(ReleasedText),
  work: fn(Trace(handle)) -> Result(value, failure),
) -> Result(value, failure) {
  run_span(context, operation, content: text, work: work)
}
```

Use `create_trace` with the application's adapter and secret patterns. Select `MetadataOnly` for operational labels. Select `CheckedContent` only for a destination that is authorized to receive the supplied text. Neither setting accepts raw drafts. Apply the same removal rules to captured content as to the original.

Wrap each operation in `run_span`. Pass the supplied nested context to child work, including a helper invoked by a tool. Keep independent roots separate. Exporters receive sanitized labels, optional checked text and a success flag. The operation returns its original result to its caller. A work exception closes the span as failed and propagates to the caller. The trusted adapter must handle its own errors and avoid raising during cleanup. Supply operational labels only. Keep raw input, model settings and error details out of labels.

## Check lifecycle operations

Choose the phases in your harness. Pass the current services to each callback. Keep a failed check and its private diagnostic away from user feeds. A crash must withhold the operation. These synchronous calls do not schedule or enforce deadlines.

A checked before-tool result is a proposal. Pass it through the normal authorization pipeline. Preserve denial and review requirements, assign a new revision after a rewrite and revalidate the effective arguments and authority. An after-tool scanner can replace only the model-facing parts. Keep the original receipt for accounting and recovery.

Check model input before dispatch and recheck access and admission on edits. Check the response after recording usage and before exposing any content. Compaction advice applies to the authorized history only. Recheck any retained text before use.

Use `run_hook_task` around any of the five lifecycle checks. Supply a trusted deadline for this invocation. Its arm callback registers the private handle with the application scheduler before the worker starts. Return `Error(Nil)` on registration failure. Use the same clock and deadline for both expiry observations. On expiry call `stop_hook_task` even if the hook has blocked. A late signal is harmless. Keep scheduler callbacks prompt and release timer resources on completion.

Only `Checked` continues through the remaining gates. Treat `HookTimedOut` and `HookTaskFailed` as a failed check. Deny tool work or stop model work. Retain original receipts and usage. Interruption cannot undo a side effect. Existing synchronous adapters still run in the caller.

### Interrupt a lifecycle check at the application deadline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hook_deadline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{
  type BeforeTool, type HookDeadline, type HookOutcome, type HookTask,
  type ToolRequest, run_before_tool, run_hook_task, stop_hook_task,
}

pub fn timed_tool_check(
  request: ToolRequest,
  check: fn(ToolRequest, services) -> BeforeTool,
  services: services,
  deadline: HookDeadline,
) -> HookOutcome(BeforeTool) {
  run_hook_task(#(request, check, services), check_tool, deadline:)
}

pub fn expire_check(task: HookTask) -> Nil {
  stop_hook_task(task)
}

fn check_tool(input) {
  let #(request, check, services) = input
  run_before_tool(request, check, services:)
}
```

### Check before tool work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{
  type BeforeTool, type HookOutcome, type ToolRequest, run_before_tool,
}

pub fn check_before_tool(
  subject: ToolRequest,
  check: fn(ToolRequest, services) -> BeforeTool,
  services: services,
) -> HookOutcome(BeforeTool) {
  run_before_tool(subject, check, services:)
}
```

### Check after tool work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/after_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{type AfterTool, type HookOutcome, run_after_tool}
import dream_agent/message.{type ToolResult}

pub fn check_after_tool(
  subject: ToolResult,
  check: fn(ToolResult, services) -> AfterTool,
  services: services,
) -> HookOutcome(ToolResult) {
  run_after_tool(subject, check, services:)
}
```

### Check before model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{type BeforeModel, type HookOutcome, run_before_model}
import dream_agent/provider.{type ModelRequest}

pub fn check_before_model(
  subject: ModelRequest,
  check: fn(ModelRequest, services) -> BeforeModel,
  services: services,
) -> HookOutcome(ModelRequest) {
  run_before_model(subject, check, services:)
}
```

### Check after model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/after_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{type AfterModel, type HookOutcome, run_after_model}
import dream_agent/provider.{type ModelResponse}

pub fn check_after_model(
  subject: ModelResponse,
  check: fn(ModelResponse, services) -> AfterModel,
  services: services,
) -> HookOutcome(ModelResponse) {
  run_after_model(subject, check, services:)
}
```

### Check before compaction work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_compaction.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/hook.{
  type BeforeCompaction, type HookOutcome, run_before_compaction,
}
import dream_agent/message.{type Message}

pub fn check_before_compaction(
  subject: List(Message),
  check: fn(List(Message), services) -> BeforeCompaction,
  services: services,
) -> HookOutcome(BeforeCompaction) {
  run_before_compaction(subject, check, services:)
}
```

### Read private context updates <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/context_receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{
  type CompactionReceipt, type ContextEdit, parse_compaction,
  parse_context_edits,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History, type Source}

pub fn read_summary(
  body: String,
  original: History,
  source: Source,
) -> Result(CompactionReceipt, ProviderFailure) {
  parse_compaction(body, from: original, at: source)
}

pub fn read_edits(
  context: String,
) -> Result(List(ContextEdit), ProviderFailure) {
  parse_context_edits(context)
}
```

For an [on-demand summary](https://platform.claude.com/docs/en/build-with-claude/compaction-on-demand), correlate the response with the original request in the trusted driver. Pass the exact history used for the request and the new journal source. Include every additional dependency of the summary in the input provenance. If the chain is incomplete, withhold the summary. Preserve the private usage report, including iteration data, for settlement. The decoder checks the block shape. The provider verifies the signature.

Keep the derived entry in removable storage with its original sources. Read it through `load_history` for the current audience before reuse. Keep subsequent messages separate. Parse the `context_management` object in [context editing](https://platform.claude.com/docs/en/build-with-claude/context-editing) responses for observations only. Cleared input counts do not undo historical charges or remove local journal entries. Use the reauthorized history beginning at the derived entry to prepare the continuation. Supply the returned header and body together. The request builder receives the surviving messages following the summary. Missing proof, missing source access or a different message list prevents serialization. Summary creation and context editing settings remain separate.

### Continue from authorized history <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/continue_summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{type Continuation, serialize_continuation}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn continue_summary(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
) -> Result(Continuation, ProviderFailure) {
  serialize_continuation(history, prepare)
}
```

### Run a task on a fork <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/branch_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/subagent.{type ForkAdapter, create_fork_tool}
import dream_agent/tool.{type Tool}
import gleam/function.{identity}

pub fn branch_tool() -> Tool(ForkAdapter(transaction, journal)) {
  create_fork_tool(identity)
}
```

The model supplies the task. Resolve the parent and current actor through trusted services. Authorize forking for that run, including its ancestry, before selecting the editor and cut. Bind the journal to the action and revision. In the save transaction recheck authority, source availability, the claim and definition, and write the separate session and source links together. A resumed action must resolve to its existing branch.

Admit the child under the same tree and controls, rechecking tools, instructions and audience. Use its own identity and journal for later actions. A mismatched branch, child, pin or inherited session order prevents execution. Preserve the original evidence. Return checked final text or a model-safe failure. A failure after the fork commits does not erase the branch.

Use a trusted timer configured by the harness. Supply a fresh transaction
and an observation time on each tick. Export only the applied measurements
after commit. Keep authorization errors and review requests private.
Unregister the source during shutdown before stopping the runtime.

### Register and release a measurement source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/metric_source.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/runtime.{
  type MetricSource, type MetricTimer, type Runtime, start_metrics, stop_metrics,
}

pub fn register_source(
  runtime: Runtime(services),
  timer: MetricTimer(transaction, handle, problem),
  operator: Principal,
) -> Result(MetricSource(handle, problem), problem) {
  start_metrics(runtime, timer, by: operator)
}

pub fn release_source(
  source: MetricSource(handle, problem),
) -> Result(Nil, problem) {
  stop_metrics(source)
}
```

### Read private worker measurements <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_snapshot.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type LiveAccess, type LiveMetrics, type Runtime, get_live_metrics,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn sample_workers(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  operator: Principal,
  now: Timestamp,
) -> Result(ManagedResult(LiveMetrics), Error(AgentError)) {
  get_live_metrics(runtime, access, by: operator, at: now)
}
```

Supply the observation time from the clock used for the activity. Each observation rechecks operator authority for the selected runtime and organization. Release measurements only for an applied result after commit. A worker leaving its activity scope disappears from subsequent observations. An empty snapshot has no peaks. A run with several operations counts once under its registered agent.

Export only the aggregates. Do not use paths, model names, tool arguments or run identifiers as labels. The memory and mailbox peaks are per worker. The wait is the longest observed time waiting for a provider turn, separate from time spent calling a model. The measurement reader has no background task or exporter dependency.

<a id="prepare-an-anthropic-request"></a>

## Prepare an Anthropic request

Use `create_anthropic_model` and `serialize_request` for [Messages](https://platform.claude.com/docs/en/api/messages/create). The encoder passes through the requested output token count and maps the caller's [effort](https://platform.claude.com/docs/en/build-with-claude/effort). Choose a compatible model. Your transport supplies authentication, API version and destination separately. Keep the encoded body out of logs and public events.

Pass only current, authorized messages. The encoder preserves tool order and groups stable instructions before current ones. It combines adjacent user content and places [client tool results](https://platform.claude.com/docs/en/agents-and-tools/tool-use/handle-tool-calls) first. Each result must follow a matching call by ID and name. Supply a complete batch. Notices become labeled JSON data in a text block. An unknown outcome carries a warning that the effect may have occurred. A result block cannot authorize a retry.

The base encoder accepts text, images, PDF and plain text documents. It returns typed failures for incompatible private state, unsigned reasoning, unrelated provider items, custom model options, caching and server context features. This helper builds the body only. It sends no request and chooses no retry policy.

### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{create_anthropic_model, serialize_request}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn anthropic_request(
  model_id: String,
  effort: Effort,
  tokens: Int,
) -> Result(String, ProviderFailure) {
  ModelRequest(
    reference: "first",
    model: create_anthropic_model(model_id),
    instructions: [StableInstructions("Translate into Italian.")],
    tools: [],
    messages: [UserMessage([UserText("Good morning")])],
    output: None,
    effort:,
    max_output_tokens: tokens,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "example",
  )
  |> serialize_request
}
```

<a id="read-a-streamed-anthropic-response"></a>

## Read a streamed Anthropic response

Begin a fresh reader for each [Messages response](https://platform.claude.com/docs/en/build-with-claude/streaming). The example uses recorded chunks. With a live transport, feed each incoming byte fragment to `apply_response_chunk`. If the transport fails, propagate that failure. Read the response only after a clean close. Neither an unchecked delta nor a complete content block is a receipt.

Text and tool fragments go to a private diagnostic subject. They can include user data and unvalidated arguments. Never forward them directly to a public feed. A tool proposal requires a final tool stop, a complete message and a valid JSON object. The harness must still check the tool schema, policy and action identity before execution.

Keep [signed and redacted blocks](https://platform.claude.com/docs/en/build-with-claude/thinking/reference/blocks) in private storage with their original source references. The decoder collects each summary together with its opaque signature. It emits neither the summary nor the proof as a delta. A redacted block keeps its opaque data separately. When restoring history, use the complete authorized turn with the original block order. Recheck provider and account compatibility before reuse. If access changes, rebuild from permitted material outside that tool loop. Never send a partial set of required blocks.

The encoder compares the visible summary with the original, rejects an edit and reconstructs only the expected fields. Anthropic verifies the signature. This local consistency check cannot prove authenticity. Never expose these blocks in public updates, traces or logs.

The reader checks event types, content positions and the [reported stop reason](https://platform.claude.com/docs/en/build-with-claude/handling-stop-reasons). It preserves message identity and cumulative usage, preserves completed text on partial stops and never offers a tool from an interrupted turn. Unknown or unsupported block formats produce a typed failure. A failed stream gives no permission to repeat the request.

### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{
  apply_response_chunk, create_response_stream, get_response,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn streamed_message(
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let initial = create_response_stream(events:)
  use final <- try(try_fold(chunks, initial, apply_response_chunk))
  get_response(final)
}
```

<a id="use-structured-replies-and-strict-tools"></a>

## Use structured replies and strict tools

Declare the answer schema with `agent.output`. Copy `ModelWork.output` from the model plan to `ModelRequest.output`. The Anthropic encoder puts that schema in [output_config.format](https://platform.claude.com/docs/en/build-with-claude/structured-outputs) alongside effort. Use `set_strict_input` independently on each [strict tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/strict-tool-use). Other tools keep their existing declarations. Choose compatible models and [schemas](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/schema-rules). The encoder preserves the supplied schema and leaves provider-specific compatibility checks to the service.

Feed the completed response to `apply_reply`. An end-of-turn answer is read using the original output schema. Only a tool stop can present proposals. Match each proposal to its registered tool, check authority and pass the arguments to `run_tool`. It uses the tool's original reader before invoking that handler. A bad field in either path returns `AnswerInvalid` with its schema fault. Each call is checked separately. The harness controls whether to dispatch a batch.

Preserve [schema enforcement failures](https://platform.claude.com/docs/en/build-with-claude/structured-outputs/troubleshooting) as `SchemaEnforcementFailed` with usage. Treat any partial text as private diagnostics. A failure supplies neither a completed answer nor tool calls. The codec never retries.

### Require a schema for one tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/strict_lookup.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/schema.{build_schema, field, integer_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
  set_strict_input, tool,
}

pub fn strict_lookup(
  read: fn(Int, ToolCall, services) -> Result(ToolOutput, ToolFailure),
) -> Tool(services) {
  let input = {
    use number <- field("number", integer_schema(), "Order number")
    build_schema(number)
  }
  tool(name: "lookup", description: "Look up an order", input:, run: read)
  |> set_read_only
  |> set_strict_input
}
```

<a id="plan-a-review"></a>

## Plan a review

Declare a run mode explicitly when your driver needs one. `Standard`, `DenyInsteadOfAsking`, `PlanOnly` and `ModelReviewed(model)` describe how a driver should handle work after authorization. These declarations neither invoke a classifier nor grant permission.

Use one Dream Access rule list. For a plain reviewer use `ask(answered_by: role(...))`. For a custom check use `create_review_requirement(policy: reference)`. To associate a reviewer with a timeline, attach `get_requirement(schedule)` to the permission. Dream Access keeps the policy ID and version in the rule. The trusted harness supplies the schedule by that exact reference. This lets the same reviewer serve different timelines. Keep references unique among schedules and external checks in each organization. Change the version when the reviewer or timeline changes.

Handle `Deny` and `Allow` directly. Only an `Ask` supplies an approval to plan. Use the original opening time on recovery. Each configured delay is relative to that instant. The returned timers preserve declaration order. No entry means no timer. The driver persists timers against the appropriate decision version and rechecks live authority and state before acting on them.

A missing schedule yields `CheckPolicy` for that exact version. If the application cannot resolve it, leave the review pending. `PendingReviews` preserves both branches for the harness. A plan never approves a tool, decides how requirements combine or chooses a reviewer from the audience.

### Plan reviewer changes using caller-supplied delays <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher, type ReviewPolicyRef}
import dream_agent/permission.{
  type ReviewSchedule, add_denial, add_escalation, add_reminder,
  create_review_schedule,
}
import gleam/time/duration.{type Duration}

pub fn review_schedule(
  reference: ReviewPolicyRef,
  initial: Matcher,
  next: Matcher,
  remind: Duration,
  escalate: Duration,
  deny: Duration,
) -> ReviewSchedule {
  create_review_schedule(reference, answered_by: initial)
  |> add_reminder(after: remind)
  |> add_escalation(after: escalate, to: next)
  |> add_denial(after: deny, message: "Review expired")
}
```

### Use the same rule list for scheduled reviews <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_rule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher, type Rules, add_approval, allow, permission}
import dream_agent/permission.{type ReviewSchedule, get_requirement}

pub fn review_rule(
  rules: Rules(operation),
  subject: Matcher,
  action: operation,
  schedule: ReviewSchedule,
) -> Rules(operation) {
  let required = permission(action) |> add_approval(get_requirement(schedule))
  allow(rules, subject, to: required)
}
```

### Plan a pending review without starting a worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Approval}
import dream_agent/error.{type AgentError}
import dream_agent/permission.{
  type ReviewPlan, type ReviewSchedule, build_review_plan,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn review_plan(
  approval: Approval,
  schedules: List(ReviewSchedule),
  opened: Timestamp,
) -> Result(ReviewPlan, Error(AgentError)) {
  build_review_plan(approval, schedules, opened_at: opened)
}
```

<a id="ask-for-data"></a>

## Ask for data

Register `create_question_tool` with `add_tool` only for agents allowed to propose a choice. The model can supply a header, question, choices and a multi-select flag. The harness supplies the respondent matcher. Treat labels, previews and other model content as untrusted. When `run_tool` returns `Returned(AwaitingAnswer(request))`, pause the call. Keep its original ID for the eventual tool result. Present the question only to an authorized recipient. On reply, check current eligibility and the open version, then use `validate_answer`. Return only the permitted answer to the model. An answer never authorizes another action.

Applications can also build a `FormQuestion` from a typed object schema or propose an `OpenUrlQuestion`. The form builder checks nested records and lists for fields named `password` without regard to case or surrounding spaces. A password type cannot be expressed in the schema. This structural check cannot identify every attempt to solicit a secret in free text. Inspect external form definitions before converting them. Review link destinations separately. No URL opens here and `UrlOpened` cannot prove sign-in or payment.

There is no automatic response unless the harness supplies both a delay and a valid answer. An explicit fallback is checked before opening the question. The harness owns timer delivery and persistence. `set_answer_after` accepts only a question policy. A declined question is distinct from denial of an action.

### Register a question tool with an explicit fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/survey.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher}
import dream_agent/question.{Declined, create_question_policy, set_answer_after}
import dream_agent/tool.{type Tool, create_question_tool}
import gleam/time/duration.{type Duration}

pub fn survey(respondent: Matcher, delay: Duration) -> Tool(services) {
  create_question_policy(answered_by: respondent)
  |> set_answer_after(after: delay, with: Declined)
  |> create_question_tool
}
```

### Build a checked form <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_form.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/question.{type Question, create_form_question}
import dream_agent/schema.{build_schema, field, integer_schema}
import dream_errors.{type Error}

pub fn order_form() -> Result(Question, Error(AgentError)) {
  let schema = {
    use number <- field("order", integer_schema(), "Order number")
    build_schema(number)
  }
  create_form_question(schema, message: "Which order?")
}
```

### Render the original fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/render_form.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/question.{type Question, FormQuestion, get_form_definition}
import gleam/json.{to_string}
import gleam/option.{type Option, None, Some}

pub fn render_form(question: Question) -> Option(String) {
  case question {
    FormQuestion(_, form) -> Some(to_string(get_form_definition(form)))
    _ -> None
  }
}
```

### Validate the supplied data <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/question.{
  type Answer, type Question, FormAnswer, validate_answer,
}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn check_response(
  question: Question,
  values: Json,
) -> Result(Answer, Error(AgentError)) {
  validate_answer(question, FormAnswer(values))
}
```

### Present an application question without a fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/present_question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/question.{
  type Question, type QuestionRequest, build_question_request,
  create_question_policy,
}
import dream_errors.{type Error}

pub fn present_question(
  question: Question,
  respondent: Matcher,
) -> Result(QuestionRequest, Error(AgentError)) {
  build_question_request(
    question,
    create_question_policy(answered_by: respondent),
  )
}
```

### Read a choice proposal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/choice_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/question.{type Question, choice_schema}
import dream_agent/schema.{parse_input}
import dream_errors.{type Error}

pub fn choice_input(raw: String) -> Result(Question, Error(AgentError)) {
  parse_input(raw, using: choice_schema())
}
```

### Check the schema before rendering <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/form_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/schema.{type Schema, form_to_json}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn form_definition(
  schema: Schema(value),
) -> Result(Json, Error(AgentError)) {
  form_to_json(schema)
}
```

### Read a boolean field <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/multiple_selection.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/schema.{boolean_schema, parse_input}
import dream_errors.{type Error}

pub fn multiple_selection(raw: String) -> Result(Bool, Error(AgentError)) {
  parse_input(raw, using: boolean_schema())
}
```

<a id="admit-a-model-attempt"></a>

## Admit a model attempt

Use `run_attempt` for each billable invocation. Supply a new `AttemptId` even when the logical request is unchanged. The standalone `run_request` calls an adapter directly and has no accounting or scheduling. The application supplies the following operations through `Admission`.

- `enter` acquires a turn for the correct provider key. A refusal prevents budget admission and dispatch.
- `admit` checks the current budget rules for this turn and request. Claim the attempt ID and all applicable budgets together, atomically. Reject a reused ID. Return an entry for each budget with its stored mode. Use `ReportedSpend` for an existing reported-spend budget and `Reservation` only after reserving a trustworthy bound. An empty list represents an explicit admission with no applicable cost cap.
- `finish` receives the acquired turn even if admission failed. Return unused capacity for `BudgetRefused`. Record the original outcome, account for usage and feed the provider gate rate observations. Retain exposure when charges are uncertain. On a rate response forward the original `RateLimited` evidence to the shared gate once. Do not add a separate pause for that request.

`Recorded` means the callback acknowledged the outcome. Inspect it for a receipt, budget refusal or provider failure. `Unreconciled` retains the outcome and the recording error together. Check the durable record before taking any further action. Recover interrupted operations by ID even when the process died before `finish` ran.

For `ConsultBackoff`, consult the existing retry policy after checking for partial effects. `Terminal` identifies a refusal for this request. `NoGuidance` carries no retry instruction. No result schedules an automatic retry or a fallback. Route any authorized subsequent attempt through both checks again. Only a durable implementation of the callbacks can enforce a shared budget.

### Dispatch through the provider gate and budget store <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/admitted_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/action.{type AttemptId}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelEvent, type ModelRequest,
  type Provider, ModelAttempt, run_attempt,
}
import gleam/erlang/process.{type Subject}

pub fn admitted_request(
  request: ModelRequest,
  provider: Provider,
  admission: Admission(turn, budget),
  attempt: AttemptId,
  events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  run_attempt(ModelAttempt(attempt, request), provider, admission, events:)
}
```

<a id="encode-responses-input"></a>

## Encode Responses input

Use `dream_agent/openai` to encode a [Responses request](https://developers.openai.com/api/reference/resources/responses/methods/create). Keep the body private. The harness supplies the model, authorized messages, instructions, effort and output token setting. Authentication belongs on the transport. Select image detail explicitly for inputs that contain images. Check model support for the requested features.

Choose `Stateless` for a full authorized transcript or `StartConversation` to request storage. For `ContinueConversation` send only new items and the current instructions. Verify the previous response against the live audience, provider account and original journal first. Supply the complete authorized source sequence and outstanding calls from that response. Use `call_id` to match each [function result](https://developers.openai.com/api/docs/guides/function-calling) to a call. Neither the source sequence nor local cache scope is sent as input.

A mismatch fails before sending. If state expires, provenance is incomplete or permissions change, rebuild the allowed history, clear the state and encode a fresh request. Do not reuse a delta on its own. The encoder checks local consistency. It cannot authenticate caller-supplied records, verify an ID remotely or grant access to history.

### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/openai.{
  Stateless, create_openai_model, create_request, serialize_request,
}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn responses_body(
  model_id: String,
  effort: Effort,
  tokens: Int,
) -> Result(String, ProviderFailure) {
  ModelRequest(
    reference: "translate",
    model: create_openai_model(model_id),
    instructions: [StableInstructions("Translate into Italian.")],
    tools: [],
    messages: [UserMessage([UserText("Good morning")])],
    output: None,
    effort:,
    max_output_tokens: tokens,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "example",
  )
  |> create_request(Stateless)
  |> serialize_request
}
```

### Select image fidelity explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_image.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type ImageDetail, Stateless, create_request, serialize_request,
  set_image_detail,
}
import dream_agent/provider.{type ModelRequest}

pub fn responses_image(
  input: ModelRequest,
  detail: ImageDetail,
) -> Result(String, ProviderFailure) {
  input
  |> create_request(Stateless)
  |> set_image_detail(detail)
  |> serialize_request
}
```

### Continue a verified response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_continuation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type PendingCall, ContinueConversation, create_request, serialize_request,
}
import dream_agent/provider.{type ModelRequest}

pub fn responses_continuation(
  input: ModelRequest,
  sources: List(String),
  pending: List(PendingCall),
) -> Result(String, ProviderFailure) {
  input
  |> create_request(ContinueConversation(sources, pending))
  |> serialize_request
}
```

<a id="read-a-responses-stream"></a>

## Read a Responses stream

Supply a private event subject and pass the transport bytes in order. [Responses streaming events](https://developers.openai.com/api/docs/guides/streaming-responses) use an output position and item ID. The reader correlates those separately from the function call ID and verifies the accumulated fragments against terminal output. Keep unchecked text and tool arguments off public feeds.

Only a completed response with `ToolUseRequested` contains callable proposals. Authority and schema checks still apply. Refused and incomplete turns can retain text and usage without releasing any calls. A failed response keeps its provider ID, code and private message. A lost connection without a terminal response is a stream failure. Reconcile the attempt before considering further work.

### Read a streamed Responses reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  apply_response_chunk, create_response_stream, get_response,
}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn streamed_response(
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let initial = create_response_stream(events:)
  use final <- try(try_fold(chunks, initial, apply_response_chunk))
  get_response(final)
}
```

<a id="resume-a-stored-response"></a>

## Resume a stored response

Use `StartConversation` or `ContinueConversation` to opt into provider storage. Serialize that same request before sending it. Bind the private response reader to it with the ordered identities of newly authorized source items. A completed response returns a scoped `ProviderState`. The harness is responsible for supplying complete provenance, including the instructions and tool results. Keep raw events, state and private message data away from public updates.

For durable execution, install migration 11. In the worker transaction, call `agent_save_provider_state` with the current owner, generation, expected and new run versions, a fresh state reference, the returned provider, cache key, response ID and ordered sources. Persist pending call IDs and names from the completed response as an array of objects with `call_id` and `name`. Keep arguments in protected message content. Commit with the run checkpoint.

Before each continuation, authorize the entire source sequence for the current audience. Read `agent_load_provider_state` against the live run version, provider, scope and those sources. Use the returned response ID and pending calls together. Supply only the new input. If the binding is absent, the audience has changed or a source is unavailable, rebuild from permitted history with `state: None`. Use `agent_clear_provider_state` under the current claim to detach a binding. Clearing cannot revoke copies held elsewhere or delete provider data. Discard cached handles when the version changes.

With `Stateless`, the request disables storage and asks for [encrypted reasoning](https://developers.openai.com/api/docs/guides/reasoning). Journal the private assistant message unchanged. Replay reconstructs the typed provider item and preserves summary boundaries. Only the provider can verify the ciphertext. A summary without encrypted content cannot stand in for the original item.

### Read a reply with authorized sources <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/held_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type Request, apply_response_chunk, create_held_stream, get_response,
}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn held_response(
  request: Request,
  sources: List(String),
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  use initial <- try(create_held_stream(request, sources:, events:))
  use final <- try(try_fold(chunks, initial, apply_response_chunk))
  get_response(final)
}
```

<a id="clear-old-tool-output"></a>

## Clear old tool output

Apply the agent's compactions to a freshly authorized history before constructing a model request. Pass the model's token counter, including the surrounding request context. Each rule checks the caller's trigger and works from the oldest observation forward. Protected tools, empty results and observations already carrying the marker stay in place. They count toward the protected suffix. The counter checks each replacement. If the marker would use more tokens than the original, retain the original and consider the next result. Measurement errors stop the operation.

Only the result body changes. The call ID, tool name, original outcome and surrounding messages remain in order. A marker does not imply the action failed or should be repeated. Retain the original journal for recovery and reauthorize it for the next request. Rebuild from the projected messages without a provider handle that still contains the old output. The projection can remain above the trigger when protected content alone exceeds it.

### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, compact, get_compactions}
import dream_agent/compaction.{
  type TokenCounter, add_protected_tool, apply_compactions,
  create_result_compaction, validate_compactions,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn smaller_input(
  history: History,
  agent: Agent(services, input, output),
  threshold: Int,
  recent: Int,
  protected_tool: String,
  measure: TokenCounter,
) -> Result(List(Message), Error(AgentError)) {
  let rule =
    create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
    |> add_protected_tool(protected_tool)
  let rules = agent |> compact(rule) |> get_compactions
  use Nil <- try(validate_compactions(rules))
  apply_compactions(history, rules, count_tokens: measure)
}
```

<a id="fork-a-session-with-an-edit"></a>

## Fork a session with an edit

Use a single fork request for plain and edited branches. The harness authenticates the editor. Its store reads the step at the requested history position with the current audience and preserves gaps in that history. An incompatible or incomplete step returns `EditDoesNotFit` before the writer is called. A plain fork may retain an unfinished start. The new branch excludes all later positions.

Install migration 12 for durable forks. The writer rechecks current source, content and edit permissions. Store the replacement as a separate removable payload with `edited_by` from the authenticated principal. In the same transaction call `agent_save_fork` with organization, original session, cut, new session ID, editor ID, readable run IDs, edit kind, body reference and audit ID. Use null for both edit fields on a plain fork. Grant readers of forked history access to `agent_fork_edits` under the existing organization policy.

Use `user_message` for a replacement input, `assistant_text` for the complete replacement response without the original reasoning, `tool_result` for observation parts and `stage_output` for a workflow output. `agent_load_history` selects the effective body references. Recheck the original and derived sources before resolving them. Missing or inaccessible content stays unavailable. Use `agent_load_source_facts` to recover original call and result references. A corrected observation changes neither the outcome nor approval history. Reconcile actual effects and revalidate the definition and approvals before any continuation. Creating a fork never starts a run.

### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{ResultText}
import dream_errors.{type Error}

pub fn correct_observation(
  session: SessionId,
  position: Int,
  correction: String,
  store: ForkStore(store),
  editor: Principal,
) -> Result(SessionId, Error(AgentError)) {
  fork_request(session: session, at: position)
  |> set_step_edit(ToolResultEdit([ResultText(correction)]))
  |> create_fork(store, by: editor)
}
```

<a id="recover-a-fork"></a>

## Recover a fork

To continue a fork, implement the recording lookup on `RunStore`. Authenticate the caller, authorize the branch and load a consistent snapshot. Read the stored cut and the full list of expected links from `agent_fork_sources` with the original step kind and definition. Preserve the completion flag from the fork. A missing position can mean that history was already excluded when the fork was made.

Independently load the matching original facts with `agent_load_source_facts` for the current readers. Keep both lists in history order, including the original session, run, journal sequence and workflow key for each link. Building both lists from the filtered view would hide revocations. Supply each fact with current authorization for its exact definition. Use `agent_load_history` for the effective typed input. Resolve the original receipts for effects, even if a user edited a displayed result.

### Recover a compatible fork <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_branch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type ForkHistory, type ForkRecovery, restore_fork}
import dream_errors.{type Error}

pub fn recover_branch(
  history: ForkHistory(value),
  registry: Registry(services),
  agent: AgentBinding(services, input, output),
  definition: Definition(input, output),
  person: Principal,
) -> Result(ForkRecovery(input, output, value), Error(AgentError)) {
  restore_fork(history, registry, agent:, definition:, by: person)
}
```

Use the fork session's delivery key and order in `ForkHistory`. Supply its original input position and the exact registered binding and codec. On success, return the checked recording from the store and submit the typed continuation through `create_continuation`. Recheck the snapshot and permissions under lock at acceptance. Reconcile effects and check approvals independently before dispatch. Recovery itself starts no work.

Keep the branch paused on missing, denied, removed or incompatible history. A step unfinished at the cut stays unfinished even if evidence later arrives. Reconcile that action separately. Preserve the evidence on its original action.

<a id="summarize-authorized-history"></a>

## Summarize authorized history

The driver selects a prefix using the application's trigger and recent-turn policy. Read just that prefix for the current audience. Supply the summarization model, instruction, output budget and a fresh attempt identity. Allocate separate envelope and body identifiers for the same compaction step. The model receives the authorized messages with no tools or prior provider handle. Use only stable policy text in the instructions. Put private context in sourced history.

Run the application's `before_compaction` hook before admission. It can skip, proceed or retain a fact from the authorized inputs. The hook is trusted to attribute the text correctly. The retained fact survives verbatim in the notice even when the model omits it. A failed check stops the operation. The provider turn, spending authorization and settlement use `run_attempt`. A model receipt must settle before the store can receive a summary.

Save the returned `SummaryWrite` in the driver's store callback as a `compaction` step. Recheck the version and audience there. Commit the attempt link, full derived origins and removable body together. On a failed save reconcile the existing attempt before further work. The receipt and write are private. Keep the original history independently readable. Load the derived notice through `load_history` for every reuse. A missing original, including a transitive source, removes the entire notice. Rebuild from permitted inputs or use the still-authorized originals.

### Summarize a selected prefix <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/summarize_prefix.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/history.{type History}
import dream_agent/summary.{
  type SummaryDriver, type SummaryRequest, type SummaryResult, run_summary,
}
import dream_errors.{type Error}

pub fn summarize_prefix(
  prefix: History,
  job: SummaryRequest,
  driver: SummaryDriver(turn, budget),
) -> Result(SummaryResult(budget), Error(AgentError)) {
  run_summary(prefix, job, driver)
}
```

### Inspect the inputs of a derived notice <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/source_chain.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/history.{type History, type Source, get_sources}

pub fn source_chain(view: History) -> List(Source) {
  get_sources(view)
}
```

<a id="sign-a-bedrock-request"></a>

## Sign a Bedrock request

Select the trusted Bedrock runtime host and AWS region in application configuration. Pass the raw model ID and the exact JSON bytes. The driver gets current keys from its own credential or role provider. Supply the matching session token for temporary keys. The signer uses the timestamp supplied by the caller, the `bedrock` service scope and OTP crypto. A missing identity or invalid key material returns `CredentialsRejected` before sending.

Implement the transport with HTTPS. Use the given POST method, host, path, headers and bytes unchanged. Keep the credential source, signed headers and body out of diagnostics. Record only the `RequestRecord` after applying application policy. Never forward authentication to a different endpoint or include private headers in transport errors. The signer does not fetch keys, perform network I/O or schedule retries.

The fixture signatures were generated offline with AWS Smithy SignatureV4 using synthetic keys. See [AWS Signature Version 4](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_sigv-create-signed-request.html), the [Bedrock runtime model](https://github.com/boto/botocore/blob/develop/botocore/data/bedrock-runtime/2023-09-30/service-2.json) and [streaming invocation](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_InvokeModelWithResponseStream.html).

### Pass temporary keys to a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sign_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock.{
  type Request, type Transport, create_credentials, run_signed_request,
  set_session_token,
}
import dream_agent/failure.{type ProviderFailure}
import gleam/option.{Some}
import gleam/time/timestamp.{type Timestamp}

pub fn sign_request(
  request: Request,
  at: Timestamp,
  access: String,
  secret: String,
  token: String,
  send: Transport(response),
) -> Result(response, ProviderFailure) {
  let identity =
    create_credentials(access_key_id: access, secret_access_key: secret)
    |> set_session_token(token)
  run_signed_request(request, at:, credentials: fn() { Some(identity) }, send:)
}
```

<a id="read-a-bedrock-event-stream"></a>

## Read a Bedrock event stream

Feed bytes from one response in transport order. The reader verifies the prelude and full message checksums specified by [Amazon EventStream](https://smithy.io/2.0/aws/amazon-eventstream.html). It buffers only received fragments. The service owns the protocol's additional payload and header size checks.

For [InvokeModelWithResponseStream](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ResponseStream.html), decode the model's bytes from each `chunk`. For [ConverseStream](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ConverseStreamOutput.html), interpret each named event using the Converse schema. Keep payloads, headers and exception details private. Use `ResponseReady` only after the model adapter has validated the response. Continue checking the transport through EOF before accepting the result. Discard a failed stream. The admission path routes `throttlingException` evidence to the provider gate without scheduling any further work. Never synthesize completion from the end of the connection.

### Read a scripted Bedrock model stream <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_frames.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock_stream.{
  type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
import gleam/list.{reverse, try_fold}
import gleam/result.{try}

pub fn bedrock_frames(
  chunks: List(BitArray),
) -> Result(List(BitArray), ProviderFailure) {
  let stream = create_stream([], handle: handle_event)
  use final <- try(try_fold(chunks, stream, apply_chunk))
  get_stream_result(final)
}

// A scripted model uses a dedicated terminal payload. Real adapters
// must verify their own provider's terminal response.
fn handle_event(
  parts: List(BitArray),
  event: Event,
) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
  use payload <- try(parse_model_chunk(event))
  case payload {
    <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
    _ -> Ok(Reading([payload, ..parts]))
  }
}
```

<a id="use-claude-on-bedrock"></a>

## Use Claude on Bedrock

Choose the Claude adapter for a [Messages model on the Bedrock runtime endpoint](https://docs.aws.amazon.com/bedrock/latest/userguide/model-parameters-anthropic-claude-messages-request-response.html). Sign the returned request with the configured credentials and send the exact body to the trusted host. The model ID belongs in the signed path. The operation selects streaming. The body carries the Bedrock API version, caller-supplied token count, effort and any [structured output or strict tool settings](https://docs.aws.amazon.com/bedrock/latest/userguide/structured-output.html).

Choose a compatible model and region for these features. The adapter does not infer capabilities from an identifier. With either cache request, it adds [explicit checkpoints](https://docs.aws.amazon.com/bedrock/latest/userguide/prompt-caching.html) to the last tool and last stable instruction when present. It requests no specific lifetime. Current instructions and conversation history stay outside those checkpoints. NoCache leaves both unmarked. Provider-held state, server context management and extra model options are rejected before signing.

Pass a successful response through the Claude reader until EOF. Keep progress and tool arguments private. The final result carries the actual stop reason and usage. Only replay signed and redacted blocks through their original provider after checking the audience. A Bedrock block cannot be submitted as a direct Anthropic block or vice versa.

### Prepare a Claude request for Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock.{
  type Request, create_bedrock_model, create_claude_request,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn bedrock_claude(
  model_id: String,
  host: String,
  region: String,
  effort: Effort,
  tokens: Int,
) -> Result(Request, ProviderFailure) {
  ModelRequest(
    reference: "first",
    model: create_bedrock_model(model_id),
    instructions: [StableInstructions("Translate into Italian.")],
    tools: [],
    messages: [UserMessage([UserText("Good morning")])],
    output: None,
    effort:,
    max_output_tokens: tokens,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "example",
  )
  |> create_claude_request(host:, region:)
}
```

### Read Claude message events from Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock.{
  apply_claude_chunk, create_claude_stream, get_claude_response,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelEvent, type ModelResponse}
import gleam/erlang/process.{type Subject}
import gleam/list.{try_fold}
import gleam/result.{try}

pub fn streamed_bedrock_claude(
  chunks: List(BitArray),
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let stream = create_claude_stream(events:)
  use final <- try(try_fold(chunks, stream, apply_claude_chunk))
  get_claude_response(final)
}
```

<a id="run-a-bedrock-provider"></a>

## Run a Bedrock provider

Supply a Runtime for the trusted endpoint. Its profile callback selects ClaudeMessages or ConverseMessages and reports actual context size, tool, structured output and explicit checkpoint support per model. For Converse, the fields callback maps each effort to that model’s additionalModelRequestFields or returns UnsupportedEffort. A successful empty list explicitly requests no extra fields. Map only documented settings for the selected model. Keep credentials in the credential source.

The built-in Converse profile supports text, notices and client tool turns. Unsupported input types and incompatible settings fail before dispatch. The adapter applies [structured output](https://docs.aws.amazon.com/bedrock/latest/userguide/structured-output.html) and explicit prefix checkpoints only for compatible profiles. Keep signed headers private, send the exact bytes and reject HTTP errors in the trusted transport. On success return the request ID, a reader and a close callback. The transport owns the connection. It must report failures as errors and signal clean EOF with None.

For [ConverseStream](https://docs.aws.amazon.com/bedrock/latest/userguide/conversation-inference.html), the AWS request ID supplies the response identity. The reader requires a message stop followed by usage metadata, then clean EOF. Unexpected event shapes fail explicitly. Filtered and malformed stops retain the supplied reason in ResponseIncomplete. Text and tool deltas are private. Invoke tools only on an accepted tool stop after the harness has checked permissions. Use run_attempt for admission, budgeting and accounting.

### Connect a Bedrock transport to a provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock.{type Runtime, create_bedrock_provider}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{
  type ModelEvent, type ModelReceipt, type ModelRequest, run_request,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn bedrock_provider(
  request: ModelRequest,
  runtime: Runtime,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  let provider = create_bedrock_provider(runtime)
  run_request(request, provider, events:)
}
```

<a id="discover-durable-wake-ups"></a>

## Discover durable wake-ups

Install migrations 13 and 14. The journal already writes trigger and target identities in the transaction that commits the corresponding work. Insert a ready row or return a row to ready in that same transaction. The trigger emits an empty notification on dream_agent_wakeups. [PostgreSQL NOTIFY](https://www.postgresql.org/docs/current/sql-notify.html) can combine identical hints at commit. A listener can also miss a hint entirely. Never use a hint as a work count or put tenant, action or run data into its payload.

Call agent_enqueue_wakeup in the same transaction as the originating fact. Supply the organization, the journal’s agent_work_target (trigger ID, target ID and cause), the tree ID when known and the acceptance time. The invoker needs the normal row permissions, including INSERT and SELECT. The database keeps each organization, trigger and target combination once. A conflicting insert reports a unique violation and does not rewrite the prior row.

A trigger can address several targets, and separate triggers can address the same target. An unbound target can acquire a tree when the run is created. Later status and generation changes preserve the original binding and cause. Keep this record when work is consumed. A queued row alone is never proof of current ownership.

Give start_listener two callbacks. The first subscribes to the supplied channel on a dedicated connection, starts buffering hints and confirms that [LISTEN](https://www.postgresql.org/docs/current/sql-listen.html) has committed. The second executes the supplied discovery SQL in a fresh transaction using the authorized tenant or runtime scope. Use the trusted application schema on the search path and grant the reader SELECT on agent_wakeups, SELECT on the organization, root_run_id, generation, owner and lease_until columns of agent_run_trees, and execution of agent_ready_wakeups. The discovery function runs with caller permissions. Do not leave a listener transaction open while handling work.

Process the initial discovery, then pass hints to handle_signal. Rescan after registering for capacity or lease changes to close the race with discovery. A result identifies candidates only. Recheck eligibility and the current tree lease atomically at claim. The harness controls connection cleanup, reconnect and dispatch. On disconnect discard the old listener and start again, including the initial scan. No signal starts an agent, changes its driver or consumes a trigger.

Use `run_claim` with a trusted `ClaimStore`. Reserve capacity atomically under the configured policy and retain a recoverable reservation identity. Verify the exact target, permissions and lease under lock. Report `Ok(Some(receipt))` only after commit, `Ok(None)` for a confirmed miss, and `RolledBack` only for a known rollback. Report `CommitUnknown` when the acknowledgement is lost. Reconcile the transaction and reservation before dispatch or reuse. A release failure preserves both the reservation and any rollback error. The driver owns capacity after a successful claim and still honors manual stepping and the caller's wait choice.

After migration 61, pass the original admission to `agent_load_work_receipt` in a fresh authorized transaction. The lookup excludes the current transaction and matches the original reservation, transaction, worker, organization, tree, run version, observed generation, trigger and target. A historical receipt cannot authorize dispatch. A missing row alone cannot establish rollback or free capacity.

Install migration 56 and grant trusted claim writers insert and authorized recovery readers select on `agent_work_receipts` in the migration transaction. Preserve the transaction ID from `pg_current_xact_id()` with the reservation before commit. After a lost reply, query a fresh authorized snapshot for the original organization, worker, capacity reference, transaction, trigger and target. Verify the tree, version and generations. A match proves the historical claim only. Recheck current ownership before dispatch. An absent record cannot establish rollback while a commit is unresolved or for a claim predating migration 56.

### Reserve capacity for a durable work claim <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/claim_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/wakeup.{
  type ClaimFailure, type ClaimOutcome, type ClaimStore, run_claim,
}

pub fn claim_work(
  target: target,
  store: ClaimStore(target, slot, claim, problem),
) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
  run_claim(target, store)
}
```

### Recover a claim from its original reservation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/claim_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/wakeup.{
  type ClaimFailure, type HistoricalClaim, load_claim_receipt,
}
import gleam/option.{type Option}

pub fn claim_history(
  failure: ClaimFailure(slot, problem),
  lookup: fn(slot) -> Result(Option(#(slot, receipt)), problem),
) -> Result(
  HistoricalClaim(slot, receipt, problem),
  ClaimFailure(slot, problem),
) {
  load_claim_receipt(failure, using: lookup)
}
```

Pass the original `ClaimUnconfirmed` to `load_claim_receipt`. The reservation must identify the durable admission across process loss. In a fresh authorized transaction resolve that admission and use `agent_load_work_receipt` from migration 61. Return the reservation from the row. A mismatch withholds the foreign receipt. Missing evidence leaves the original claim unresolved. Preserve both errors when the lookup fails.

A `HistoricalClaim` records the original failure and the committed receipt. Recheck current ownership and authority before dispatch. This lookup never advances a manual run or frees capacity.

### Discover work after a committed subscription <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/wakeup_listener.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/wakeup.{
  type Listener, type ListenerFailure, type Signal, handle_signal,
  start_listener,
}
import gleam/option.{type Option}

pub fn connect(
  listen: fn(String) -> Result(Nil, problem),
  discover: fn(String) -> Result(work, problem),
) -> Result(#(Listener(work, problem), work), ListenerFailure(problem)) {
  start_listener(listen:, discover:)
}

pub fn revisit(
  listener: Listener(work, problem),
  signal: Signal,
) -> Result(Option(work), ListenerFailure(problem)) {
  handle_signal(listener, signal)
}
```

<a id="protect-complete-text-fields"></a>

## Protect complete text fields

Register secrets with add_secret_text when building your configuration. Each registry has its own filter. Adding a provider registers the complete values of its secret headers, including repeated headers, and the credentials after the scheme in Authorization and Proxy-Authorization. A transport that obtains credentials separately must register those values in the same scope before any output. Keep credentials in services. Never log settings, callbacks, registry values, raw errors or model requests.

At each journal, event, trace and recording boundary, apply the filter to each complete text value before escaping it for storage or sending it. Include error paths. Format typed errors with format_error and protect the resulting message. Never forward private provider deltas. Join fragments into a complete field and apply the appropriate content checks and authorization before delivery. Export a span only after applying remove_span_secrets to the completed span.

The filter replaces matching source bytes with the literal [secret]. Overlap is independent of registration order. Empty values contribute no match. An encoded representation or a substring of a credential may differ from the registered value. Register any such representation that can occur separately. Use trusted schema names and keep sensitive content out of identifiers. The filter cannot intercept a harness writing directly to its own files, logs or database. Keep lossless application state separate from these protected output views.

### Protect an assembled field before JSON encoding <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_field.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/protection.{add_text, create_secrets, remove_secrets}
import dream_agent/provider.{type Provider, add_header_secrets}
import gleam/json.{type Json, string}
import gleam/string.{concat}

pub fn protected_field(
  chunks: List(String),
  provider: Provider,
  token token: String,
) -> Json {
  let secrets =
    create_secrets() |> add_text(token) |> add_header_secrets(provider)
  concat(chunks) |> remove_secrets(secrets) |> string
}
```

### Register private text in one scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_registry.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  type Registry, add_provider, add_secret_text, create_config, get_secrets,
  validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/protection.{remove_secrets}
import dream_agent/provider.{type Provider}
import dream_errors.{type Error}

pub fn protected_registry(
  provider: Provider,
  token: String,
) -> Result(Registry(services), Error(AgentError)) {
  create_config()
  |> add_secret_text(token)
  |> add_provider(provider)
  |> validate_config
}

pub fn protected_text(text: String, registry: Registry(services)) -> String {
  remove_secrets(text, get_secrets(registry))
}
```

### Protect tracing labels before export <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_span.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Registry, get_secrets}
import dream_agent/trace.{type SpanDescription, remove_span_secrets}

pub fn protected_span(
  span: SpanDescription,
  registry: Registry(services),
) -> SpanDescription {
  remove_span_secrets(span, get_secrets(registry))
}
```

<a id="resolve-run-controls"></a>

## Resolve run controls

Choose `RootOnly` for no descendants or `MaxDepth` with a checked positive depth. Supply only the fields an application or run changes. For each field the run takes precedence over the application. The shipped values are depth 3, 20 concurrent agents across the run tree and 50 turns per agent. A per-agent turn override leaves inherited depth and concurrency intact.

A run can supply its own tree budget in place of the application budget. No amount ships with the library. Without either tree budget, require_controls returns BudgetNotSet before a model call, even when an organization has its own cap. Supply all applicable inherited budgets from trusted scope data. A child retains its parent's budget constraints. Keep the same identities across workers, including when two budgets have equal amounts.

Each monetary cap requires ReportedSpend or Reservation. Reported spending can overrun while calls are in flight. A reservation requires a trustworthy upper bound for covered charges. Preserve the versioned conversion when accounting in another unit. Resolution neither reserves money nor chooses a mode. The admission driver must check all scopes together and settle actual usage separately.

Install migration 15 for durable monetary exposure. Write the billable attempt and its agent_exposure rows together under the current ownership and budget locks. Supply the price version, any conversion version, the original bound when known and the outstanding amount. A missing outstanding amount means unknown exposure. A budget row must name its spending mode. The insert captures the scoped budget's mode, amount, unit and scope under a shared row lock. Supplying conflicting terms fails. The invoker must be able to select and lock the budget under its row policy.

For example, suppose a lead has a tree reservation and its child also has a converted organization cap on reported spend. Keep both budget identities on the child's dispatch. A takeover changes the generation used to authorize writes. It leaves the original reservation and the unreported organization amount in place, even when the current budgets use different modes. Reusing an existing ledger with a different mode at the same amount returns `BudgetChanged`.

Read the original terms from each exposure during recovery. A later budget edit cannot change them. A null exposure mode identifies a row written before migration 15. Its original terms are unverified. Reconcile it from independent records before relying on a historical mode. Applying the down migration discards the captured terms. This storage step does not decide whether a charge can be admitted.

### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{create_agent_capacity, create_positive_depth}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
  set_max_depth, set_max_turns,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn run_shape(
  depth depth: Int,
  agents agents: Int,
  turns turns: Int,
) -> Result(Shape, Error(AgentError)) {
  use capacity <- try(create_agent_capacity(agents))
  use levels <- try(create_positive_depth(depth))
  let defaults =
    create_limits()
    |> set_max_depth(MaxDepth(levels))
    |> set_max_concurrent_agents(capacity)
  Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
}
```

### Select which agents occupy a slot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/agent_counting.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/limit.{
  type AgentCounting, type Limits, type Shape, apply_limits, set_agent_counting,
}

pub fn agent_counting(
  run: Limits,
  defaults: Limits,
  counting: AgentCounting,
) -> Shape {
  run |> set_agent_counting(counting) |> apply_limits(defaults)
}
```

The tree includes the lead. CountUnfinished holds a slot for each ready, running or waiting agent until it finishes. This is the default. CountExecuting includes only agents executing work. A waiting agent releases capacity and must acquire a slot before it resumes. The number of unfinished agents can then exceed the execution cap. The numeric cap and the counting mode inherit independently. Keep the resolved choice for all descendants and after takeover.

### Choose a mode for every cost cap <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/limit.{
  type Cap, type SpendMode, ConvertedCostCap, CostCap, add_cap, create_budget,
  get_caps,
}
import dream_agent/money.{type Conversion, type Microdollars}

pub fn run_budget(
  amount: Microdollars,
  mode mode: SpendMode,
  converted converted: Int,
  conversion conversion: Conversion,
  converted_mode selected: SpendMode,
) -> List(Cap) {
  create_budget(CostCap(mode:, amount:))
  |> add_cap(ConvertedCostCap(mode: selected, amount: converted, conversion:))
  |> get_caps
}
```

### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  create_config, create_controls, require_controls, set_budget, set_defaults,
  set_limits, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Budget, type InheritedBudget, type Limits, type ResolvedControls,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn managed_controls(
  tree: Budget,
  defaults defaults: Limits,
  overrides run: Limits,
  inherited inherited: List(InheritedBudget(identity)),
) -> Result(ResolvedControls(identity), Error(AgentError)) {
  let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
  use registry <- try(
    create_config() |> set_defaults(settings) |> validate_config,
  )
  create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
}
```

<a id="record-and-play-model-calls"></a>

## Record and play model calls

Give each test its own file and an explicit mode. Record runs the live callback in the caller and collects completed exchanges. Stop writes a new JSON document at the selected path, replacing its previous contents. Check the stop result. Wait for your calls to finish first. If the owner exits without stopping, the in-memory recording is lost. Playback validates the whole file on open, then returns outcomes in recorded order without calling the live function. Passthrough makes a live call and leaves the file alone.

The exchanges array carries neutral messages, tool definitions and a typed outcome per call. A successful outcome has an assistant message, the provider message ID, stop reason, usage, optional provider state and rate observations. Provider failures use tagged data. Transport settings and raw deltas have no place in this file. A recorded answer never grants permission to use a provider handle or perform a tool call.

Use get_secrets on the registry or build a standalone filter with add_header_secrets and add_text. Keep data synthetic. Record only fixtures authorized for the intended audience. Strings and object keys are filtered before writing and the result must still parse. The file includes opaque provider data and encoded attachments. Do not rely on text matching to scrub binary content. Keep recordings private and apply the application's content policy.

### Embed a neutral message inside a fixture <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embedded_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/message.{type Message, build_decoder, build_json}
import gleam/dynamic/decode.{at}
import gleam/json.{type DecodeError, object, parse, to_string}

pub fn embedded_message(message: Message) -> Result(Message, DecodeError) {
  object([#("message", build_json(message))])
  |> to_string
  |> parse(at(["message"], build_decoder()))
}
```

### Select a recording mode explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recorded_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/protection.{type Secrets}
import dream_agent/provider.{type ModelRequest}
import dream_agent/recorder.{
  type Answer, type Mode, type RecordingFault, run_recorded, start_recorder,
  stop_recorder,
}
import gleam/result.{try}

pub fn recorded_call(
  request: ModelRequest,
  live: fn(ModelRequest) -> Answer,
  file path: String,
  mode selected: Mode,
  secrets secrets: Secrets,
) -> Result(Answer, RecordingFault) {
  use active <- try(start_recorder(file: path, mode: selected, secrets:))
  let outcome = run_recorded(request, active, live:)
  use Nil <- try(stop_recorder(active))
  outcome
}
```

### Monitor cleanup from another process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/watch_recording.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/recorder.{type Recorder, create_monitor}
import gleam/erlang/process.{
  type Down, type Selector, new_selector, select_specific_monitor,
}
import gleam/function.{identity}

pub fn watch_recording(active: Recorder) -> Selector(Down) {
  new_selector() |> select_specific_monitor(create_monitor(active), identity)
}
```

Pass Playback(MessagesAndTools) to check messages and tools in order. Playback(LastMessageOnly) ignores earlier messages and all tools, so use it only when those differences do not matter. Neither selection includes model settings. Supply the same filter when recording and playing. Protected values sharing a placeholder compare equal.

A WrongRequest with RecordingMismatch leaves the next exchange available. Its first diagnostic locates the first changed position in that exchange. Its second describes the closest remaining exchange by number of changed, extra or missing positions. Ties follow file order. Positions start at one within the selected fields. No message text, tool names or arguments appear in either diagnostic. Even an exact later match never skips an exchange.

### Choose which fields playback checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/playback_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/recorder.{type Mode, MessagesAndTools, Playback}

pub fn playback_mode() -> Mode {
  Playback(MessagesAndTools)
}
```

Use create_test_config for offline tests or pipe a configuration through set_offline before validation. Resolve the provider from this registry with find_provider. The guard follows that provider into run_request and run_attempt, including summary calls. RealModelCallRefused stops live adapters before a turn or budget is acquired. The built-in script and playback adapters remain available. A custom adapter is treated as live even if its name matches a fixture.

The guard applies to model dispatch through the protected provider. It cannot sandbox a separately retained provider, a capability description callback, arbitrary harness code or direct live callbacks to run_recorded. Use the playback provider below to avoid supplying any live fallback. Keep capability descriptions pure.

### Start a test with live calls disabled <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offline_test.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Config, add_provider, create_test_config}
import dream_agent/provider.{type Provider}

pub fn offline_test(fixture: Provider) -> Config(Nil) {
  create_test_config() |> add_provider(fixture)
}
```

### Guard an existing configuration <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offline_registry.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  type Config, type Registry, set_offline, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn offline_registry(
  config: Config(services),
) -> Result(Registry(services), Error(AgentError)) {
  config |> set_offline() |> validate_config()
}
```


Pass a recorder opened in Playback mode to create_playback_provider. Register it for the selected model's provider name in place of the live adapter. The adapter never accepts a live sender. A mismatch leaves the exchange available. An exhausted or stopped recording returns its own typed failure. A recorder opened for live traffic returns RealModelCallRefused through this adapter. Stop the recorder when finished.

### Serve a recording without a live fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/playback_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{type Capabilities, type Provider}
import dream_agent/recorder.{type Recorder, create_playback_provider}

pub fn playback_provider(
  active: Recorder,
  describe: fn(String) -> Capabilities,
) -> Provider {
  create_playback_provider(active, name: "example", describe:)
}
```

Use one gate directory per local runtime. Give every adapter sharing a quota the same non-secret key. An independent allowance owner receives `TurnRequested` and offers available capacity with `apply_capacity`. The grant identifies the selected attempt. Debit only a grant and reclaim a `TurnReturned` when budget admission refuses it. Keep offering available capacity while there is demand. Offers can overlap in-flight work. The gate sets no rate or concurrency policy.

On `PauseUntil`, schedule the shared wake for that key using the same monotonic clock. Replace an earlier wake when the deadline extends. A `Paused` result consumes no capacity and needs no caller timer. A grant is never replayed. Keep settlement and recovery in the admission callbacks. Separate directories and nodes do not coordinate.

### Share a provider identity across callers <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_directory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/gate.{
  type Gate, type Gates, type ProviderKey, type Signal, find_gate, start_gates,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn turn_directory(
  keys: List(ProviderKey),
  key: ProviderKey,
  signals: Subject(Signal),
) -> #(Gates, Result(Gate, Error(AgentError))) {
  let gates = start_gates(keys, signals: signals)
  #(gates, find_gate(key, gates))
}
```

### Offer capacity to the next organization <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offer_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Allocation, type Gate, apply_capacity}
import dream_errors.{type Error}

pub fn offer_turn(
  gate: Gate,
  now: Int,
) -> Result(Allocation, Error(AgentError)) {
  apply_capacity(gate, now_milliseconds: now)
}
```

### Connect the gate to provider admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_admission.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Gate, type Turn, handle_outcome, require_turn}
import dream_agent/provider.{
  type Admission, type BudgetEntry, type ModelAttempt, Admission,
}
import dream_errors.{type Error}

pub fn turn_admission(
  gate: Gate,
  organization: String,
  now: fn() -> Int,
  admit: fn(ModelAttempt, Turn) ->
    Result(List(BudgetEntry(budget)), Error(AgentError)),
) -> Admission(Turn, budget) {
  Admission(
    enter: fn(attempt) {
      require_turn(attempt.id, gate, organization: organization)
    },
    admit: admit,
    finish: fn(_attempt, turn, outcome) {
      handle_outcome(turn, outcome, observed_milliseconds: now())
    },
  )
}
```

### Release waiting model callers <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/close_directory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/gate.{type Gates, stop_gates}

pub fn close_directory(gates: Gates) -> Nil {
  stop_gates(gates)
}
```

Pass response headers alongside the configured allowance for that adapter. The local gate assigns its own non-secret scope. Use [Anthropic](https://platform.claude.com/docs/en/api/rate-limits) absolute reset times or [OpenAI](https://developers.openai.com/api/docs/guides/rate-limits) relative intervals. Use `StatedOnly` for adapters without rate counters. The allowance owner receives the original settings as well as any reported ceilings and remaining counters. A missing header supplies no new counter. A reset time alone never requests a retry.

Keep the original result and its accounting evidence if header processing fails. Pass a successful report only to the matching exchange and finish its turn once. Use the wall clock at receipt for HTTP dates and the monotonic clock at receipt for the gate deadline.

### Report provider counters to the correct gate <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Gate, handle_headers}
import dream_agent/provider.{type RateReport, type RateSource, type StatedRates}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn observe_headers(
  headers: List(#(String, String)),
  gate: Gate,
  source: RateSource,
  stated: StatedRates,
  at: Timestamp,
) -> Result(RateReport, Error(AgentError)) {
  handle_headers(headers, gate, source: source, stated: stated, observed_at: at)
}
```

### Attach the snapshot without starting a retry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/gate.{apply_observation}
import dream_agent/provider.{type ModelResponse, type RateReport}

pub fn observed_response(
  response: Result(ModelResponse, ProviderFailure),
  report: RateReport,
) -> Result(ModelResponse, ProviderFailure) {
  apply_observation(response, report)
}
```

<a id="recover-a-model-step"></a>

## Recover a model step

Use the same state and transition functions as a standalone harness. Pin the authorized organization, run, definition, execution and step position together with a stable request reference. A position survives reconstruction. It grants no authority and cannot create a reply.

The trusted store checks current access, run status, version, definition and source permissions on every load. Return the key and request actually read from storage. Join the disposition to the same attempt. A missing body means `MissingBody`. A failed read returns its error. Neither is a vacancy.

For `Vacant`, supply a fresh attempt ID, a provider and its admission callbacks. Claim that exact key once under the current owner and run version. Commit the request body reference, attempt and any budget exposure together with `agent_start_step` before admission succeeds. A competing claim must fail before dispatch. Use `agent_finish_step` to commit a dispatched outcome with its protected reply, accounting and audit facts. Record a budget refusal separately without claiming a send. Only acknowledge a successful commit. Store data under your versioned codec, never a local reply, callback, credential or process reference.

If the finish acknowledgement is lost, keep `Unconfirmed` private and reload. A start without a disposition yields `Reconcile` with the original attempt ID. A settled refusal or failure yields `Stopped`. A matching committed response becomes a fresh reply for this branch. Only `Advanced` yields the next state. No path schedules a retry or evaluates a goal.

### Check a provider receipt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/belongs_to_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/provider.{type ModelReceipt, type ModelRequest, match_receipt}

pub fn belongs_to_request(
  request: ModelRequest,
  receipt: ModelReceipt,
) -> Bool {
  match_receipt(request, receipt)
}
```

### Read a stable step position <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/step_position.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/turn.{
  type StepPosition, type StepRequest, get_request_position,
}

pub fn step_position(request: StepRequest(work, answer)) -> StepPosition {
  get_request_position(request)
}
```

### Drive the current model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/durable_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
  type RequestSettings, run_model_step,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn durable_model(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_model_step(state, load, scope:, settings:)
}
```

For interruptible work, call `run_model_task` in the driver with a fresh private subject owned by the controlling harness. The subject receives a `ModelTask` handle for that invocation. Keep it with the run and version it belongs to. The loader, provider and journal callbacks execute in a separate BEAM process. Acquire process-bound resources there.

Commit cancellation under current authority before calling `stop_model_task`. The stop request is asynchronous. The driver observes interruption after worker exit. Completion can win the race, so fence all admission and settlement writes against the current run version. A local interruption leaves the durable run status unchanged. A started remote request may still be billable. Consult the original journal before resuming, retain receipts and reconcile unresolved dispatches.

### Interrupt a local model worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/model_task.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
  type ModelTask, type RequestSettings, run_model_task, stop_model_task,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn drive_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  run_model_task(state, load, started, scope:, settings:)
}

pub fn interrupt_task(task: ModelTask) -> Nil {
  stop_model_task(task)
}
```

If the worker stops during settlement, rebuild the same turn and load the original step. A committed response returns `Advanced` without another provider send. A rolled-back settlement leaves the admitted request in `Started` and returns `Reconcile` for that attempt. The interruption result alone cannot distinguish these cases.

<a id="deliver-run-events"></a>

## Guard inputs and replies

Attach pure checks to the definition. Each check returns `Pass` or `Trip(reason)`. A callback exception also trips the guardrail. Keep the reason and any exception details private. The first trip stops the checks in that direction. The following example checks literal markers to illustrate the callbacks.

### Check incoming requests and outgoing replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarded_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_guardrail, agent, model}
import dream_agent/guardrail.{
  type Verdict, Pass, Trip, input_guardrail, output_guardrail,
}
import dream_agent/provider.{type Model}
import gleam/string.{contains}

pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
  agent(name: "help")
  |> model(selected)
  |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
  |> add_guardrail(output_guardrail(name: "links", check: check_reply))
}

fn check_request(text: String) -> Verdict {
  case contains(text, "api_key=") {
    True -> Trip("Remove credentials")
    False -> Pass
  }
}

fn check_reply(text: String) -> Verdict {
  case contains(text, "internal.example") {
    True -> Trip("Private link")
    False -> Pass
  }
}
```

`format_input` checks the complete formatted value before the turn offers a model call. This applies to every new input, including restored inputs. If your harness changes a value afterward, run the checks again on the effective text before sending it.

### Validate the effective input after a rewrite <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_rewrite.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, validate_content}
import dream_agent/error.{type AgentError}
import dream_agent/guardrail.{InputText}
import dream_errors.{type Error}

pub fn check_rewrite(
  agent: Agent(services, input, output),
  text: String,
) -> Result(Nil, Error(AgentError)) {
  validate_content(agent, InputText(text))
}
```

Keep provider fragments private. A phrase that spans several fragments may trip a check only once assembled. `parse_output` checks the complete response before handing it to the reader. After rendering, use `create_checked_text` on the complete display value and authorize its sources for the actual audience. Apply the same checks again when reading stored content. If a historical reply fails a current check, withhold it and preserve the original disposition.

For an active run, `handle_tripwire` converts a rejection or crash to `TrippedGuardrail` and passes through unrelated errors unchanged. Store the disposition and the authorized audit together. Publish the summary after commit. The following function prepares the public update for an active run.

### Release a checked reply or a safe disposition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/display_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError, handle_tripwire}
import dream_agent/event.{type Update, RunFinished, create_checked_text}
import dream_agent/outcome.{outcome_to_summary}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn display_reply(
  agent: Agent(services, input, output),
  text: String,
) -> Result(Update, Error(AgentError)) {
  case create_checked_text(agent, text) {
    Ok(update) -> Ok(update)
    Error(problem) -> {
      use outcome <- try(handle_tripwire(problem))
      Ok(RunFinished(outcome_to_summary(outcome)))
    }
  }
}
```

## Deliver run events

Give each reader a subject for public updates and a separately authorized subject if they also need developer diagnostics. Keep raw drafts, arguments and tool reports on the diagnostic channel. Map an execution outcome with `outcome_to_summary` before creating `RunFinished`. A goal assessment is its own event.

The harness chooses who receives the events. Supply trusted checks for `OpenFeed` and `DeliverEntry`. Resolve current access within the reader's organization at each check, including diagnostic permission on the private channel. Verify the originating run, every source and any display labels before sending. Use `create_checked_text` on the final authorized display value. The `CheckedText` payload is an opaque `ReleasedText`. It records that the selected checks passed. It does not authorize a reader or prove the sources are still available. Use separate subjects for separate audiences. A named subject stays bound to the process that opened the subscription. Open a new subscription after a change of owner. A send cannot prove that a process received the entry.

Pass entries in committed order. For example, a parent and a child can each finish step 4. The envelope names the producing run once and retains the event ID and cursor assigned by the journal. A child ID in `AgentSpawned` names the newly created run. This local delivery helper sends the supplied entry. The store owns position allocation, durable replay and recovery.

A consumer can read a checked display value with `get_text`. Use the summary for execution status. No public disposition contains raw output. Keep the original content references in the store and repeat the current release checks on replay. Never reuse a prior release as proof of present authority.

### Read checked text from a public update <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_display.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/event.{type Update, CheckedText, get_text}
import gleam/option.{type Option, None, Some}

pub fn read_display(update: Update) -> Option(String) {
  case update {
    CheckedText(value) -> Some(get_text(value))
    _ -> None
  }
}
```

### Open a public update channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/public_updates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type AccessCheck, type Entry, type FeedId, type Subscription, type Update,
  start_updates,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn public_updates(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Update)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Update)),
) -> Result(Subscription(Update), Error(AgentError)) {
  start_updates(feed, authorize, by: reader, to: subject)
}
```

### Open a separately authorized developer channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/developer_diagnostics.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type AccessCheck, type Diagnostic, type Entry, type FeedId, type Subscription,
  start_diagnostics,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn developer_diagnostics(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Diagnostic)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Diagnostic)),
) -> Result(Subscription(Diagnostic), Error(AgentError)) {
  start_diagnostics(feed, authorize, by: reader, to: subject)
}
```

For PostgreSQL replay, establish the listener before reading committed events. Bind the currently authorized feed, cursor feed, cursor position, authorized visibility and currently permitted event IDs to `priv/feed/resume.sql` in a tenant transaction. Supply both cursor fields as SQL null for a first read. Reject a false `cursor_matches` as a feed mismatch. A matching cursor with a null event ID means the query found no permitted entries. Keep each original feed position, including gaps.

Resolve permissions and source visibility for every recipient within the trusted store. Read content only after authorization. Route each typed entry through the appropriate subscription and recheck access at delivery. On a notification, reconnect or restart, read the journal again after the last acknowledged cursor. Sending to a subject does not acknowledge delivery.

### Deliver a committed entry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/route_event.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/event.{type Entry, type Subscription, route_entry}
import dream_errors.{type Error}

pub fn route_event(
  subscription: Subscription(payload),
  entry: Entry(payload),
) -> Result(Nil, Error(AgentError)) {
  route_entry(subscription, entry)
}
```

<a id="run-protected-tool-batches"></a>

## Run protected tool batches

The harness can validate and admit a call on its own scheduler. Keep the prepared input paired with the reviewed action. For the built-in runner, pass a positive read capacity explicitly. Zero and negative values fail before any binding or dispatch. This capacity counts concurrent read-only tool calls in this batch, independently of the agent count.

Supply the original registered tools and bind each effective proposal to its own action reference, revision, actor and attempt. A proposal ID only correlates the result. Resolution and binding are preparation. The admission callback must check current ownership, authority, approved arguments and relevant budgets and commit the start before returning `Allow`. The integration still checks business preconditions at the destination. Return `Ask` to suspend an action or `Deny` to refuse it. Keep the framework's trusted callbacks separate from untrusted model input.

The runner fills free read slots as tasks finish. It checks caller liveness before each spawn, including after a blocked journal write. Caller loss can race with the check. Keep the committed admission check for every operation. Writes run alone in model order. Store each disposition under current ownership. A worker lost before reporting leaves an uncertain outcome. A failed store leaves the observation unconfirmed. Reconcile before advancing the turn. Keep pending questions and approvals open and project authorized results into the tool reply only when complete. Records retain proposal order even if execution finishes out of order.

### Validate before admitting a tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/prepared_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolOutput, type ToolReply, build_call,
  run_prepared,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn prepared_tool(
  operation: Tool(services),
  admit: fn() -> Result(ToolCall, Error(AgentError)),
  services: services,
  arguments raw: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  use input <- try(build_call(operation, arguments: raw))
  use call <- try(admit())
  Ok(run_prepared(input, call, services))
}
```

When the coordinator observes caller loss, it stops the active batch workers directly, including handlers that trap linked exits. A journal callback already in progress can delay detection. Do not rely on handler cleanup running. Reconcile dispatched effects against the destination before deciding what to do next.

### Drive one protected batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_batch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/batch.{type Controls, type Record, run_batch}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type StepRequest, type ToolBatch, type ToolBatchResult}
import dream_errors.{type Error}

pub fn tool_batch(
  request: StepRequest(ToolBatch, ToolBatchResult),
  controls: Controls(services),
  services: services,
  read_capacity capacity: Int,
) -> Result(List(Record), Error(AgentError)) {
  run_batch(request, controls, services, read_capacity: capacity)
}
```

<a id="account-for-a-run-tree"></a>

## Account for a run tree

Start one ledger for a new tree. Pass the latest committed value to each later transition along with the complete controls for that caller. Include the helper and its ancestors where applicable. Keep the same budget identities and terms. The tree ledger tracks this tree’s share of an organization budget. A shared budget needs an additional transaction spanning all affected trees.

Check the error at the stage that refused the work.

- At run acceptance, `start_run` returns an error with `BudgetNotSet` when neither the request nor the application supplies a tree budget. A helper or organization cap alone cannot fill that role.
- At model admission, `start_model` checks every applicable monetary cap, including converted amounts and inherited caps. A missing catalog entry returns `PriceNotSet(provider, model)`. The provider driver records the refusal as `BudgetRefused` without sending a request or consuming a dispatch. A request, token or tool cap on its own needs no model price.

In the provider admission callback, call `start_model` after acquiring the turn. An error refuses the dispatch. Commit the new ledger, attempt and journal start atomically before returning the budget entries. Apply the same rule to `start_tool` inside the final authorization transaction. A request or tool cap counts a committed start once, even when its reply is lost. A denied proposal consumes no tool slot. Reported requests and proposed tool counts remain on the receipt for audit.

For each token and cost cap specify `ReportedSpend` or `Reservation`. A reported cap can overshoot during overlapping work. Each pending report increments the unknown count. Reservation requires a trustworthy bound for the exact category or monetary unit, including rounding and conversion. Return `None` for an unproven bound. Only reserve work whose charges can be established. This ledger prices the four disjoint token categories using the supplied catalog. Integrations must account for other provider fees separately.

Use `apply_receipt` for completed or late evidence. Return a typed error with `ReturnInvalid` or provide a trusted `VerifyUsage` reader for invalid counts. A failed correction leaves the original state intact. A successful correction preserves the original and verified counts. Inspect the returned record for initial exposure and breached bounds. Keep the original conversion terms in the journal. Persist data, never callbacks or the live ledger. No receipt means no settlement. A cancellation or interruption leaves outstanding exposure in place.

These are pure transitions. The host owns serialization, persistence and matching each receipt to the original dispatch. Two writers independently applying a stale ledger cannot enforce a shared cap.

### Prepare the first model dispatch in a new tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tree_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{
  type Bounds, type Ledger, type Meter, create_ledger, start_model,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/limit.{type ResolvedControls}
import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
import dream_agent/usage.{type Prices}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn tree_budget(
  root: RunId,
  attempt: ModelAttempt,
  controls: ResolvedControls(Uuid),
  prices: Prices,
  bounds: Bounds,
) -> Result(#(Ledger, List(BudgetEntry(Meter))), Error(AgentError)) {
  create_ledger(root)
  |> start_model(attempt, controls, prices, bounds)
}
```

### Count a committed tool start <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{type Ledger, start_tool}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type ResolvedControls}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn tool_dispatch(
  ledger: Ledger,
  attempt: AttemptId,
  controls: ResolvedControls(Uuid),
) -> Result(Ledger, Error(AgentError)) {
  start_tool(ledger, attempt, controls)
}
```

### Reconcile the original attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reconcile_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{
  type Correction, type Ledger, type Record, apply_receipt, get_record,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type ModelReceipt}
import dream_errors.{type Error}
import gleam/option.{type Option}
import gleam/result.{try}

pub fn reconcile_usage(
  ledger: Ledger,
  receipt: ModelReceipt,
  attempt id: AttemptId,
  on_invalid policy: Correction,
) -> Result(#(Ledger, Option(Record)), Error(AgentError)) {
  use updated <- try(apply_receipt(
    ledger,
    receipt,
    attempt: id,
    on_invalid: policy,
  ))
  Ok(#(updated, get_record(updated, id)))
}
```

### Read the balance of every cap in one scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{type Balance, type Ledger, get_balances}
import dream_agent/limit.{type BudgetScope}

pub fn check_usage(ledger: Ledger, scope: BudgetScope) -> List(Balance) {
  get_balances(ledger, scope)
}
```

### Choose the accounting mode for each token cap <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/token_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/limit.{
  type Budget, type SpendMode, TokenCap, TotalTokens, create_budget,
}

pub fn token_budget(tokens: Int, mode mode: SpendMode) -> Budget {
  create_budget(TokenCap(mode:, kind: TotalTokens, tokens:))
}
```

<a id="organization-budgets"></a>

## Share organization budgets

Use the optional `OrganizationLedger` for independent roots that draw from the same budgets. The host authenticates the actor, binds the root to the current organization and serializes each ledger transition with the durable journal write. Keep the ledger private. Its immutable values model accounting transitions and provide no distributed lock or permission to dispatch.

### Check the current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_open.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor}
import dream_agent/accounting.{
  type OrganizationControls, type OrganizationLedger, type OrganizationPolicy,
  create_organization_ledger, load_organization_controls,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/limit.{type ResolvedControls}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn new_account(actor: Actor) -> OrganizationLedger {
  create_organization_ledger(by: actor)
}

pub fn check_scope(
  root: RunId,
  policy: OrganizationPolicy(services),
  controls: ResolvedControls(Uuid),
  actor: Actor,
) -> Result(OrganizationControls, Error(AgentError)) {
  load_organization_controls(root, policy, using: controls, by: actor)
}
```

Create the account once per organization. Restore the latest committed value on subsequent calls. Use `OrganizationPolicy` to load the current organization's applicable budgets in the admission transaction. The host chooses period boundaries and budget identities. Load at run admission and again for each dispatch. Refuse admission on lookup failure or mismatched scope. Never reuse controls from an earlier transaction.

### Admit one organization dispatch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{
  type Bounds, type Meter, type OrganizationControls, type OrganizationLedger,
  start_organization_model, start_organization_tool,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
import dream_agent/usage.{type Prices}
import dream_errors.{type Error}

pub fn admit_request(
  account: OrganizationLedger,
  attempt: ModelAttempt,
  controls: OrganizationControls,
  prices: Prices,
  bounds: Bounds,
) -> Result(#(OrganizationLedger, List(BudgetEntry(Meter))), Error(AgentError)) {
  start_organization_model(account, attempt, controls, prices, bounds)
}

pub fn admit_tool(
  account: OrganizationLedger,
  attempt: AttemptId,
  controls: OrganizationControls,
) -> Result(OrganizationLedger, Error(AgentError)) {
  start_organization_tool(account, attempt, controls)
}
```

Use an attempt ID bound to this organization and root. Commit the returned account and journal start atomically before dispatch. A refused operation leaves the previous value intact. Tree and helper counters belong to the root. Matching organization budgets apply across roots. An identical inherited declaration is charged once. Preserve the spending mode on every cost and token cap.

### Inspect and reconcile organization usage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/org_usage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor}
import dream_agent/accounting.{
  type Balance, type Correction, type OrganizationLedger, type Record,
  apply_organization_receipt, get_organization_balances, get_organization_record,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/provider.{type ModelReceipt}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/option.{type Option}

pub fn settle_usage(
  account: OrganizationLedger,
  receipt: ModelReceipt,
  id: AttemptId,
  policy: Correction,
  actor: Actor,
) -> Result(OrganizationLedger, Error(AgentError)) {
  apply_organization_receipt(
    account,
    receipt,
    attempt: id,
    on_invalid: policy,
    by: actor,
  )
}

pub fn shared_balances(
  account: OrganizationLedger,
  budget: Uuid,
) -> List(Balance) {
  get_organization_balances(account, budget)
}

pub fn original_record(
  account: OrganizationLedger,
  attempt: AttemptId,
) -> Option(#(RunId, Record)) {
  get_organization_record(account, attempt)
}
```

Verify the receipt and its organization and attempt at the trusted boundary. A late receipt uses the original budget identities even when the policy now selects another period. A repeated receipt has no additional effect. Keep unsettled reservations and unknown exposure visible until reconciliation. A reported-spend meter can show an overrun from concurrent requests. Restrict record inspection to authorized diagnostics.

<a id="drive-a-managed-run"></a>

## Drive a managed run

A request draft becomes ready only with a correctly typed input. Use `set_input` for text as well as structured input. The registered binding determines services, input and output. Only a ready request can carry settings, metadata and attachments. Goal and action references describe intent and confer no authority.

Use the same `RunStore` for automatic and manual commands. Supply the trusted registry and a scoped adapter. Resolve all inherited budgets for the current principal and selected pin. In the acceptance transaction recheck authority and the exact registered definition and input codec, enforce the session target, persist the input, bindings and driver, and schedule only automatic work. A new session uses shared order when omitted. An existing session keeps its stored order. Reject an explicit mismatch before writing.

To send new text to the speaker active at submission, use `create_session_request`. The draft holds only the session. Authenticate the caller, resolve a prior delivery first and return its original authorized receipt even after a handoff. For fresh input the store resolves the speaker and order under current authority.

### Send new text to the active session agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/session_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/execution.{type RunRequest, create_session_request, set_input}
import dream_agent/identity.{type SessionId}

pub fn session_input(
  session: SessionId,
  text: String,
) -> RunRequest(services, String, String) {
  create_session_request(session:) |> set_input(text)
}
```

Update `RunStore` constructors to supply `speaker: None` when the adapter has no session lookup, or `Some(resolve)` to enable it. The callback receives the store, session and authenticated principal. Return `Speaker` with that caller, session, stored order, exact registered text agent and definition. Recheck `ActiveSession` against the current speaker, version, caller and order under the acceptance lock. Reject a changed selection. A request never grants access. Use migration 48 for the PostgreSQL lookup. Keep the source and item UUID mapping stable for each trusted source namespace and item ID across restarts.

For a fresh follow-up to an explicitly chosen agent, use `set_input` and `set_session`. Append to the selected history. To continue from the effective input at an existing session or fork, call `create_continuation` with its typed binding. The store's `recording` callback resolves the session and checks current access to the original sources before reading content. Return a `RecordedInput` with its key in this session, stored order, pinned input and registered definition. Return an error for unavailable or removed input. The command checks the tenant, session, order, binding and codec. A later active version cannot reinterpret the recorded value.

Use `set_source` for a delivery with a stable identity. The trusted adapter assigns an identity for unkeyed input. A new session first needs its own ID. For a redelivery, supply that session and the same `InputSource`. For a distinct request, supply a distinct identity, even if the text is identical. Keep the identity of this delivery in `Submission.source` and the earlier input it continues in `Submission.previous`. Neither replaces an intended action reference.

Implement the store's `receipt` callback with a lookup by organization, session, source and source ID. Check current authority, the authenticated sender and the delivery record before returning its original `Acceptance`. Use `Ok(None)` only for a new delivery. An authorized repeat can follow the original run through later transitions and handoffs. A changed explicit agent, driver, goal, action list or incompatible order cannot take that receipt. Replaying an acceptance never gives permission to dispatch again.

At commit, serialize acceptance for the key. Recheck the current audience, source identity, effective input, pin and order under lock. Resolve a competing delivery to the original acceptance. Preserve earlier history, attribute each new input to the authenticated caller and link the accepted key to its initial snapshot and subsequent processing result. Input order is independent of the outbound feed. The store supplies the transaction and persistence.

The automatic start returns an ID. The observation commands return the first qualifying pause or finish. The adapter must observe committed transitions from acceptance even if the owner has moved or already resumed. Load an authorized snapshot to distinguish absence from a failed read.

Manual advance checks the current snapshot before calling the transactional adapter. Under lock the adapter must verify current permissions, expected version, definition and ownership again and claim one unit before any dispatch. Return a new committed version. A stale snapshot never authorizes another step. The command interface does not start a scheduler or provide a backing store.

### Supply the required input and run settings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/ready_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/execution.{
  type RunRequest, create_request, set_budget, set_input, set_limits,
}
import dream_agent/limit.{type Budget, type Limits}

pub fn ready_request(
  binding: AgentBinding(services, input, output),
  input: input,
  limits: Limits,
  budget: Budget,
) -> RunRequest(services, input, output) {
  create_request(agent: binding)
  |> set_input(input)
  |> set_limits(limits)
  |> set_budget(budget)
}
```

### Continue from a recorded input with a distinct delivery identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/continued_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/execution.{
  type InputSource, type RunRequest, create_continuation, set_source,
}
import dream_agent/identity.{type SessionId}

pub fn continued_session(
  session: SessionId,
  agent agent: AgentBinding(services, input, output),
  source source: InputSource,
) -> RunRequest(services, input, output) {
  create_continuation(session, agent:)
  |> set_source(source)
}
```

### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/action.{type ActionRef}
import dream_agent/execution.{
  type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
  set_metadata, set_session, set_session_order,
}
import dream_agent/goal.{type GoalRef}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{type UserPart}
import dream_agent/tool.{type Tool}
import gleam/json.{type Json}

pub fn bound_request(
  request: RunRequest(services, input, output),
  session: SessionId,
  order: SessionOrder,
  goal: GoalRef,
  action: ActionRef,
  tool: Tool(services),
  parts: List(UserPart),
  metadata: Json,
) -> RunRequest(services, input, output) {
  request
  |> set_session(session)
  |> set_session_order(order)
  |> set_goal(goal)
  |> add_action(action, tool:)
  |> add_parts(parts)
  |> set_metadata(metadata)
}
```

### Return the accepted automatic run ID <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/automatic_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type RunRequest, type RunStore, start_run}
import dream_agent/identity.{type RunId}
import dream_errors.{type Error}

pub fn automatic_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(RunId, Error(AgentError)) {
  start_run(request, commands, by: person)
}
```

Use `run_agent` when your harness hands control back to the caller at the first pause or finish. You can pass it directly as a callback taking a ready request, a command store and a principal. Use `run_agent_until` when the caller supplies the return condition. Choose `OnPauseOrFinish` for the same behavior or `OnFinish` to wait through pauses until execution ends. Neither command waits for a separate goal assessment.

### Observe the first pause or finish <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/pause_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunRequest, type RunStore, run_agent,
}
import dream_errors.{type Error}

pub fn pause_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  run_agent(request, commands, by: person)
}
```

### Wait for the selected transition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ReturnWhen, type Run, type RunRequest, type RunStore, run_agent_until,
}
import dream_errors.{type Error}

pub fn observe_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
  return_when choice: ReturnWhen,
) -> Result(Run, Error(AgentError)) {
  run_agent_until(request, commands, by: person, return_when: choice)
}
```

### Distinguish an absent run from a failed read <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run, type RunStore, load_run}
import dream_agent/identity.{type RunId}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_run(
  id: RunId,
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Option(Run), Error(AgentError)) {
  load_run(id, commands, by: person)
}
```

Read output from a snapshot the caller is authorized to see. Pass its scoped registry and the trusted binding and definition used at registration. `get_output` checks that the producing pin is installed and matches the binding and version. Keep the exact locally registered binding and definition. The registry compares the actual binding and definition locally before decoding. It never compares the generated wrapper functions. A replacement codec with the same version is refused. On restart register the proper version locally and resolve its pin again. Keep historical registrations available when a fork or a handoff still refers to them.

A text result is a string even if its contents look like JSON. A structured result retains its JSON type. A pending run returns `OutputPending`. A terminal run without output returns `RunFinished` with its outcome. Neither case invokes a decoder. An unavailable registration returns `DefinitionUnavailable` and a malformed value retains its `StoredOutputInvalid` decoding error.

### Decode a completed result with its producing definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_typed_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run, get_output}
import dream_errors.{type Error}

pub fn read_typed_output(
  run: Run,
  registry: Registry(services),
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Result(output, Error(AgentError)) {
  get_output(run, registry, of: binding, definition:)
}
```

The store supplies the assessment for that run version. Use `Assessment(NotAssessed, [], [])` before any findings are available. A missing goal has `None` in the goal field. A supplied goal can also be unchecked. Use `Unknown` when an evaluator actually checked and the evidence was inconclusive.

Keep each requirement's finding and evidence separate. For example, a confirmed refund and a failed confirmation email can yield `PartiallyAchieved` even when execution completed. A run can also fail after an effect achieved the entire goal. The evaluator decides what the evidence means. Never compute the result from the terminal status or copy it from another run sharing the goal.

### Read an execution and its goal assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_assessment.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/execution.{type Run}
import dream_agent/goal.{type Assessment, type GoalRef}
import dream_agent/outcome.{type RunStatus}
import gleam/option.{type Option}

pub fn read_assessment(run: Run) -> #(RunStatus, Option(GoalRef), Assessment) {
  #(run.status, run.goal, run.assessment)
}
```

### Create and advance one manual unit <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/manual_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunRequest, type RunStore, create_run, run_next_step,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn manual_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  use ready <- try(create_run(request, commands, by: person))
  run_next_step(ready, commands, by: person)
}
```

Use `apply_run_control` with an authorized snapshot and a transaction-scoped `ControlStore`. Pass `Cancel(reason)` or `Resume` explicitly. The store loads current authority for the exact operation, records the verdict and returns the locked run and authenticated submitter only when allowed. A denial or review requirement leaves the run unchanged.

The writer must bind approval to the exact operation, version and details. Recheck authority, lease generation and ownership at the write. Use `agent_control_run` with removable reason content for cancellation or an authorized reconstructed transcript for resume. Cancel descendants first in the same transaction. Roll back on error. Commit before returning a new snapshot to observers or stopping workers for the cancelled version. Re-read on uncertain commit. Resume returns a cancelled run to `Ready` for separate admission and preserves its goal assessment.

The storage check exercises this boundary across three independent VMs. The first commits a cancellation. The second submits the earlier snapshot and rolls back before the writer runs. The third resumes the cancelled version. A fresh connection checks both audit records and the ready state. The fixture uses a fixed principal and policy for this scenario. A real adapter must load current permissions and transcript sources in the transaction.

### Apply a change to a checked run snapshot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_control.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ControlStore, type Run, type RunControl, apply_run_control,
}
import dream_errors.{type Error}

pub fn control_snapshot(
  run: Run,
  store: ControlStore(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  apply_run_control(run, store, by: caller, change:)
}
```

Use `run_control` when the harness supplies a transaction runner and a private worker registry. Run the callback once and acknowledge its result only after commit. The interruption callback receives the organization, run ID and **previous** version. Resolve that exact entry and call `stop_model_task` for its live model handle. Never fall back to a replacement worker. The signal is local and asynchronous. A lost acknowledgement or a crash after commit requires recovery from durable state. Keep dispatch and completion checks in force even if a signal never arrives.

### Interrupt a worker after cancellation commits <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/control_worker.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ControlDriver, type Run, type RunControl, run_control,
}
import dream_errors.{type Error}

pub fn control_worker(
  run: Run,
  driver: ControlDriver(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  run_control(run, driver, by: caller, change:)
}
```

<a id="define-typed-topics"></a>

## Define typed topics

The harness supplies the original message ID and chooses the codec version. Keep the topic name and version with each publication. Pair a schema with a JSON writer, including any Dream JSON encoders the application uses. Exercise both directions for real payloads. The compiler checks the value types, but it cannot prove that a writer uses the right field names.

### Route a structured event by its fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/alert_topic.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{DefinitionVersion}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/topic.{
  type Topic, set_message_key, set_message_subject, topic,
}
import gleam/json.{type Json, object, string}

pub type Alert {
  Alert(id: String, service: String)
}

pub fn alert_topic() -> Topic(Alert) {
  let schema = {
    use id <- field("id", string_schema(), "Event identifier")
    use service <- field("service", string_schema(), "Affected service")
    build_schema(Alert(id, service))
  }
  topic(
    name: "alert.fired",
    version: DefinitionVersion("v1"),
    schema:,
    to_json: alert_to_json,
  )
  |> set_message_key(get_alert_id)
  |> set_message_subject(get_alert_subject)
}

fn alert_to_json(alert: Alert) -> Json {
  object([#("id", string(alert.id)), #("service", string(alert.service))])
}

fn get_alert_id(alert: Alert) -> String {
  alert.id
}

fn get_alert_subject(alert: Alert) -> String {
  "service/" <> alert.service
}
```

The optional key selects a deduplication group. Without a key the UUID of the original message serves as the key. A subject can select a session. An absent subject stays absent. Neither value identifies an authorized reader.

### Declare a versioned text channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/text_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/topic.{type Topic, create_text_topic}

pub fn text_channel(version: DefinitionVersion) -> Topic(String) {
  create_text_topic(name: "notes", version:)
}
```

Use the codec from the named source of this topic. Authorize the operation and select the original codec in the trusted scope before reading a stored publication. Restore the original ID, key and subject even if routing functions have since changed. A different name or version yields `DefinitionUnavailable` before parsing. Persist the removable body separately from routing evidence.

### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/topic.{
  type Message, type MessageId, type Topic, Completion, Named, build_message,
  deserialize_publication, get_source, serialize_publication,
}
import dream_errors.{type Error}
import gleam/option.{type Option, None, Some}

pub fn deliver_alert(
  channel: Topic(value),
  body: value,
  id: MessageId,
) -> Option(Result(Message(value), Error(AgentError))) {
  case get_source(channel) {
    Named(codec) -> {
      let message = build_message(channel, body, id:)
      let stored = serialize_publication(message, using: codec)
      Some(deserialize_publication(stored, using: codec))
    }
    Completion(_) -> None
  }
}
```

A completion subscription follows the producer's stable `AgentRef` and carries its output type. For a completion this named-message example returns `None`. The managed path uses the producing run's pinned definition and `get_output` instead. Verify the producer and current access before routing results. A completion topic alone confers no permission. These functions do no publishing, deduplication or session dispatch.

### Follow the producing agent across renames <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/completion_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding, get_completion_topic}
import dream_agent/topic.{type Topic}

pub fn completion_channel(
  binding: AgentBinding(services, input, output),
) -> Topic(output) {
  get_completion_topic(binding)
}
```

<a id="compare-dataset-results"></a>

## Compare dataset results

Provide an observation function for your typed inputs. It can return a deterministic fixture or read an authorized run snapshot and its recorded evaluator. Resolve the assessment for that run version, even when another run shares the same goal. The harness controls execution, authorization and any external effects.

### Compare execution and a refund assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/evaluate_refunds.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/evaluation.{
  type Observation, type Report, Expectation, add_case, dataset, run_evaluation,
}
import dream_agent/goal.{Achieved, Unmet}
import dream_agent/outcome.{ExecutionCompleted, ExecutionFailed}
import dream_errors.{type Error}
import gleam/option.{None, Some}

pub fn evaluate_refunds(
  observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
) -> Report(evaluator) {
  dataset(name: "refunds")
  |> add_case(
    name: "declined",
    input: "order A",
    expect: Expectation(ExecutionCompleted, Unmet, Some("refund")),
  )
  |> add_case(
    name: "confirmed before failure",
    input: "order B",
    expect: Expectation(ExecutionFailed, Achieved, None),
  )
  |> run_evaluation(observe)
}
```

Each report entry retains the expected values, source run, version, producing pin, evaluator, assessment and evidence references. Restrict the report to authorized readers. An observation error belongs to its case and is distinct from a run whose execution failed.

Use `run_judged_evaluation` when you also want a score. Choose a stable reference for each input so two cases with the same name remain attributable. A reference can point to separately removable content. The report keeps that reference and the exact judge configuration. Store it privately. A reason, error or model option can contain sensitive information.

### Score a checked reply against a named rubric <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/score_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/evaluation.{
  type Judge, type JudgeInput, type JudgedReport, type Observation, type Score,
  Expectation, add_case, dataset, judge, run_judged_evaluation,
}
import dream_agent/goal.{Unmet}
import dream_agent/outcome.{ExecutionCompleted}
import dream_agent/provider.{type Model}
import dream_errors.{type Error}
import gleam/option.{None}

pub fn score_reply(
  model: Model,
  observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
  identify: fn(String) -> reference,
  score: fn(Judge, JudgeInput(String)) -> Result(Score(value), Error(failure)),
) -> JudgedReport(reference, evaluator, value, failure) {
  let reviewer =
    judge(name: "clarity", model: model, rubric: "Does the reply explain why?")
  dataset(name: "refunds")
  |> add_case(
    name: "declined",
    input: "order A",
    expect: Expectation(ExecutionCompleted, Unmet, None),
  )
  |> run_judged_evaluation(
    observe,
    judged_by: reviewer,
    identify: identify,
    score: score,
  )
}
```

The scoring callback receives the judge, the case input and the checked text or JSON output with its source run and version. Use a scripted callback in tests. For live scoring, authorize disclosure of both input and output, apply the judge's budget before dispatch and keep credentials in the adapter. Supply a typed score and a reason or return a typed error.

A negative score is still `Scored`. A scoring error yields `JudgeFailed` alongside the original comparison. An observation without completed output yields `NoOutput`. A failed observation remains a case error. Neither failure prevents comparisons for later cases. Use `run_evaluation` for comparisons alone.

Read the execution match and goal match separately. A checked reply saying “No refund issued” contains “refund” and can correctly accompany an unmet goal. Conversely, a receipt can prove achievement even if execution later fails. A pending snapshot has no terminal summary. A requested text assertion matches only checked text. Omitting the assertion leaves its result absent. These comparisons never write a new assessment.

### Score an authorized live run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_score.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/evaluation.{
  type LiveEvaluation, type LiveResult, type LiveSource, run_sampled_evaluation,
}

pub fn score_live_run(
  source: LiveSource,
  plan: LiveEvaluation(budget, value, failure),
) -> LiveResult(value, failure) {
  run_sampled_evaluation(source, plan)
}
```

Run the helper from an evaluation worker after execution commits. Supply the candidate's organization, run ID, run version and agent pin. Use a selection function that reads only those coordinates. Excluded candidates never reach the content store. The harness owns selection policy and scheduling.

The authorization adapter must check the intended judge and every source for the current audience in the same read. Return only the permitted snapshot. A mismatch yields `ChangedSource`. A failed authorized read yields `UnavailableSource`. Only a completed, checked output goes to the scoring adapter. Admit and reconcile the judge against its own budget before returning a rating. Never send private ratings or adapter errors through the public feed.

Install migration 42. Give the trusted score writer scoped SELECT and INSERT on `agent_evaluations` and the privileges to lock its source run. Store the protected score separately. Under current authority, insert its reference with the exact source, immutable judge definition, authorization evidence and evaluation budget references. The insert locks the original completed run for validation and refuses an outdated version. Recheck read permissions on retrieval. Delete derived content through its reference when its source is removed.

<a id="check-managed-operations"></a>

## Check managed operations

Use `dream_agent/access.Operation` as the operation type in Dream Access. Select the exact operation for each check. Load its actor, organization, owner and resource from trusted state. Permission to read a run is independent of diagnostic access. A memory write cannot authorize publication of trusted instructions. Check the specific procedure and version.

Use a trusted reader to supply the current caller’s permitted skills
on each invocation. Load only reviewed content and return safe failures.
Both tools use exact catalogue keys. They never open paths or run scripts.
Check permission on each bound tool before invoking it.

### Separate skill metadata from Markdown <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillDocument, parse_skill_document}
import dream_errors.{type Error}

pub fn skill_document(
  source: String,
) -> Result(SkillDocument, Error(AgentError)) {
  parse_skill_document(source)
}
```

Use `parse_skill_document` on text from a trusted reader before decoding the YAML. It separates the opening and closing `---` lines from the original header and body. A missing opening line yields `MissingFrontmatter`. An absent closing line yields `UnclosedFrontmatter`. Indented separators belong to the YAML and later Markdown separators stay in the body.

The parts remain untrusted. Validate the metadata, resolve permitted resources and authorize publication separately. Parsing alone never installs instructions, grants access to tools or runs scripts.

### Check required skill fields after decoding YAML <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_fields.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillMetadata, validate_skill_fields}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn skill_fields(
  fields: Dict(String, Dynamic),
) -> Result(SkillMetadata, Error(AgentError)) {
  validate_skill_fields(fields)
}
```

Pass the decoded YAML mapping from the source adapter to `validate_skill_fields`. It checks for a text `name` and `description` and identifies a missing field separately from a field of the wrong type. It preserves multiline text. Errors omit the source values. Validate the contents and folder identity separately. Retain the full header for tool selection, including any `allowed-tools` declaration. The two display fields alone cannot establish what a skill may do.


### Check skill lengths before export <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_lengths.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillMetadata, validate_skill_lengths}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn portable_fields(
  fields: Dict(String, Dynamic),
) -> Result(SkillMetadata, Error(AgentError)) {
  validate_skill_lengths(fields)
}
```

Call `validate_skill_lengths` when preparing portable skills. The [Agent Skills reference validator](https://github.com/agentskills/agentskills/blob/main/skills-ref/src/skills_ref/validator.py) counts the name after trimming and Unicode NFKC normalization. It requires 1 to 64 code points. It checks the unmodified description for at most 1,024 code points and requires non-whitespace text. If present, `compatibility` must be text with at most 500 code points. The check preserves the original strings. Folder identity, name spelling, content review and tool authorization remain separate.

### Read authorized skill content <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_resources.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/skill.{type Skill, create_skill_tools}
import dream_agent/tool.{type Tool, type ToolCall, type ToolFailure}
import gleam/dict.{type Dict}

pub fn skill_resources(
  load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
) -> List(Tool(services)) {
  create_skill_tools(load)
}
```

Resolve skill declarations to stable references through the trusted registry. Keep only the original offered bindings in their existing order. An empty set selects nothing. A selection grants no authority. Recheck the current actor and action at dispatch.

### Narrow the tools offered to a skill <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/access.{type ToolBinding, type ToolRef, get_skill_tools}
import gleam/set.{from_list}

pub fn skill_tools(
  offered: List(ToolBinding(services)),
  resolved: List(ToolRef),
) -> List(ToolBinding(services)) {
  get_skill_tools(offered, allowed: from_list(resolved))
}
```

### Bind a tool to its durable identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/access.{
  type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
  get_tool_ref,
}
import dream_agent/tool.{type Tool, type ToolContract, get_contract}
import dream_uuid.{type Uuid}

pub fn register_tool(
  operation: Tool(services),
  stored_id: Uuid,
) -> ToolBinding(services) {
  create_tool_binding(operation, reference: create_tool_ref(stored_id))
}

pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
  #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
}
```

Choose the tool’s stable reference when registering it. Keep the reference when renaming the same tool. Assign a different one to a replacement even when the name and input schema match. The registry supplies the trusted pair. Never take it from model text or a provider call ID. The same tool can be used in multiple agents. Keep the ordered agent path in the actor.

### Check a managed tool with Dream Access <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_access.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{
  type Actor, type Rules, type Verdict, Action, authorize_action,
}
import dream_agent/access.{
  type Operation, type ToolBinding, CallTool, get_tool_ref,
}
import gleam/option.{None}

pub fn tool_access(
  binding: ToolBinding(services),
  rules: Rules(Operation),
  actor: Actor,
  organization: String,
) -> Verdict {
  let operation = CallTool(get_tool_ref(binding))
  authorize_action(rules, actor, Action(operation, organization, None))
}
```

The example checks an organization-scoped tool with no individual owner. For owned resources, supply the verified owner. Follow the applicable policy for any server-level check. Permission to use a tool is separate from deciding a review or committing dispatch. Bind each approval and dispatch to the current action and revision. Use Dream Access’s audited authorization entry point when recording a verdict. Revalidate authority at the point of use.

### Name a publication permission from the typed source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publication_access.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Permission, permission}
import dream_agent/access.{type Operation, create_publish_action}
import dream_agent/topic.{type Topic}

pub fn publication_access(topic: Topic(value)) -> Permission(Operation) {
  permission(create_publish_action(topic))
}
```

Named publication keys contain the topic name and codec version. Completion permission follows the producing reference. Neither identifies a particular recipient. Apply the appropriate reader checks separately. The operation values do not load grants, resolve a saved policy or execute any action.

<a id="authorize-effective-input"></a>

## Authorize the effective input

Pass a trusted tool binding and an authenticated call. Resolve the target organization and owner from the resource. The harness supplies a `ToolPolicy` with the matching hooks in order, one function to load current Dream Access rules and another to assign revisions. The loader receives the proposed arguments each time. Check current actor authority there and return an error if the original authority has changed.

### Check a proposed tool input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorize_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/access.{type ToolBinding}
import dream_agent/authorization.{
  type ToolDecision, type ToolPolicy, authorize_tool,
}
import dream_agent/tool.{type ToolCall}
import gleam/json.{type Json}

pub fn authorize_input(
  binding: ToolBinding(services),
  policy: ToolPolicy(context),
  context: context,
  call: ToolCall,
  arguments: Json,
) -> ToolDecision {
  authorize_tool(binding, policy, context, call:, arguments:)
}
```

An initial denial stops the hooks. A hook can refuse the call, keep the current proposal, request review or return `RewriteCall(arguments: changed)`. Every replacement goes through the bound tool’s input schema. Only then does the harness receive the previous request and the new input in `revise`. Bind a fresh revision to the same intended action. Check persisted history for reuse, including across restarts. Dream Agent also detects reuse within this check.

A new rule evaluation follows each continuing hook. A denial stops the sequence. Earlier requirements survive a later allow. An unchanged rule requirement is carried once across evaluations. For example, changing the refund amount cannot remove an earlier requirement to ask a reviewer. A failed hook denies the request. A schema, policy or revision error leaves the call unauthorized.

### Use the checked proposal

This check never executes a tool. A managed driver applies the remaining mode and review checks to the returned request. For a rewrite, prepare the returned arguments with that binding. Passing an allow verdict back to a batch that has already prepared the previous input would send the wrong arguments. Before dispatch, atomically verify current ownership, authority and approval for the exact revision.

Record the run, action reference and ordered checks together with the disposition in the same transaction. Each rule check carries its revision, actor, operation, verdict and basis. Keep raw arguments, failures and exception details in protected diagnostics, separate from durable audit facts. Never expose a tool decision as a public update.

<a id="helper-journals"></a>

## Share a run

The harness identifies the people who will receive output. Call `set_readers` with those principals on a ready request. A recipient can read a receipt if authorized without being able to issue or approve the underlying action. A qualified reviewer may receive authorized decision details without becoming a recipient. Check acting, reviewing and reading independently.

### Name the recipients of a shared run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer_in_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunStore, create_request, run_agent, set_input, set_readers,
}
import dream_errors.{type Error}

pub fn answer_in_channel(
  agent: AgentBinding(services, String, output),
  question: String,
  channel_members: List(Principal),
  commands: RunStore(store, services, String, output),
  by member: Principal,
) -> Result(Run, Error(AgentError)) {
  create_request(agent:)
  |> set_input(question)
  |> set_readers(channel_members)
  |> run_agent(commands, by: member)
}
```

The command keeps only organization and person IDs from the list. Preserve `Submission.readers` in the supplied order. Record the authenticated starter separately in `Run.audience`. Keep the same identities on redelivery, helper starts, helper reports and handoffs. Reject a foreign organization. Reload current membership and restrictions at each use. Prior role lists are unsuitable for authorization.

Install migration 28 for managed storage. Insert `agent_tree_audiences(organization, root_run_id, reader_ids)` in the acceptance transaction, including an explicit empty array when the starter is the only required person. The trusted writer verifies each identity and saves the person IDs in order. Resolve the starter and recipients for any member with `agent_load_run_audience(organization, run_id)`. A missing row gives no evidence about the audience. Recover the trusted recipient list before sharing an older run. Further restrictions imposed by the application still apply.

For each shared operation resolve the starter and all required people using current grants. Pass the complete result of Dream Access authorization to the store. The starter must still be represented when an agent acts independently. The receiving agent may impose additional checks. Use a single store query to enforce every predicate against the same item before loading bodies or writing. A missing or revoked member cannot drop out of a join. See the [reconnect and revocation example](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/reload_audience.sql).

### Read history for the full run audience <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/shared_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/history.{type History, type Selection}
import dream_agent/sharing.{load_shared_history}
import dream_errors.{type Error}

pub fn shared_history(
  run: Run,
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
) -> Result(History, Error(AgentError)) {
  load_shared_history(run, journal, read, for: audience)
}
```

Keep journal queries bound to the selected session. Verify the current run, membership and source permissions in the read transaction. The shared audit adapter also verifies the caller's right to inspect this decision. Return only authorized details. An audit entry can remain visible after the detail was removed. Never reuse a returned view as proof of access.

### Check audit access separately from receipt access <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/shared_audit.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess, type Principal}
import dream_agent/audit.{type AuditRecord}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/identity.{type DecisionId}
import dream_agent/sharing.{type SharedAuditStore, load_shared_audit_records}
import dream_errors.{type Error}

pub fn shared_audit(
  run: Run,
  store: SharedAuditStore(connection, detail),
  decision decision: DecisionId,
  by person: Principal,
  for audience: AudienceAccess,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  load_shared_audit_records(run, store, decision:, by: person, for: audience)
}
```

## Hand off an active session

The harness chooses the next agent. It can offer a model a menu of destinations with `add_handoff`. Keep the typed target from the declaration and check a proposed choice with `has_handoff`. Two agents may share a display name. Match the actual local value before using its managed binding. The name and description convey no authority. A harness that selects a target in application code can use the managed transfer directly.

### Declare and match a handoff by agent value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/destinations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{
  type Agent, type Destination, add_handoff, get_handoffs, has_handoff,
}

pub fn destinations(
  source: Agent(services, input, output),
  to target: Agent(services, next_input, next_output),
  description description: String,
) -> #(List(Destination), Bool) {
  let declared = source |> add_handoff(to: target, description:)
  #(get_handoffs(declared), has_handoff(declared, to: target))
}
```

Use `run_handoff` with a trusted transaction. Supply a `HandoffRequest` containing the current run, shared tree claim and identity of the triggering input. Resolve the exact target registration. The authority callback checks `Handoff(run, pin)` for that destination, records the verdict and returns the locked run, claim and receiving audience only on success. A refusal or review leaves the active agent unchanged. Commit the verdict. Roll back an error.

Bind the history query to `HandoffRead.current` and `destination`. Resolve current permission for the new actor and every reader in one query. Keep source references on every item. Discard unavailable items and any summary with missing inputs. Rebuild provider context for the new agent. Return the authorized history only to the driver, and recheck access before using it on a later turn.

Under the same lock, `save` verifies current permission, membership, version, lease owner, generation, expiry and delivery identity. Append the source, old and new pins and speaker transition. Change the active definition for the next turn. Return a fresh run version. Keep the run, session, input order, pending positions, prior authors, assessments and budget chain. A handoff starts no child or new server lease. The adapter owns storage, transaction commit and delivery deduplication.

### Transfer an active run to a registered agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/transfer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/handoff.{
  type HandoffRequest, type HandoffResult, type HandoffStore, run_handoff,
}
import dream_errors.{type Error}

pub fn transfer(
  request: HandoffRequest,
  store: HandoffStore(transaction, caller, services),
  by caller: caller,
  to agent: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  run_handoff(request, store, by: caller, to: agent, definition:)
}
```

## Run a helper

A harness can start a registered text-input agent under the current run. The child has a separate run ID, session, definition and journal. Its parent and the rest of the tree share an ownership claim and a budget. The harness controls scheduling. Treat the report as untrusted tool data and check the current audience before sharing it.

### Start a helper and recover its report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/helper_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/subagent.{
  type Helper, type HelperStore, type Parent, type TreeClaim, get_child,
  load_helper, save_report, start_helper,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn ask_helper(
  parent: Parent,
  commands: HelperStore(store, services),
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
  question: String,
) -> Result(RunId, Error(AgentError)) {
  use helper <- try(start_helper(
    parent,
    commands,
    agent:,
    definition:,
    input: question,
  ))
  Ok(get_child(helper).run.id)
}

pub fn recover(
  id: RunId,
  commands: HelperStore(store, services),
  parent: Parent,
  agent: AgentBinding(services, String, output),
  definition: Definition(String, output),
) -> Result(Helper(services, output), Error(AgentError)) {
  load_helper(id, commands, parent:, agent:, definition:)
}

pub fn deliver(
  helper: Helper(services, output),
  commands: HelperStore(store, services),
  claim: TreeClaim,
) -> Result(output, Error(AgentError)) {
  save_report(helper, commands, claim:)
}
```

### Connect the store

1. Bind `HelperStore` to an authenticated store and registry. Use the parent snapshot, its resolved controls and its current tree claim. In the start transaction check caller authority, the registered definition and all inherited budgets against locked storage. Save the encoded input as removable content. Use migration 16 and `agent_start_helper` to start the parent and child steps together. Supply separate run and session identities and the resolved order of the new session. Return the accepted child only after commit.
2. Finish the committed spawn and child input steps with `agent_finish_step` in a later transaction. The driver runs the child. Persist the child's final result reference with its finished step and run. Keep the source and authorization data with that result.
3. Load the child by its ID after a restart. Resolve its original registration, including a historical version when necessary. The read callback must check current access. Supply the current owner's claim even if the same server reclaimed the tree.
4. To deliver a report, Dream Agent reads the child again and checks the typed output. In the report callback recheck permission, the exact child version, result and ancestry under lock. Call `agent_start_helper_report` for the committed final sequence. It links the result to the immediate parent's journal once. Finish the report in a subsequent transaction before acknowledging success. On an uncertain commit, inspect the durable link and step state before taking any further action. A waiting parent still needs admission to run.

### Apply the resolved tree settings

Persist the resolved `depth`, `concurrent_agents` and `agent_counting` in the root's limits. Write `count_unfinished` or `count_executing` from the effective setting. A missing counting field on a previous tree means `count_unfinished`. Preserve the budget and inherited controls in the same tree. A new child inherits its parent’s controls.

Use `agent_resume_member` to change a ready or waiting run to running. A wake-up alone cannot reserve capacity. Starting and resuming use the same tree row. They update that row without changing ownership so an older transaction cannot reuse a slot that a competitor just acquired. Propagate a database conflict to the harness. The framework does not select a retry policy.

<a id="sandbox-session"></a>

## Own a sandbox session

Build a `Sandbox` with the selected backend settings and its `open`, `authorize`, `execute` and `close` functions. The settings, resource, operation and output types must agree. An adapter must establish real isolation in the selected environment. A process in the Erlang VM alone cannot isolate a shell command. If the backend cannot enforce the supplied settings, return `BackendUnavailable` and release any partially acquired resources. Never fall back to running on the host.

### Use the backend selected for a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sandbox_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/sandbox.{
  type Request, type Sandbox, type Scope, type Session, run_operation,
  start_session, stop_session,
}
import dream_errors.{type Error}

pub fn open_workspace(
  sandbox: Sandbox(settings, resource, operation, output),
  scope: Scope,
) -> Result(Session(operation, output), Error(AgentError)) {
  start_session(sandbox, scope:)
}

pub fn perform_work(
  session: Session(operation, output),
  request: Request(operation),
) -> Result(output, Error(AgentError)) {
  run_operation(session, request)
}

pub fn close_workspace(
  session: Session(operation, output),
) -> Result(Nil, Error(AgentError)) {
  stop_session(session)
}
```

The supervised run owner opens the session with a `Scope` from the authenticated run record. Keep the session private to that run. Open a separate session for an isolated helper. Construct each `Request` from the trusted invocation. Its actor and run come from the driver. Keep the action reference, revision and any supporting evidence with the typed operation.

Call `run_operation` only after scheduling and durable admission. The session checks the run and organization. The authorization callback must check current permissions for that exact operation. The backend must check business preconditions and maintain isolation throughout execution. Each admitted call runs in a linked worker. Keep backend state in a resource that its workers can safely use. The harness controls scheduling and interruption.

Close the session when the run ends. Explicit shutdown and owner loss interrupt active workers before calling the backend's cleanup function on the process that opened the resource. A failed close returns a typed failure. Callers interrupted by owner loss retain any cleanup failure inside `SandboxInterrupted`. A backend must also handle abrupt loss of its resource process and reconcile external resources independently. Keep private diagnostics out of public events. Reconcile uncertain effects before dispatching again.

<a id="remote-sandbox"></a>

## Use a remote sandbox

Build a `RemoteTransport` for the service's authenticated control API. Pass its URL and credential separately from the restrictions, job and operation. Keep the key out of the sandbox, model requests and logs. Use ordinary comparable policy data for the exact restrictions the service must enforce.

The sandbox backend must prevent direct network access. Give its trusted proxy the run scope, the exact permitted canonical hostnames and a single-hop transport. Empty permissions deny all destinations. Keep the proxy configuration outside the workspace.

Prepare the effective destination without outbound traffic. Use the same parser and canonical form for policy and transport. Dispatch only the prepared route. Bind the network address, HTTP authority and TLS identity to it. Reject conflicting authority in the backend. Disable transport-level redirect following. Return a resolved redirect request without forwarding credentials. The proxy checks its effective host before returning it. Following it is a new operation subject to current policy. The harness owns redirect behavior and credential handling.

### Check each sandbox destination through a proxy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/proxy_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/egress.{type Reply, type Transport, create_proxy, run_request}
import dream_agent/error.{type AgentError}
import dream_agent/sandbox.{type Scope}
import dream_errors.{type Error}

pub fn proxy_request(
  scope: Scope,
  hosts: List(String),
  transport: Transport(request, route, output),
  request: request,
) -> Result(Reply(request, output), Error(AgentError)) {
  let proxy = create_proxy(scope, domains: hosts, transport:)
  run_request(proxy, request)
}
```

For a text request with a placeholder, return a `MaskedRoute` from trusted preparation. Bind the field to a configured credential name and canonical destination. Keep the resolver outside the job. Recheck the current run and credential authority inside the resolver. A different host needs its own binding even if the network policy allows it.

The callback receives the prepared destination and value separately. Inject the value only into the bound field over a verified connection. Never log it or pass it to a redirect. The adapter removes literal echoes and rejects redirect locations containing the secret. The transport must screen transformed or encoded data before returning it. Resolver and dispatch exceptions become reason-free private failures so their argument lists cannot escape.

### Bind proxy credentials to a host <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/masked_proxy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/egress.{
  type Destination, type MaskedRoute, type Reply, create_masked_transport,
  create_proxy, run_request,
}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{type SandboxFailure}
import dream_agent/sandbox.{type Scope}
import dream_errors.{type Error}

pub fn masked_proxy(
  scope: Scope,
  hosts: List(String),
  request: String,
  prepare: fn(Scope, String) ->
    Result(Destination(MaskedRoute(route)), SandboxFailure),
) -> Result(Reply(String, String), Error(AgentError)) {
  let transport = create_masked_transport(prepare)
  let proxy = create_proxy(scope, domains: hosts, transport:)
  run_request(proxy, request)
}
```

### Attach a remote workspace to a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/sandbox.{
  type RemoteTransport, type Scope, remote_sandbox, start_session,
}

pub fn connect_workspace(
  transport: RemoteTransport(policy, operation, output),
  restrictions: policy,
  scope: Scope,
  url: String,
  api_key: String,
) {
  remote_sandbox(
    transport,
    restrictions: restrictions,
    url: url,
    api_key: api_key,
  )
  |> start_session(scope: scope)
}
```

Reserve the job identity for this scope before opening the workspace. Use a distinct job for each workspace. Supply the acknowledged job ID, scope and effective restrictions from the service response. The adapter must obtain the actual values from trusted service evidence. Copying request fields into a reply would defeat these checks. The service must authorize the exact job, run, organization and restrictions when applying each operation and releasing the workspace.

Run authorized operations through `run_operation`. Each dispatch carries the actor, job, operation and a distinct `AttemptId`. Keep any action reference and revision stable across attempts as appropriate. A result from a different attempt cannot settle this operation.

On connection loss, return `RemoteDisconnected` with the reserved job and a private cause. Reconcile unknown effects with the service. On open errors the transport owns partial resource cleanup. On a mismatched acknowledgement the adapter requests release only for the original scoped job. A `RemoteSetupFailed` preserves both rejection and cleanup failure. Inspect failed teardown even if the operation appeared to succeed.

<a id="remote-agent"></a>

## Call a remote agent

Use the [A2A 1.0 JSON-RPC binding](https://a2a-protocol.org/latest/specification/) with an application-supplied HTTP transport. Set a local name, description and card URL. Select `WaitForResult`, `ReturnOnAdmission` or `StreamUpdates` explicitly. Bind the client from the same services as the rest of your tools. The model supplies the message alone. A remote agent call can have effects. It carries no promise of duplicate protection.

### Register a remote tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/a2a.{
  type Client, type ExchangeMode, type RemoteAgentTool, create_remote_tool,
  remote_agent_tool,
}
import dream_agent/tool.{type Tool}

pub fn remote_service() -> RemoteAgentTool {
  remote_agent_tool(
    name: "research",
    card_url: "https://peer.example/.well-known/agent-card.json",
    description: "Ask the research agent",
  )
}

pub fn bind_remote(
  mode: ExchangeMode,
  client: fn(services) -> Client(stream),
) -> Tool(services) {
  create_remote_tool(remote_service(), mode:, client:)
}
```

The trusted `load_card` callback checks the caller and permitted discovery URL. Verify the card, its authenticity and required capabilities under your policy. Dream Agent matches the authorized endpoint, optional tenant, JSON-RPC binding and version against the advertised interfaces and checks the streaming capability. The transport must check current authority for the exact message and destination at admission, scope credentials to that destination, protect against unapproved redirects and apply the supplied A2A version header. Never take authority from the card.

`exchange` owns the response. Validate the HTTP status and media type, call the supplied handler with a JSON `Document` or incremental `Events`, return its result and release the transport on success or failure. Use `read` to provide bytes as they arrive. An input or authentication interruption can yield while the peer is still connected. RPC faults and malformed replies stay private. Map errors to safe tool failures through `report`.

### Advance a remote exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/a2a.{
  type Client, type Observation, type Operation, run_exchange,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/tool.{type ToolCall}
import dream_errors.{type Error}
import snippets/remote_service.{remote_service}

pub fn remote_exchange(
  operation: Operation,
  call: ToolCall,
  id: RpcId,
  client: Client(stream),
) -> Result(Observation, Error(AgentError)) {
  run_exchange(operation, client, remote: remote_service(), call:, id:)
}
```

Use `Submit` after local admission. Persist each `Observation` in the trusted `save` callback before proceeding, including the exact action, revision, request correlation and remote task key. Apply current ownership and audience checks. Protect the document as removable content and retain the task key independently. Keep artifact updates in order, including append and last-chunk information. A lost response requires reconciliation.

For a working task the tool returns `AwaitingRemoteTask`. Persist the wait and any application-scheduled wake-up with the observation. When due, restore the recorded `TaskKey` and call `Poll` with a fresh RPC ID. This issues `GetTask` on the original interface. An action, revision, organization, run, endpoint, tenant, task or known context mismatch prevents acceptance. No polling cadence or resend is implicit.

On `InputRequired` or `AuthRequired`, local policy constructs a checked `QuestionRequest`. The initial tool maps this to `AwaitingAnswer`. Handle later observations through the same decision queue. Check the respondent, action and answer before calling `Respond` with a fresh attempt and RPC ID. Handle credentials outside the model. Only the trusted `result` callback projects authorized text from a direct reply or completed task. Treat all remote content as untrusted, including purported approvals. A remote completion cannot decide the local goal.

<a id="mcp-messages"></a>

## Correlate MCP messages

Start a session in the process that owns the connection. Use the registered server name for private error attribution. Share only the `Session` with authorized callers. Keep the `Transport` and outgoing subject private. Separate connections have separate request histories, even for the same server name.

### Connect a transport to a private session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_transport.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Incoming, type Outbound, type Session, type Transport, handle_packet,
  start_session, stop_session,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn open_transport(
  server: String,
) -> #(Session, Transport, Subject(Outbound)) {
  start_session(server:)
}

pub fn accept_document(
  transport: Transport,
  document: String,
) -> Result(Incoming, Error(AgentError)) {
  handle_packet(transport, document)
}

pub fn close_transport(transport: Transport) -> Nil {
  stop_session(transport)
}
```

The owner receives `Outbound` documents. Bind each wire send and any request-specific stream to its ID. Pass a complete document from that connection to `handle_packet`. A `PeerRequest` needs its own authorization before answering. A `Notification` expects no reply. A `Matched` result confirms local routing, including for a remote error. It says nothing about whether the requested operation succeeded. Method-specific schemas, transport framing, credentials and protocol negotiation remain separate.

### Start an independent client request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{type Pending, type Session, Call, start_request}
import gleam/option.{None}

pub fn start_ping(session: Session, id: RpcId) -> Pending {
  start_request(session, Call(id, "ping", None))
}
```

For each [MCP request](https://modelcontextprotocol.io/specification/2025-11-25/basic#requests), choose a fresh `TextId` or `IntegerId`. Text and integer forms differ. A session remembers used client IDs until close, releasing each reply address when the response arrives. A request ID only correlates [JSON-RPC](https://www.jsonrpc.org/specification) replies. Keep action identity and authorization separate.

The requesting process selects on `pending.replies` with its own wait policy. On completion, call `demonitor_process(pending.watch)`. If waiting ends early, retain the selector for late evidence or finish the caller process. Ending a local wait does not cancel a remote operation. Inspect `McpFailed(server, failure)` privately. The remote message and optional data can contain secrets. Apply the method's decoder and content checks before using any response.

Close the session on disconnect. Pending callers observe `ConnectionLost` through their monitors. Reconcile uncertain actions before dispatching any new work. Reconnect with a new router and keep old input on the original connection. If an adapter resumes an existing protocol session it must preserve that session's used IDs across transport changes.

<a id="mcp-discovery"></a>

## Discover the MCP protocol

On an HTTP 401, pass all WWW-Authenticate field values to `parse_challenges` in wire order. Choose the applicable challenge in the trusted transport and keep its `resource_metadata` and `scope` together. A metadata URL is untrusted input. Check destination and redirect policy before reading it. Do not log challenge values or pass them to the model.

### Read all authentication challenges on a private connection <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_challenges.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Challenge, parse_challenges}
import dream_errors.{type Error}

pub fn read_challenges(
  headers: List(String),
  server: String,
) -> Result(List(Challenge), Error(AgentError)) {
  parse_challenges(headers, server:)
}
```

Call `get_resource_locations` inside the resource reader with the selected challenge or `None`. An advertised location takes precedence, even when malformed. Reject unsafe locations in the transport. Without an advertisement, look for metadata at the resource path and then the root. Inside the server reader, use `get_issuer_locations` to construct OAuth and OpenID discovery candidates for the selected issuer. These helpers perform no requests and grant no network access. Enforce HTTPS and destination policy before every fetch.

### Locate protected resource metadata <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_resource_locations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Challenge, type Resource, get_resource_locations}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn resource_locations(
  resource: Resource,
  challenge: Option(Challenge),
) -> Result(List(String), Error(AgentError)) {
  get_resource_locations(resource, challenge, server: "catalog")
}
```

### Locate metadata for a selected issuer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_issuer_locations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Issuer, get_issuer_locations}
import dream_errors.{type Error}

pub fn issuer_locations(
  issuer: Issuer,
) -> Result(List(String), Error(AgentError)) {
  get_issuer_locations(issuer, server: "catalog")
}
```

Use `load_sign_in` when your transport returns JSON metadata. Supply the intended binding independently. The resource reader resolves the challenge through trusted services. Only a matching resource that lists the selected issuer can trigger the server reader. The reader receives the selected issuer from your binding. Discovery checks the returned issuer and token endpoint before producing a pending sign-in.

Authorize destinations and redirects in the transport, check media types and validate endpoint safety. Do not send bearer credentials to either metadata reader. Check authorization capabilities and the browser destination before redirecting. Keep transport errors free of private data.

### Discover sign-in metadata through a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_discovery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Discovery, type Pending, load_sign_in,
}
import dream_errors.{type Error}

pub fn discover_sign_in(
  binding: Binding,
  discovery: Discovery(services),
) -> Result(Pending, Error(AgentError)) {
  load_sign_in(binding, discovery)
}
```

Before opening the browser, check the protected resource and authorization server documents against the trusted connection. Validate endpoint safety and metadata syntax separately. Bind the resulting pending value to a private single-use record. Keep state secrets, codes, PKCE verifiers and tokens out of these values and all model messages.

Opening the URL does not complete sign-in. On a successful callback, verify the exact redirect and state, reject duplicate parameters and resolve the current account and connection independently. Pass the decoded issuer unchanged. A present issuer must match exactly. An omitted issuer fails when the authorization server advertised it. Use the checked binding for exchange only after atomically consuming the sign-in record. The adapter must complete PKCE and check the token response.

### Check an MCP sign-in before exchanging the code <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_binding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Callback, type Metadata, type Pending, validate_callback,
  validate_metadata,
}
import dream_errors.{type Error}

pub fn check_discovery(
  binding: Binding,
  metadata: Metadata,
) -> Result(Pending, Error(AgentError)) {
  validate_metadata(binding, metadata)
}

pub fn check_return(
  pending: Pending,
  callback: Callback,
) -> Result(Binding, Error(AgentError)) {
  validate_callback(pending, callback)
}
```

Before redirecting, validate the issuer's authorization endpoint and S256 support. The trusted adapter generates and validates a fresh verifier under RFC 7636 and an independent state secret. `CodeVerifier` labels that input and performs no validation. Store both privately with the checked sign-in and authenticated browser before opening the URL. Use that same verifier for the committed exchange.

Call `build_authorization_fields` on the pending sign-in. Add applicable scope and extension parameters without replacing or duplicating these fields. Encode once for the approved authorization endpoint. The returned fields contain private state and the S256 challenge. Keep them out of logs and model input. Never send the verifier to the browser.

### Prepare the authorization fields before the browser redirect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_authorization.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type BrowserState, type CodeVerifier, type Pending, build_authorization_fields,
}
import dream_errors.{type Error}

pub fn authorization_fields(
  pending: Pending,
  state: BrowserState,
  verifier: CodeVerifier,
) -> Result(List(#(String, String)), Error(AgentError)) {
  build_authorization_fields(pending, state:, verifier:)
}
```

For a query response, call `handle_callback` at the registered redirect with the authenticated session's pending sign-in, current connection and raw query without the leading question mark. Never log the URL. The helper decodes once, rejects duplicates and validates the issuer even for a denial. A malformed response never reaches the state store. An authenticated denial consumes state without exchanging a code.

The trusted adapter must atomically verify the browser secret against the authenticated session and exact sign-in, then consume it once. Return a private proof to the exchange operation. Complete PKCE there, store the verified tokens and return a safe receipt. Keep callback errors free of secret values. If a commit or exchange is uncertain, reconcile by sign-in reference before further action.

### Handle a browser return privately <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_return.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Pending, type SignInAdapter, handle_callback,
}
import dream_errors.{type Error}

pub fn finish_sign_in(
  pending: Pending,
  adapter: SignInAdapter(proof, receipt),
  connection: Binding,
  query: String,
) -> Result(receipt, Error(AgentError)) {
  handle_callback(pending, adapter, current: connection, query:)
}
```

For a public client, recover the original binding and validated PKCE verifier together from authenticated storage. Release `StoredVerifier` only after consumption commits. In the exchange callback, call `build_token_request` with that proof, the independently checked live binding and the decoded code. It rejects a changed binding before constructing a form.

The trusted transport must recheck the destination and POST the returned body unchanged as `application/x-www-form-urlencoded` to the bound HTTPS token endpoint. Never forward this body to another origin. Keep the proof, body and token response out of logs, events and model input. This helper leaves verifier generation and validation, sending, response verification and sealed storage with the adapter.

### Prepare a private authorization code exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_token_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type AuthorizationCode, type Binding, type StoredVerifier, type TokenRequest,
  build_token_request,
}
import dream_errors.{type Error}

pub fn prepare_exchange(
  current: Binding,
  proof: StoredVerifier,
  code: AuthorizationCode,
) -> Result(TokenRequest, Error(AgentError)) {
  build_token_request(proof, current:, code:)
}
```

After checking the token endpoint, HTTP success status and JSON media type, decode the private body with `parse_token_response`. A body containing an OAuth error or duplicate member cannot produce a grant. This helper reads standard fields, preserves omitted values and leaves extension handling with the adapter. Keep the body and result inside the trusted exchange callback.

Before sealing anything, verify the token type and binding, resolve actual scopes using the original request when appropriate, and validate the reported lifetime under the provider contract. An absent lifetime gives no expiry guarantee. Store only under the authenticated organization, account, client, issuer, resource and granted scopes. Return a safe receipt after storage commits.

### Decode a private token endpoint success <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_token_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type TokenResponse, parse_token_response}
import dream_errors.{type Error}

pub fn decode_grant(
  body: String,
  server: String,
) -> Result(TokenResponse, Error(AgentError)) {
  parse_token_response(body, server:)
}
```

Resolve the actual grant independently before calling `validate_credential_binding`. Use the authenticated exchange binding and a proposed credential with the verified scopes. If the server reports a scope, compare the full case-sensitive set. A changed grant needs a storage binding that reflects the actual authority and passes application policy. If scope is omitted, resolve it from the original request or other authoritative evidence before calling. Never assume the server granted an unknown scope.

This consistency check cannot authenticate a token, determine its lifetime, verify a newly assigned credential identifier or authorize storage. The trusted adapter must perform those checks separately.

### Check a grant before sealing the credential <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_grant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type CredentialBinding, type TokenResponse,
  validate_credential_binding,
}
import dream_errors.{type Error}

pub fn check_grant(
  grant: CredentialBinding,
  current: Binding,
  response: TokenResponse,
) -> Result(Nil, Error(AgentError)) {
  validate_credential_binding(grant, current:, response:)
}
```

Inside the state consumer, load the original binding, browser session reference and secret from authenticated storage under lock. Pass these to `validate_browser_state` with the current binding, independently authenticated session and decoded state from the callback. Never take the expected secret or browser identity from the redirect. The application generates and protects its unpredictable state secret. Keep the entire `StoredState` private.

The helper compares the exact state bytes using OTP for equal-size inputs. It cannot commit consumption. Recheck live authority and consume in the same transaction before returning proof to the code exchange.

### Verify a return against the original browser session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/browser_state.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type BrowserSessionId, type BrowserState, type StoredState,
  validate_browser_state,
}
import dream_errors.{type Error}

pub fn check_browser(
  stored: StoredState,
  current: Binding,
  session: BrowserSessionId,
  returned: BrowserState,
) -> Result(Nil, Error(AgentError)) {
  validate_browser_state(stored, current:, session:, returned:)
}
```

Migration 59 provides `agent_mcp_sign_ins` for the state consumer. Grant the trusted credential role select and insert. Restrict updates to the `consumed_in` column. Register the sign-in ID with its authenticated organization, account, browser session, immutable binding reference and sealed payload reference before redirect. These identifiers carry no authority. Keep secrets in application-controlled storage.

In the callback transaction call `agent_use_mcp_principal`, lock the matching record, verify its sealed payload, browser secret, live binding and current policy, then call `agent_consume_mcp_state` with a transaction-bound check. Return the proof to the exchange step only after commit. On an uncertain commit, read the receipt by sign-in ID in a new scoped transaction. A receipt records consumption without proving that exchange took place.

When competing workers receive the same redirect, only the worker whose consumption committed can enter the exchange callback. The other consumer returns an error. The storage suite exercises this path with separate Erlang VMs, contending PostgreSQL transactions and a synthetic token endpoint.

Install migration 58 for credential storage. Give a dedicated trusted adapter select, insert and delete on `agent_mcp_credentials` under a role subject to row security. Authenticate the account and authorize the connection before calling `agent_use_mcp_principal` with its organization and account inside each transaction. Keep this role and its SQL separate from the runtime and model tools.

After validating the OAuth callback and token response, bind the grant to its verified issuer, intended resource, client ID, organization, account and granted scopes. Use `agent_mcp_scopes` for the case-sensitive scope set. Seal the token bundle with your application's authenticated encryption before insertion. Authenticate the entire binding and credential UUID as associated data and keep keys outside the database. Supply only sealed bytes to SQL. Keep secrets out of model input, events and logs.

Call `agent_load_mcp_credential` with the full binding and chosen grant UUID. A missing result grants no access. Verify the sealed bundle against the same binding before use. The migration provides storage only. The adapter still owns encryption, sign-in validation and token lifecycle management.

Call `start_discovery` before other methods on a connection that may need legacy initialization. Provide a fresh ID, preferred modern version, client name, client version and authorized capabilities in `Discovery`. Keep each HTTP session bound to the same authorized endpoint and each stdio session bound to its own child. The HTTP sender must mirror the version and method in the headers.

### Probe a connection before using its tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_discovery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Discovery, type Pending, type Protocol, type Session, load_protocol,
  start_discovery,
}
import dream_errors.{type Error}

pub fn probe_server(session: Session, probe: Discovery) -> Pending {
  start_discovery(session, probe)
}

pub fn read_protocol(session: Session) -> Result(Protocol, Error(AgentError)) {
  load_protocol(session)
}
```

Select on the pending reply and release its monitor as for any request. Inspect the raw result or failure privately. Call `load_protocol` after either outcome. Only the matching discovery exchange can select the protocol. Ordinary calls and the same ID on another connection leave the selection alone.

- `Modern` carries the selected version and the complete advertised list. Validate the capabilities you intend to use. Treat instructions as untrusted server input.
- `VersionRequired` preserves the server's offer for an explicit choice. `ModernRejected` and `InvalidOffer` indicate a modern server. Inspect the failure before further requests.
- `LegacyHandshake` signals that the caller should initialize the older protocol before using tools. Discovery sends no handshake itself.
- `InvalidDiscovery` reports schema errors. `Inconclusive` covers an unusable result or failed exchange. Inspect the original reply before deciding what to do. A closed session returns a connection error.

On [stdio](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio), use the normal shared wire. A matching pre-initialization error such as method not found or invalid parameters can indicate a legacy server. Recognized modern errors retain their own meaning. For [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http), use `run_post` so discovery can inspect the HTTP 400 body. An empty rejection differs from an interrupted read. A challenge, an unrelated status or an ID mismatch cannot select the legacy path.

An active or settled selection returns `DiscoveryConflict` on a competing probe. A new connection begins at `Undiscovered`. The caller owns waiting, connection replacement and any further dispatch.

### Use the negotiated client for tool requests <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/modern_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{
  type Pending, type Session, type ToolCall, type ToolRevision,
  load_tool_revision, start_tool_call, start_tool_list,
}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/json.{type Json}

pub fn discover_tools(
  revision: ToolRevision,
  id: RpcId,
  parameters: Dict(String, Json),
) -> Pending {
  start_tool_list(revision, id, parameters)
}

pub fn invoke_tool(
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Pending, Error(AgentError)) {
  start_tool_call(revision, tool)
}

pub fn read_revision(
  session: Session,
) -> Result(ToolRevision, Error(AgentError)) {
  load_tool_revision(session)
}
```

On a negotiated modern session, capture `load_tool_revision` before resolving the current authorized declarations. A `notifications/tools/list_changed` message invalidates earlier revisions. If a successful list reply arrives after invalidation, the router returns a typed `ToolListChanged` conflict on both HTTP and the shared connection. It preserves remote errors and the results of calls already sent. A list already delivered to the application still needs a current revision at dispatch. Use `start_tool_list` and `start_tool_call`. The router supplies discovery metadata for each request, replacing a supplied `_meta` on the list request. The HTTP adapter mirrors the negotiated version in its header.

Obtain the effective schema for the selected server and current audience. Supply it in `ToolCall` together with an authorization function bound to that server, actor and tool definition. The client validates the exact arguments and checks the resulting typed value before queuing a call. Peer annotations are untrusted. Keep raw failures and tool output private until reviewed. This request layer does not cache lists.

### Initialize an older peer and return a reviewed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_legacy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Discovery, type Elicitation, type LegacyAnswer, type Outbound,
  type Pending, type Session, is_request, save_legacy_answer,
  start_initialization,
}
import dream_errors.{type Error}

pub fn initialize_peer(session: Session, client: Discovery) -> Pending {
  start_initialization(session, client)
}

pub fn answer_peer(
  request: Elicitation,
  answer: LegacyAnswer,
) -> Result(Nil, Error(AgentError)) {
  save_legacy_answer(request, answer)
}

pub fn expects_reply(message: Outbound) -> Bool {
  is_request(message)
}
```

Only after `LegacyHandshake`, use a fresh request ID, an explicitly supported legacy version and the client's permitted capabilities. Inspect `load_protocol` after the exchange. A valid response for the requested version queues `notifications/initialized` on the same connection. A differing version yields `VersionRequired`. Inspect `InvalidInitialization` for malformed replies. Wait for the transport to write the notification before sending operations.

The stdio writer sends one-way documents in order. For HTTP, route the initialized notification and replies to peer requests as one-way POSTs using the document from `outbound_to_wire`. Check `is_request` before dispatch. Only client requests use `run_post`. The adapter owns the negotiated version header, the server's session token and connection closure. Never pass a token or request handle between connections.

Treat `ElicitationRequested` as untrusted input. Check the negotiated mode and schema, authenticate the peer and submit the request to the authorized decision queue. Keep the opaque handle private and correlate it with that decision. Validate the reviewed response before calling `save_legacy_answer`. Use `Accept(Some(fields))` for form data, `Accept(None)` for URL acknowledgement, `Decline` for refusal or `Cancel` for dismissal. Never request credentials in a form. Success means the response was queued. It does not confirm delivery.

### Authorize a legacy callback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/peer_callbacks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type RootRequest, type Sampling, type SamplingRequest, type SamplingResult,
  run_roots, run_sampling,
}
import dream_agent/sandbox.{type Request, type Session}
import dream_errors.{type Error}

pub fn share_paths(
  request: RootRequest,
  sandbox: Session(operation, List(String)),
  selection: Request(operation),
) -> Result(Nil, Error(AgentError)) {
  run_roots(request, sandbox, selection)
}

pub fn sample_model(
  request: SamplingRequest,
  policy: Sampling(turn, budget),
) -> Result(SamplingResult(budget), Error(AgentError)) {
  run_sampling(request, policy)
}
```

Advertise only callbacks the harness supports on this connection. Keep the request handle private. A duplicate callback cannot admit another operation. A callback ID belongs to the server and may match a client request ID.

For `RootsRequested`, supply the selected workspace and an operation bound to the caller's run and actor. The sandbox must authorize the operation and return only the selected, canonical file URIs. Peer parameters never choose paths. Verify and encode the paths in the backend. The router rejects a non-file root before sending a response.

For `SamplingRequested`, validate the full untrusted request, negotiated capabilities and requested output constraints in `authorize`. Check the acting principal and exact model request under the same permission policy as a direct run. Obtain any required review before returning an attempt. Bind the provider admission to the run and organization budgets. Keep the event subject private. Only a recorded receipt reaches `release`. Check that receipt for the destination and return an approved MCP response. Preserve settlement evidence even if release fails. Handle refusals and transport failures privately, sending only approved protocol errors. Never expose the raw request, provider events or private cause in a public update.

<a id="mcp-stdio"></a>

## Connect sandboxed MCP stdio

Pass the selected sandbox to `stdio_server` with an executable and a separate list of arguments. Call `start_stdio` from the process that owns the child lifetime. Use the resulting client session for ordinary requests. Keep the shutdown handle and private event subject with the transport owner.

### Run a stdio server in the selected sandbox <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_stdio.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/mcp.{
  type Session, type Stdio, type StdioEvent, type StdioOperation, start_stdio,
  stdio_server, stop_stdio,
}
import dream_agent/sandbox.{type Sandbox}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn open_files(
  backend: Sandbox(settings, resource, StdioOperation, Nil),
  run: RunId,
  actor: Actor,
  events: Subject(StdioEvent),
) -> Result(#(Session, Stdio), Error(AgentError)) {
  stdio_server(
    name: "files",
    command: "mcp-files",
    arguments: ["/workspace"],
    inside: backend,
  )
  |> start_stdio(run: run, by: actor, events: events)
}

pub fn close_files(handle: Stdio) -> Result(Nil, Error(AgentError)) {
  stop_stdio(handle)
}
```

The supplied sandbox must implement `StdioOperation`. The backend authorizes `Launch` and each `WriteLine` under the run and actor. During launch, start the executable inside the sandbox and attach the child to the session resource. The launch worker exits after the callback. Keep the command and arguments separate. Do not invoke a shell to combine them.

Send bytes to the launch subject as `Stdout` from an ordered producer. Report end of output with `ChildClosed`, or a backend error with `ChildFailed`. Keep stderr separate. The [stdio reader](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio) delivers complete lines to the connection. Malformed or unmatched lines produce a private error. A later line can still answer a pending request. Authorize any peer request separately under the negotiated protocol.

The backend must close stdin, release the child and confirm teardown in its cleanup callback. Apply backend-specific shutdown policy there. A blocked write can be interrupted during teardown. Reconcile external effects independently. Inspect `StdioFailed`, `SandboxLost` and `StdioStopped` privately. A launch error can coincide with a separate cleanup failure. A lost sandbox needs backend reconciliation. Starting a replacement process is a separate caller action.

<a id="mcp-http"></a>

## Receive MCP HTTP replies

Give the transport owner a separate adapter for each [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) exchange. The authenticated sender issues one POST with the supplied request document, Content-Type and Accept. The sender owns the endpoint, credentials, version and method headers. Keep these consistent with the document. Negotiation, legacy server requests and method-specific validation need their own handling.

For a protected POST, bind `CredentialTransport` to the exact connection and intended grant. Authenticate the account, check live access and load the sealed credential for every claimed request. Verify its authenticated binding before returning a private handle. Dream Agent compares the complete binding, including the effective scope set, before passing that handle to the sender. A different connection cannot claim this request even under the same name.

The sender attaches the credential only at the verified resource. Enforce destination policy on redirects. Never include tokens in the request document, stream state, events, errors or logs. The transport owns cleanup.

### Send a request with a bound credential <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credential_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type CredentialTransport, type Outbound, run_authorized_post,
}
import dream_errors.{type Error}

pub fn post_with_grant(
  outbound: Outbound,
  transport: CredentialTransport(handle, stream),
) -> Result(Nil, Error(AgentError)) {
  run_authorized_post(outbound, transport)
}
```

### Send an outgoing request through its own HTTP exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{
  type HttpTransport, type Outbound, outbound_to_wire, run_post,
}
import dream_errors.{type Error}

pub fn send_request(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Nil, Error(AgentError)) {
  run_post(outbound, transport)
}

pub fn read_document(outbound: Outbound) -> #(RpcId, String) {
  outbound_to_wire(outbound)
}
```

Pass an opaque outgoing message from the connection to `run_post`. Use `outbound_to_wire` to inspect its ID and document in a custom transport. Choose one send path for each request. The router refuses competing POST claims and generic replies after a claim. A custom adapter controls its own writes.

The `HttpTransport` callbacks run in the calling process. Have `send_post` return the status, Content-Type and initial cursor. Read body bytes with `next_chunk`. Return `None` only at end of body. The adapter must release its HTTP resources on return, failure and worker loss. Apply your own wait policy and supervise the exchange. Closing a stream can signal cancellation to the server. Reconcile any uncertain external effects separately.

The reader accepts one JSON document or reads server-sent events until the first final response. Use `observe` to handle private `PostNotice` and `Primed` events. Preserve request attribution and check notification payloads before using them. A reply must match this POST, even when another caller is waiting for the returned ID. JSON error responses can carry a non-success HTTP status. Keep `RejectedPost` details private.

The original caller selects the result through `Pending.replies`. A failed exchange resolves just that request with its typed cause. The transport process also receives the failure from `run_post`. Do not infer whether a tool ran from a disconnect or a malformed message. Closing the entire session still ends all outstanding waits.

<a id="definition-history"></a>

## Preserve workflow versions

Install migration 31 before writing managed version history. Give the trusted pause writer read access to `agent_definitions`, insert access to `agent_definition_pins` and the run privileges required for the row lock. Keep catalog registration and transition writes with authorized services. Set the organization in the transaction. The database also enforces scope on the table owner.

Register the exact agent reference and definition version in `agent_definitions` before pausing a versioned workflow. The descriptor points into a trusted immutable catalog of step keys, schemas, codecs, routing and dependency versions. Keep executable code outside the journal. When a registered run enters a wait, the same transaction pins its exact run version. An unregistered run retains its stored identity without a catalog pin. For an older pause, verify the original descriptor before inserting the pin explicitly. If the material is unavailable, keep the run paused. Never substitute the active definition.

Record each validation with its actor, delegation path, authority evidence, mapping and validation reference. Leave the resulting run version absent for a proposal or failed check. To record an applied change, the authorized writer must check current ownership, permissions and the expected pause, then update the waiting run with a fresh version and save the validated transition in the same transaction. Link the original finished steps through `agent_definition_receipts` and the exact decision entries and dispositions through `agent_definition_reviews` before committing. A rollback discards the new pin, transition and links together.

With migration 98, the trusted writer first locks the current pause with `agent_lock_worker`. In that transaction, check current authority, validate the mapping against the pinned and target definitions, inventory every completed effect and recheck affected approvals. Supply the validated transition with the current transaction ID, the full receipt mapping and the review dispositions to `agent_apply_workflow_migration`. The function verifies ownership and the expected pause, writes the new pin and history together and leaves the run waiting. It cannot determine whether the harness omitted a receipt or an approval. Never pass client records directly. If a resume wins the lock, reload the run and reassess the change.

Read the original definition through the source pin, even after a deployment. Resolve mapping and content references under current permissions. An unavailable body does not justify repeating an effect. History grants no approval. The schema records the writer's decision and leaves mapping validation, approval checks and execution to the workflow driver.

<a id="workflow-steps"></a>

## Journal workflow steps

Build a `Workflow` from an authorized parent, registry, journal loader, runner and scheduler. The harness selects the workflow and admits work under the current tree claim, limits, permissions and budget. Keep code between steps deterministic. Include the iteration in the key when repeating a step.

Pass a workflow to `create_binding` and register it with `add_agent` and its versioned text codecs. Select the active pin at submission. For recovery keep the original definition available via `add_historical_agent`. Use `run_workflow` with the authorized running parent and the same local function used for registration. The registry compares the local function and codecs before decoding the stored input. A new VM rebuilds these from trusted code. Persist only the pin and authorized input.

The harness provides current ownership and inherited controls through the parent. Check them again at every child admission and journal commit. Use journaled steps for effects because recovery re-enters the workflow function. A model agent continues through its existing turn driver.

### Run a workflow under its registered version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_workflow.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type AgentBinding, create_binding}
import dream_agent/config.{type Definition, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_workflow, workflow}
import dream_errors.{type Error}

pub fn run_report(
  flow: Workflow(services),
  input: StoredInput,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> Result(String, Error(AgentError)) {
  run_workflow(flow, input:, agent: binding, definition:, run: report)
}

pub fn register_report(
  reference: AgentRef,
) -> AgentBinding(services, String, String) {
  workflow(name: "report", run: report)
  |> create_binding(reference:)
}

fn report(_flow: Workflow(services), topic: String) {
  Ok("Report for " <> topic)
}
```

### Reuse a named workflow result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_review.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_agent_step}
import dream_errors.{type Error}

pub fn run_review(
  flow: Workflow(services),
  reviewer: AgentBinding(services, input, output),
  definition: Definition(input, output),
  draft: input,
) -> Result(output, Error(AgentError)) {
  run_agent_step(
    flow,
    key: "review",
    agent: reviewer,
    definition:,
    input: draft,
  )
}
```

The child needs an `AgentBinding` and its exact registered `Definition`. The library checks the input and output codecs against that registration before encoding. Resolve the parent from the committed run with its original pin. When `load` receives a plan, open it once or return the original stored plan. Verify the whole scope and current audience before returning any bodies. Include the exact `WorkflowInvocation` binding in authorized replay. Withhold inaccessible data. An absent payload, revoked access or unknown definition must never turn a completed position into new work.

### Journal parallel results independently <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_parallel_steps}
import dream_errors.{type Error}

pub fn run_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(List(output), Error(AgentError)) {
  run_parallel_steps(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
```

Supply a scheduler that calls the provided worker for each item and joins its completions. It selects when to start each job under application scheduling and admission policy. A child failure is a typed `Report`. Save it like a success. Each worker commits its own result before returning. A runner or storage error outside a report carries no proof of completion. Reconcile the journal before acting again. The step reads back the committed outcomes under current authority, in input order. A finished position never goes back to the runner.

Use `run_parallel_reports` when the harness needs every child outcome. Pass the same key, definition and ordered inputs to recover an existing group. The outer result covers the entire authorized read, including decoding. Each inner result belongs to its child. Keep these reports private. The harness decides how to combine successes and failures. This helper joins scheduled work and does not cancel siblings on a failure.

Inspect an all-required group without dispatch. A failure takes precedence
over pending work. Keep errors private. Stop new admission and request
cancellation only for the listed active children under current authority.
Recheck the parent, child and ownership generation at the write. This
snapshot neither cancels work nor reverses committed effects.

### Check required branches before scheduling <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/required_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type RequiredGroup, type Workflow, load_required_group,
}
import dream_errors.{type Error}

pub fn required_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  load_required_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
```

### Stop siblings after a required failure <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stop_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, stop_failed_group,
}
import dream_errors.{type Error}

pub fn stop_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  stop_failed_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
    stop:,
  )
}
```

Use `stop_failed_group` on recovery or after a required failure. It reloads the pinned plan and checks every result before asking the harness to close admission. A failed group with no active siblings still needs a fence against unstarted work. Pending and successful groups never call the writer.

The trusted writer must lock the current parent and tree, verify the generation, authority, exact plan and recorded failures, and reconcile the active children before committing. Reject a changed snapshot. Stop admission and record cancellation requests together. Deduplicate by the durable group and child identities on replay. Use the same admission fence when saving the original failure. The returned status describes the earlier observation. It cannot prove that an external effect was undone. Keep the plan and failures private.

After migration 62, call `agent_stop_required_group` in the same transaction that records the failed child slot. Lock the tree before reading. Check current access, decode the pinned plan and all private results, then supply the exact failed child IDs and an `agent_sibling_stop` for every active sibling. Use fresh cancellation authority for each. Cancel active descendants first in this transaction. If a terminal child lacks its slot receipt, reconcile it before closing the group. Pass an empty array when no active sibling remains.

The database checks recorded identities and versions. Only the trusted adapter can interpret private outcomes. Any failed control or journal write rolls back the whole transaction. A finished group prevents further admissions. After a lost acknowledgement, read its result and cancellation history under current authority before issuing another command. A cancellation cannot reverse work at a destination.

### Drive a required group through the scheduler <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, run_required_group,
}
import dream_errors.{type Error}

pub fn drive_research(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_required_group(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
    stop:,
  )
}
```

Call `run_required_group` for repeated invocations of the same pinned agent when every result is required. It verifies all recorded results before scheduling. A known failure goes straight to the stop writer. Only unfinished positions reach the scheduler. After the join, the reader checks fresh access, prior receipts and child identities before reporting ordered outputs or requesting a stop. A still incomplete journal yields `RequiredPending`.

### Send one input to different registered agents <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type Workflow, run_required_agents,
}
import dream_errors.{type Error}

pub fn drive_agents(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_required_agents(flow, key: "checks", agents:, input: draft, stop:)
}
```

Use `run_required_agents` for different agents that share input and output types. Register every binding and its codecs first. The plan uses the parent workflow pin as its group identity. Each `Assigned` position holds the exact agent and version. Compare the entire ordered plan under lock before admitting any child. Use the position's pin for child admission and the position index for its journal key. A reordered plan conflicts with the original. The scheduler controls parallelism. Use the same stop writer and failure fencing as for a repeated agent.

The scheduler may have handed out work before another child failed. Check the group under the tree lock in each admission and continuation. Fence the group in the same transaction that saves a failure. The stop writer reconciles this fence and must recognize an existing committed stop. A scheduler or store error leaves progress uncertain. Recover from the journal under current authority.

### Recover every branch outcome <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/research_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type BranchReport, type Workflow, run_parallel_reports,
}
import dream_errors.{type Error}

pub fn research_reports(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  run_parallel_reports(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
```

Recover one review using a distinct key for each round. The journal must bind `Reviewing(writer)` to the authorized preceding run, session, pin and exact draft before admitting the reviewer. Restore the same deterministic acceptance function from the workflow version on replay. For `DraftAccepted`, continue with the draft. For `ReturnFeedback(key)`, check round policy and reauthorize delivery before passing the verdict to the original writer. Use the returned session and source together for idempotent admission. The helper neither sends a message nor schedules another round. Keep verdicts and drafts private.

Install migration 54 for durable review feedback. Give the trusted writer select and insert access to `agent_review_feedback` and the session input journal. Map the `workflow_review` source to a stable harness-owned source UUID. The input item is the reviewer run UUID. Recover the verdict through the reviewer's journal slot under current access.

For a rejected round, lock current authority and verify the pinned plan, original draft, reviewer input, verdict, round policy and source mapping. Create an `agent_review_grant` for that exact target in the same transaction. Call `agent_accept_review_feedback` with current parent version and ownership. A replay needs fresh permission and returns the original position without inserting another input. Commit before acknowledging. The driver checks eligibility, current content access, budgets and ownership separately before running the next draft. A stored receipt alone authorizes no work.

Install migration 55 for writer revisions. Grant the trusted writer select and insert on `agent_writer_revisions`. Commit the next writer plan before launching. Recheck the current audience, exact feedback, accessible content, pinned stage, session eligibility and round policy under lock. Bind an `agent_revision_grant` to the full target in that transaction. Call `agent_start_writer_revision` with the current claim and parent version. The transaction records processing, starts a new child in the original session and links its journal slot. After an uncertain commit, reload the original identifiers and reconcile under fresh authority. Recover the existing child before dispatch.

### Recover a review in the original writer session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_round.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewRound, type Workflow, type Writer, run_review_step,
}
import dream_errors.{type Error}

pub fn review_round(
  flow: Workflow(services),
  reviewer: AgentBinding(services, draft, verdict),
  definition: Definition(draft, verdict),
  writer: Writer,
  draft: draft,
  accepted: fn(verdict) -> Bool,
) -> Result(ReviewRound(draft, verdict), Error(AgentError)) {
  run_review_step(
    flow,
    key: "review/round-1",
    reviewer: reviewer,
    definition: definition,
    writer: writer,
    draft: draft,
    accepted: accepted,
  )
}
```

Call `save_review_feedback` only with a round recovered under current access. An accepted draft returns `Ok(None)`. For a rejection the trusted callback receives the full round, verifies it against durable evidence and applies the round policy before admitting the verdict. Return a `FeedbackReceipt` from the committed input and the verified writer and step. Its position belongs to the writer session. A missing or mismatched receipt leaves delivery uncertain. Reconcile under the original key before advancing the workflow.

### Admit feedback for a rejected review <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type FeedbackReceipt, type ReviewRound, save_review_feedback,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn review_delivery(
  round: ReviewRound(draft, verdict),
  commit: fn(ReviewRound(draft, verdict)) ->
    Result(FeedbackReceipt, Error(AgentError)),
) -> Result(Option(FeedbackReceipt), Error(AgentError)) {
  save_review_feedback(round, commit)
}
```

Load the complete, ordered review history under current permissions in one consistent snapshot. Verify the pinned stage, draft, verdict and writer input for each round. Pass the first `ReviewRecord` and all subsequent records to `get_review_progress`. An `AcceptedDraft` carries the reviewed value. For `FeedbackPending`, reconcile the original key and check policy before delivery. For `AwaitingRevision`, locate the writer step for the admitted input. Admission alone cannot prove that the writer ran. This pure check cannot detect omitted entries or authorize a write.

### Recover progress without repeating a review <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewProgress, type ReviewRecord, get_review_progress,
}
import dream_errors.{type Error}

pub fn review_history(
  first: ReviewRecord(draft, verdict),
  later: List(ReviewRecord(draft, verdict)),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  get_review_progress(first, later)
}
```

Use `run_revision_step` for a writer that accepts the reviewer's verdict type. Verify the whole history first and apply the harness's round policy. Supply the rejected round and its committed receipt as a `ReviewRecord`. Handle `Revising(receipt)` through migration 55 in the trusted runner. Resolve the exact input and authority under lock before dispatch. Resume the recorded child on interruption. Pass the returned writer and draft to the next review only when policy allows it.

### Recover a writer revision from committed feedback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/revision_step.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewRecord, type Revision, type Workflow, run_revision_step,
}
import dream_errors.{type Error}

pub fn revision_step(
  flow: Workflow(services),
  writer: AgentBinding(services, verdict, draft),
  definition: Definition(verdict, draft),
  review: ReviewRecord(draft, verdict),
) -> Result(Revision(draft), Error(AgentError)) {
  run_revision_step(flow, key: "writer/round-2", writer:, definition:, review:)
}
```

### Derive separate group and child journal keys <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_keys.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/workflow.{
  type Invocation, type Plan, invocation_to_key, plan_to_key,
}

pub fn journal_keys(plan: Plan, call: Invocation) -> #(String, String) {
  #(plan_to_key(plan), invocation_to_key(call))
}
```

Install migration 30 for managed workflows. Use the exact strings from the key helpers under the scoped run and definition version. Persist the full plan as protected content in a parent `workflow_step` with `agent_start_step`. Commit that record before admitting children, even for an empty group. Preserve the relative order of issued positions and distinguish equal inputs.

For `Begin`, validate the selected slot and registration against that committed plan. Call `agent_start_workflow_child` with its group and position keys, authenticated parent version and current ownership. This creates the child, its private journal, the parent spawn record and the link to the position in one transaction. Finish the spawn record separately after commit. On a competing claim, read the existing admission before making any further decision. For `Continue`, recover only the linked child. The runner must recheck permission at each effect.

Use `agent_finish_workflow_child` with the checked terminal child version and result sequence. It references the child's own committed result. Keep typed failures and results in the protected store. Rebuild each position from `agent_workflow_children` and the scoped journal. Supply `Recorded(child, Removed)` if content has gone. Finish the parent group through the ordinary journal writer once all positions have a recorded outcome. Commit audit, charges and required triggers with the corresponding transitions.

<a id="workflow-observations"></a>

## Recover workflow observations

Make a `StepJournal` with the current parent, an authorized loader and a transactional start operation. Use `run_step` for waits, questions, clock readings and random bytes. Constructing a step performs no work. `StepPaused` carries the original timer deadline or decision ID. Continue the workflow with the value in `StepDone` only after the transition commits.

### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/question.{type Answer, type Question}
import dream_agent/workflow.{
  type Step, type StepJournal, type StepResult, ask_step, current_time_step,
  random_step, run_step, wait_step,
}
import dream_errors.{type Error}
import gleam/time/duration.{type Duration}
import gleam/time/timestamp.{type Timestamp}

pub fn follow_up(delay: Duration) -> Step(Nil) {
  wait_step(key: "follow-up", for: delay)
}

pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
  ask_step(key: "owner", question:, answered_by: reviewer)
}

pub fn observed_at(
  journal: StepJournal,
) -> Result(StepResult(Timestamp), Error(AgentError)) {
  current_time_step(key: "observed") |> run_step(journal)
}

pub fn sample(
  journal: StepJournal,
) -> Result(StepResult(BitArray), Error(AgentError)) {
  random_step(key: "sample") |> run_step(journal)
}
```

Scope every load to the parent organization, run and definition version. Keep the request in protected storage. Use the developer key with `WorkflowInvocation` for authorization. Use the encoded key below for storage. Named child plans share this namespace, so changing an operation into a child at the same key is a conflict.

### Keep the original workflow position <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_position.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/workflow.{type StepPlan, operation_to_key}

pub fn journal_position(plan: StepPlan) -> String {
  operation_to_key(plan)
}
```

On each load, return a `StepSnapshot` with the original plan and current access. Return `None` only for a genuinely absent step. Return `Some(Removed)` when a required body has gone. Never rebuild the saved plan from unchecked caller data. Resolve the original registered question schema before validating the answer. An answer supplies data and grants no authority.

Install migration 34 and grant workflow writers SELECT on `agent_workflow_observations`. The start adapter also needs INSERT and access to the related timer, decision, action and journal tables. Under the tree lock, recheck the parent version, authority, budget and absence of the key. If another owner already committed, read its record. A failed start can have an uncertain outcome. Reconcile it through the journal before considering more work.

- For `ReadTime` and `ReadRandom`, sample in the admission transaction. Persist the exact timestamp or bytes under a removable reference. Supply it as `sample_ref` in `agent_observation`. If interrupted after admission, use the original sample to finish the step.
- For `Delay`, insert the run's `wake_run` timer and bind it in the same transaction. Restore its recorded deadline on takeover. Resolve the timer, journal and durable wake-up together when it fires.
- For `QuestionFor`, call `agent_open_decision` for a question with the same request reference. Use the updated run version to bind its ID in the same transaction. Return `QuestionOpen` until the answer has been consumed. Resolve `QuestionAnswered` only from that linked decision.
- For `InvokeTool`, bind the current tool reference, action and revision. Verify the complete protected request, precondition, approval and current authority. Commit the admission before dispatch. The destination enforces business preconditions and duplicate handling.

Call `agent_start_workflow_observation` with the current tree owner and generation, run version, encoded key, request reference and typed observation. Complete the journal in a later transaction through `agent_finish_step`. The library checks the plan and access again on readback.

### Check a workflow effect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/message.{type ToolResult}
import dream_agent/replay.{type Replay}
import dream_agent/workflow.{type StepJournal, type ToolAction, run_tool_step}
import dream_errors.{type Error}

pub fn check_write(
  action: ToolAction,
  journal: StepJournal,
) -> Result(Replay(ToolResult), Error(AgentError)) {
  run_tool_step(action, journal, key: "write")
}
```

Inspect the returned `Replay`. Reuse a recorded result or an independently verified receipt for that exact revision. A status check, inconclusive lookup, missing body or evidence mismatch does not authorize another dispatch. Preserve the tool outcome separately from the goal assessment.

<a id="typed-stages"></a>

## Compose stages

Use `config.add_stage` to attach each child binding and definition to an ordinary agent. The first child accepts the parent input or the typed result of the parent's model. Each later child accepts the preceding output. Set the parent model, input description and output reader before appending children. The final child determines the parent's output type. The parent does not need a model to run a sequence.

### Compose typed stages on an agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_stages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, add_stage}

pub fn typed_stages(
  count: AgentBinding(services, String, Int),
  measure: Definition(String, Int),
  describe: AgentBinding(services, Int, String),
  report: Definition(Int, String),
) -> Agent(services, String, String) {
  agent(name: "summary")
  |> add_stage(count, definition: measure)
  |> add_stage(describe, definition: report)
}
```

For a local harness, use `create_state`, `get_plan`, `create_reply` and `apply_reply`. On `NeedStage`, select the child by its opaque reference and the definition version in `StageWork`. The operation name is descriptive. Send the request's JSON through the child's registered input codec and return a `StageResult` with that version, positional key and encoded output. A standalone operation created with `create_stage_state` has no child identity. The harness owns local authorization and persistence.

### Read the bound child reference <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stage_reference.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/turn.{type State, get_stage_agent}
import gleam/option.{type Option}

pub fn stage_reference(state: State(services, output)) -> Option(AgentRef) {
  get_stage_agent(state)
}
```

At a stage-only parent, input checks inspect the first encoded input. Output checks inspect the final encoded body before decoding and returning it. A parent with a model also checks its formatted prompt and model reply. Each child enforces its own rules. Keep these values private.

For managed execution, register the parent and all child bindings and codecs in the same registry. Change the parent version when stage order, child pins or conversions change. Use `restore_state` with the trusted stored input and the parent run UUID rendered by `dream_uuid.to_string` as the execution reference. On each `NeedStage` supply the current `Workflow` and use `run_stage`. It returns the next state after reading the authorized child result. Inspect that state for more work or the final typed value.

### Advance one registered child stage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_agent/workflow.{type Workflow, run_stage}
import dream_errors.{type Error}

pub fn advance_stage(
  state: State(services, output),
  flow: Workflow(services),
) -> Result(State(services, output), Error(AgentError)) {
  run_stage(state, flow)
}
```

Use the workflow journal above with `Stage` positions. Supply `Authorized(StageInvocation(...))` only after checking current permission for the registered parent and positional key. The first stage uses key `1`. Its serialized group and slot keys are `[["1"]]` and `[["1"],null]`. Named steps such as `1` keep their earlier keys and `WorkflowInvocation` grants.

Commit the selected plan before admitting its child. Maintain the parent's tree claim, current budget and separate child journal. After takeover restore the parent from its pinned input. Read each finished result again under current authority and continue the original unfinished child. Stop on a missing body, incompatible registration, changed input or refused access. If a driver loses an acknowledgement, reconcile from the protected store before issuing further work. A local reply alone provides no proof of a managed child commit.

<a id="route-a-request"></a>

## Route a request

Use `config.add_route` to attach an enum classifier and a pure function from each typed choice to a `Branch`. A branch holds an agent binding and its versioned definition. Match every choice explicitly. All targets accept the original stage input and return the same output type. Their storage codecs can differ.

### Bind a typed route to its classifier <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/routed_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Branch, type Definition, add_route}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn routed_stage(
  classifier: AgentBinding(services, input, choice),
  definition: Definition(input, choice),
  select: fn(choice) -> Branch(services, input, output),
) -> Result(Agent(services, input, output), Error(AgentError)) {
  agent(name: "front_desk")
  |> add_route(using: classifier, definition:, to: select)
}
```

Define the classifier with `output(enum_schema(...))` and supply its matching storage codec. The builder binds the choices once. A classifier without declared choices returns `ConfigInvalid(ExpectedRouteChoices)`. Register all destinations with their exact codecs. When changing a mapping, change the parent version. Register old definitions as historical entries for recovery.

The first stage asks for its classifier under `1/choice`. Its typed result selects the destination for `1`. Use `get_stage_agent` and each request's version on the local path. On the managed path advance both through `run_stage`. The target request carries the original input re-encoded with the selected codec. Use the result codec of that same target before sending a value to the next stage.

Install migration 33. Workflow writers need SELECT on `agent_workflow_routes` for the admission check. Route writers also need INSERT and access to the workflow and definition catalog. On a `Routed` position, check the authorized classifier slot and choice against the pinned branch table and exact plan. Call `agent_save_workflow_route` with the classifier slot key, classifier pin, choice payload reference, target group and slot keys, target pin and protected plan reference. Commit that group before calling `agent_start_workflow_child` in a subsequent transaction.

Read the original plan and route record on recovery. Keep the slot keys independent of the choice and target so a deployment cannot introduce a second slot. If the pin or choice binding no longer agrees, stop with a definition or workflow conflict. Recheck authority before each use. Removing the choice body leaves its reference, classifier run and target pin available for audit. It prevents replay of the missing choice.

<a id="draw-an-agent"></a>

## Draw an agent

Call `agent_to_mermaid` on any definition, including a standalone agent. Paste the result into a Mermaid flowchart viewer or a Mermaid code block. Each occurrence has its own node even when two agents have the same name.

### Draw an agent definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/draw_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent_to_mermaid}

pub fn draw_agent(definition: Agent(services, input, output)) -> String {
  agent_to_mermaid(definition)
}
```

Solid arrows follow stages in order. A labeled arrow shows a classifier choice. Each alternative rejoins the next stage at its own last node. A dotted handoff names a separate destination and never joins the next stage. Drawing reads the choices already bound by `add_route`. It does not call the selector, run a model, inspect a prompt or invoke tools.

The diagram shows the declared paths. It cannot tell you which path ran or whether access was granted. Only names and choice labels enter the drawing. Treat them as visible when sharing it.

<a id="message-a-helper"></a>

## Message a helper

Register the `send_agent_message` tool through `create_agent_message_tool`. Project a `MessageStore` from your application services. The model supplies `by` as `name` or `id`, a `target` and a `message`. The trusted driver supplies the actor, sender, action reference and revision. Keep the provider call ID separate.

### Send a message to an authorized helper <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/message_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/subagent.{type MessageStore, create_agent_message_tool}
import dream_agent/tool.{type Tool}
import gleam/function.{identity}

pub fn message_tool() -> Tool(MessageStore(transaction)) {
  create_agent_message_tool(identity)
}
```

Resolve the name or persisted run ID using authorized background registrations of this parent. Reject ambiguous names. The address holds the original ID, registration pin and session. Resolve the current child through the recorded continuations. For an already accepted action recover the original address, pre-delivery child snapshot and receipt under current authority. Revalidate the bound agent and session before using a stored result. Return safe text from the report callback and retain private errors in diagnostics.

Run the callbacks in the caller's transaction. Lock the eligible input in the session's existing order, check permission to send this exact message, record the decision and recheck at save. Supply `agent_message_grant` from the protected authority source in that transaction. A transaction identifier proves freshness only. Never accept a grant from the model or HTTP client. Commit a refusal without delivering the input. Treat an invalid receipt as a failed transaction and expose the receiving run ID only after commit.

Install migration 32. Grant the trusted journal writer the usual session, run, helper and wake-up access and SELECT and INSERT on `agent_helper_messages`. Writers finishing user inputs also need SELECT on this table for the wake-up trigger. Pass the stable reference of the removable message payload to `agent_save_helper_message`. Preserve the original reference on redelivery. The function records both journal starts and one immutable receipt. A different action uses a different reference. A changed revision or payload cannot reuse the receipt.

For a finished helper, supply a fresh continuation run, version and report trigger. The store checks capacity and preserves the helper session, agent, driver and tree. For an active child the existing run receives the message. Complete the journal starts with `agent_finish_step` in a later transaction. The child input queues its own `agent.message` wake-up on completion. Recheck current authority, lease, session order, other waits and capacity before advancing. Manual drivers still require an explicit advance.

<a id="typed-teams"></a>

## Compose a team

Build a team with the actual agents used by your application. Their inputs and outputs can differ. They share the service type that the harness provides. The team name is a display label.

### Compose a typed team <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/compose_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/team.{type Team, add_member, team}

pub fn compose_team(
  lead: Agent(services, input, output),
  writer: Agent(services, String, String),
  reviewer: Agent(services, String, Int),
) -> Team(services) {
  team(name: "launch", lead:)
  |> add_member(writer)
  |> add_member(reviewer)
}
```

Register each agent with its active binding and codecs through `add_agent` or `add_registration`. Use the same agent values in the team. Call `add_team` to register the composition. Validation resolves each participant to the active pin and rejects a missing, substituted or historical-only definition with `DefinitionUnavailable`. Team registration can precede agent registration because resolution happens at validation.

### Activate registered teams <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/activate_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  type Config, type Pin, type Registry, type TeamPlan, add_team, get_teams,
  validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/team.{type Team}
import dream_errors.{type Error}

pub fn activate_team(
  config: Config(services),
  team: Team(services),
) -> Result(Registry(services), Error(AgentError)) {
  config |> add_team(team) |> validate_config
}

pub fn for_lead(lead: Pin, registry: Registry(services)) -> List(TeamPlan) {
  get_teams(lead, registry)
}
```

When admitting a new lead, use its checked pin with `get_teams` to obtain the registered plans. The member pins retain declaration order. An ordinary agent with no registered team has no plans. A different version of the lead cannot activate them. The application chooses which plans to start and checks current authority before starting any member. Enroll the resulting run IDs with `save_team` when using shared tasks or mail. On recovery, follow the recorded enrollment.

<a id="team-tasks"></a>

## Share team tasks

Use this adapter when a group of runs needs a shared task list. A standalone agent can still run with no team registration. A harness with an existing work queue can keep using it directly.

Build a `TaskStore` from the current run and trusted transactions. The acting run supplies its organization and tree claim. Check current application policy inside every transaction. A display name, prior team membership or task reference does not grant access.

### Register the lead and team members <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/team.{type Roster, type TaskStore, type TeamId, save_team}
import dream_errors.{type Error}

pub fn register_team(
  team: TeamId,
  members: List(RunId),
  store: TaskStore,
) -> Result(Roster, Error(AgentError)) {
  save_team(team, store, members:)
}
```

Install migration 35. Grant the enrollment writer read and insert access to `agent_teams` and `agent_team_members`. Task writers read the membership and task tables, insert tasks and dependencies and update task status and claimant. They also need the existing worker lock permissions. Restrict writes to trusted adapters.

Use `agent_register_team` with the current lead version, owner and generation. Enroll the lead and selected member runs from its tree. The adapter returns the committed roster including the lead. Construct `agent_team_actor` from current trusted state for each task change.

### Change a team task <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_change.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Task, type TaskChange, type TaskStore, type TeamId, save_task,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_change(
  change: TaskChange,
  team: TeamId,
  store: TaskStore,
) -> Result(Option(Task), Error(AgentError)) {
  save_task(change, store, team:)
}
```

Map `CreateTask` to `agent_create_team_task` and write the body separately using the same transaction. Keep the task identity and its original prerequisites on redelivery. Map `ClaimTask` and `CompleteTask` to `agent_claim_team_task` and `agent_complete_team_task`. Return `None` when the conditional update made no change. Only the winner of a committed claim may start work. A lost response requires a fresh authorized read before proceeding.

### Read team work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/team.{type Task, type TaskStore, type TeamId, load_tasks}
import dream_errors.{type Error}

pub fn team_work(
  team: TeamId,
  store: TaskStore,
) -> Result(List(Task), Error(AgentError)) {
  load_tasks(team, store)
}
```

Use `agent_load_team_tasks` for the authorized member and team, resolving only permitted content. A pending task remains blocked until every prerequisite is completed. The dependency edges remain available after they stop blocking. A completed task keeps the original claimant. A mismatched enrollment, change receipt or task scope yields the typed conflict `TeamChanged`.

<a id="team-mail"></a>

## Team mailbox

Use the optional `MailStore` with registered member runs. The harness authenticates the actor. Under the current tree lock, a trusted adapter checks membership, run version, ownership, application policy and access to each source. Keep the relevant authority locked until commit. Construct a fresh `agent_team_mail_grant` for that transaction, actor, purpose, sender and exact letter. Never expose the database role or accept grants from tools or models.

### Post a team letter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type Letter, type MailStore, type TeamId, save_message,
}
import dream_errors.{type Error}

pub fn team_post(
  letter: Letter,
  team: TeamId,
  store: MailStore,
) -> Result(Envelope, Error(AgentError)) {
  save_message(letter, store, team:)
}
```

Use migration 36 and `agent_save_team_mail`. Persist the separately removable body and authorize its exact version. Choose one action reference per intended send. Repeating the identical letter returns the original envelope. A changed revision conflicts. Send `Correspondence` to a member. When the harness parks a member as idle, identify its last output and send an `IdleReport` to the lead in the same transaction. The store verifies the original finished step, result, sender and lead. Queue work with the envelope.

### Read pending team mail <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_inbox.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type MailStore, type TeamId, load_messages,
}
import dream_errors.{type Error}

pub fn team_inbox(
  team: TeamId,
  store: MailStore,
) -> Result(List(Envelope), Error(AgentError)) {
  load_messages(team, store)
}
```

After a restart, resolve current read permissions and call `agent_load_team_mail`. Only eligible pending messages for this member appear. Reading preserves them. Keep session input ordering in the driver. On a wake-up schedule a running recipient for its next turn or resume an eligible idle member. Respect manual driving and any unrelated wait.

### Record a team delivery <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_receive.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type MailDelivery, type MailStore, save_delivery,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_receive(
  mail: Envelope,
  store: MailStore,
) -> Result(Option(MailDelivery), Error(AgentError)) {
  save_delivery(mail, store)
}
```

At the admitted turn, check the exact letter again with a fresh take grant. Commit `agent_take_team_mail` with the notice start, delivery position and consumed wake-up. A lost acknowledgement can be reconciled through `agent_team_deliveries` and the journal. Finish the committed step through `agent_finish_step` in a subsequent transaction. An empty result means this call consumed nothing.

### Read an authorized team notice <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/team_notice.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/message.{type UserPart}
import dream_agent/team.{type MailDelivery, type MailStore, load_notice}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_notice(
  receipt: MailDelivery,
  store: MailStore,
) -> Result(Option(UserPart), Error(AgentError)) {
  load_notice(receipt, store)
}
```

For live use and replay, the content callback verifies the exact recorded delivery, audience and source before resolving its body. Return `None` for removed content. Preserve the envelope and delivery evidence. Return an error on a failed authority check. Keep the resulting `Notice` as untrusted peer data. Its sender label is derived from the sending run ID.

<a id="background-reports"></a>

## Background reports

The harness decides when to delegate, park and consume a report. Use migration 17 for durable background work. A foreground helper continues to use migration 16’s start operation.

### Park an idle parent and apply a report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/background_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{
  type BackgroundStore, type Delivery, type Parent, type ReportTrigger,
  apply_report, save_helper_wait,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn park_if_idle(
  parent: Parent,
  commands: BackgroundStore(store),
) -> Result(Parent, Error(AgentError)) {
  save_helper_wait(parent, commands)
}

pub fn take_report(
  parent: Parent,
  commands: BackgroundStore(store),
  trigger: ReportTrigger,
) -> Result(Option(Delivery), Error(AgentError)) {
  apply_report(parent, commands, trigger:)
}
```

1. For a background helper, implement the start callback of `HelperStore` with `agent_start_background_helper`. Supply a fresh trigger UUID for the future delivery alongside the accepted child. Return the accepted child ID immediately after commit. The harness schedules the child.
2. Once the running parent has no other work, use `save_helper_wait`. In the park callback lock and verify the run and call `agent_park_for_helpers`. Return `KeepRunning` when its status remains running. Otherwise read `agent_pending_helpers` in the same transaction. Return `Parked` with the committed version and pending children in spawn order. Rebuild a waiting snapshot with that same query.
3. Deliver the result through `save_report`. Finishing a registered background report automatically inserts the parent's wake-up. Use the original work identity. Do not add a second target for that report. The existing listener scans committed work on reconnect or restored capacity.
4. Select a trigger in the stored session order. Verify current access, eligibility and server capacity. Pass its `ReportTrigger` to `apply_report`. In the consume callback run `agent_take_helper_report` with a fresh parent version. Bind the child from `agent_helper_steps` to the returned session and step. Return `Some(ReportReceipt(...))` only after committing the parent transition and related work. A null step maps to `None`. Propagate failures, including a stale claim or unavailable tree capacity. Rollback leaves the report available.
5. The delivery identifies the existing journal step. Read any content under current access and provenance checks. Treat it as untrusted data. A manual parent becomes ready and needs the next explicit advance. An automatic parent can resume once admitted. A duplicate hint cannot consume the report again.

<a id="recover-a-run"></a>

## Recover a run

Apply PostgreSQL migration 18. The managed driver needs a crash threshold supplied by the harness. A crash is the unexpected death of a run process without a clean release. An email failure, a refused tool request and a clean deployment leave the count unchanged. Runtime supervisor restarts and retries of a model or tool are separate policies.

### Validate the managed crash threshold <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recovery_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{create_crash_threshold, get_crash_threshold}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn recovery_policy(configured: Int) -> Result(Int, Error(AgentError)) {
  use threshold <- try(create_crash_threshold(configured))
  Ok(get_crash_threshold(threshold))
}
```

A threshold of one fails a run on its first crash. There is no default. Use a positive integer through 2,147,483,647, the largest value of the existing PostgreSQL counter. Configure the value before starting a managed process. Previously stored runs without a threshold need the harness to supply it on registration.

### Record process ownership

1. Register a fresh process identity with `agent_register_process` under the current claim before executing. Supply the current run version and the explicit threshold. Reuse the stored threshold on takeover. The process identity is distinct from both the server and its lease generation.
2. Call `agent_record_process_exit` for that process. Save a clean `parked`, `transferred` or `drained` exit before release. Count a confirmed `crashed` exit once for the affected run. A lost lease alone does not establish that all descendants crashed.
3. At the threshold the exit transaction starts the terminal step. Commit that transaction. A current owner completes the pending failure with `agent_finish_crash`, a fresh run version and the audit, feed and wake facts. A takeover between the two commits can finish the same step. Keep a previously closed run closed.

### Check a process ending after takeover

Install migration 38. In the same authorized, consistent read as `agent_recovery_sources` and `agent_recovery_journal`, pass the organization, run ID and current run version to `agent_recovery_processes`. It returns every registration with any matching exit and clean tree release. Keep these operational records private.

- `registered` identifies the original process, owner and generation. A replacement process has its own ID, even if ownership stays the same.
- `recorded` holds the ending and the generation that saved it. If the process died before recording its exit, another owner can record the verified death. An absent ending leaves the process unresolved. A lost lease alone cannot establish death.
- `released` links a clean drain to the original tree generation. It cannot cover a later death of a replacement process. A parked process or deliberate transfer can have its own clean exit without a tree drain.

Use the committed crash count from the run snapshot. Replaying these records never increments it. A second observation of a confirmed death returns the original exit. A conflicting report cannot turn a committed clean exit into a crash. A changed run version or a run outside the authorized scope makes the snapshot unavailable.

### Restore a run from authorized journal facts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type Recovery, type Snapshot, restore_run}
import dream_errors.{type Error}

pub fn recover_journal(
  committed: Snapshot(output),
) -> Result(Recovery(output), Error(AgentError)) {
  restore_run(committed)
}
```

### Read one consistent snapshot

Use a trusted store and a consistent read transaction. `agent_recovery_sources` returns the scoped run, session order, decisions, current pending timers and candidate work bound to the run. Rebuild other waits from the corresponding source, including `agent_pending_helpers` for background children. Confirm current access, ordering and trigger eligibility. Supply only verified targets as `EligibleWork`. A notification or matching tree ID alone cannot satisfy a wait.

Use `agent_recovery_journal` with the same run version to read original step positions, attempt IDs and outstanding exposure. A stale or inaccessible version cannot be interpreted as an empty history. Resolve protected content, current audience, pinned bindings and effect evidence in the adapter. Carry the stable action reference and revision separately from provider call IDs. Keep exposure of unknown size unresolved.

`restore_run` validates scope and order and calls the replay planner for each step without dispatch. Inspect every instruction. A receipt can resolve a write, a removed body stays unavailable and a pending effect may need an authorized status check. Readiness describes scheduling only. An eligible automatic run still needs reconciliation, fresh authority, ownership and admission. A manual run needs an explicit advance. With no eligible work a waiting run stays parked.

<a id="prove-reservation-coverage"></a>

## Prove reservation coverage

Use `build_bounds` with `start_model` for an effective request whose provider terms the integration can verify. The functions you supply must be pure. Evaluate them against the actual request, pinned catalog and exact conversion. Dispatch only after the authorized admission commits.

- Return a `TokenBounds` value for the actual attempt. Include ordinary input, output, cache writes and cache reads separately. Use `None` when a quantity is unknown. Use `Some(0)` only when you can prove the category contributes nothing. An output setting alone cannot bound a bill.
- Return `Some` with the list of additional charges, each bounded in whole microdollars under the same pricing basis. Include every provider fee with its own rounding. An empty list certifies there are no extra charges. Return `None` if the schedule or a fee is unknown. Do not count an uncertain credit as a reduction.
- Verify that the pinned conversion is nonnegative and nondecreasing over the covered range. This means a larger dollar bill cannot produce a smaller converted charge. Convert the combined total once with the budget's rounding function. If those assumptions do not match the provider's billing rules, supply a custom `Bounds` proof or leave coverage unknown.

### Compute upper bounds for the effective attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_attempt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/accounting.{type Bounds, type TokenBounds, build_bounds}
import dream_agent/money.{type Conversion, type Microdollars}
import dream_agent/provider.{type ModelAttempt}
import dream_agent/usage.{type Prices}
import gleam/option.{type Option}

pub fn bound_attempt(
  measure: fn(ModelAttempt) -> TokenBounds,
  fees: fn(ModelAttempt, Prices) -> Option(List(Microdollars)),
  verified: fn(Conversion) -> Bool,
) -> Bounds {
  build_bounds(tokens: measure, charges: fees, is_nondecreasing: verified)
}
```

For example, with the example catalog, four ordinary input tokens, two output tokens, three cache writes and seven cache reads cost at most 12, 30, 12 and 3 microdollars respectively. Fees of 2 and 4 bring the reservation to 63. A conversion that rounds up per 10 microdollars reserves 7 credits.

### Check every token rate before using a price as a bound <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/price_proof.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/usage.{type Price, has_nonnegative_rates}

pub fn price_proof(price: Price) -> Bool {
  has_nonnegative_rates(price)
}
```

A missing monetary price returns `PriceNotSet`. Missing proof for a reserved meter returns `ExposureUnbounded` without admitting the attempt. A token-only meter needs evidence only for its category. A total token meter needs all four categories. Reported spend continues to track unknown exposure.

The helper calculates an upper bound for admission. The existing `apply_receipt` settles token charges only. When a provider charges additional fees, keep their exposure in the durable accounting transaction until all charges have been reconciled. A token receipt alone cannot release that reservation.

<a id="open-a-decision"></a>

## Open a decision

Apply migration 19. In a transaction with the current organization scope and worker claim, call `agent_open_decision` with the run ID, expected run version and fresh next version. Resolve authority, the actual reviewer binding and current proposal in that transaction. The function runs with the writer's own grants.

- Supply an `agent_decision_proposal` with a new decision identity and version. Bind either a role or the identity and version of a registered harness review policy. The harness owns reviewer selection, assignment and how it collects answers.
- Include the stable action reference, revision and immutable details reference for an approval. A repeated action revision must refer to the same details. A provider call ID only correlates the conversation. A new decision carries no earlier approval.
- Pass the timeline reference and an array of `agent_decision_timer` entries with explicit identities, actions, detail references and firing times. An empty array schedules no timers. Each timer inherits the decision ID, version and originating run.
- Supply an `agent_opening_event` with a fresh event identity, the tree's feed ID and the verified actor and authority. The event identity connects the opened record, audit and feed. The database derives the path, delegation chain, session and root from the locked run.

The transaction starts the decision step, links its original position to the immutable opening record and parks the requesting run. An old run version, a stale worker or a failure writing the feed rolls back the opening. Resolve an uncertain commit by looking up the decision identity before doing more work.

Notify authorized subscribers only after commit. The public feed has the decision ID in `provenance_ref` and no subject payload. Derive an allowed display label when building `DecisionOpened`. Load the private subject separately under current permissions. Opening a decision grants no authority to dispatch.

When recovering, use the recorded opening position, version, assignment and policy snapshot. Decisions opened before migration 19 keep their original history. Missing opening facts stay unknown.

<a id="save-an-answer"></a>

## Save an answer

Migration 20 adds a transaction boundary for an authenticated answer. A harness with an existing approval process can use this boundary without adopting a particular approval workflow. Restrict the underlying tables and functions to a trusted application writer. The caller of this storage interface is part of the authorization system.

1. Begin a transaction in the authenticated organization and call `agent_lock_decision` with its ID and the decision ID. Use the returned current assignment, action and policy binding. The worker that opened the decision may already be parked.
2. Resolve the authenticated `agent_respondent` independently of the submission. Build `agent_reviewed_answer` for the exact screen version, action, revision, disposition and answer or reason references. Use `answered` for an answer, or `approved` or `denied` for a review. An edit requires a separately bound revision.
3. Recheck current permission to answer and, where applicable, to approve the proposed action. Lock the authority source through commit or jointly validate its version atomically. Obtain an auditable authority reference for that exact check. Populate `agent_answer_authority` with the current database transaction ID, authenticated respondent, roles, reference, effective version and complete reviewed answer. Never take this structure from a browser, a model, a webhook or an earlier transaction. The transaction ID binds the result to a transaction. It cannot verify the source of the roles or replace the authority check.
4. Use `allow` for an authorized current view. Use `allow_prior_view` only when policy explicitly accepts the earlier screen under current permissions. A recorded earlier version must identify the same action and revision. With a named policy, also verify the matching `review_satisfied` or `review_denied` result and its attributable evidence. Register that evidence under the exact reviewed version. A pending result cannot close the decision.
5. Call `agent_save_answer` with the authenticated respondent, reviewed answer, authority result, fresh event ID and original feed ID. Inspect the private returned record. Commit a `refused` record to retain the reason in audit history. Only a `closed` record saves the outcome and schedules work. A reviewer denying a proposal is a valid closure. An unauthorized answer is a refusal.

The transaction records one closure, audit, public event and wake-up together. The public event omits submitted text, reviewer details and evidence. A later answer cannot replace the winner. A worker still has to consume the committed result under current ownership and revalidate permission before dispatch. A manual run remains under caller control.

<a id="consume-an-answer"></a>

## Consume an answer

Apply migration 21. When a server takes over, use `agent_recovery_sources` to find ready work and claims left by the old worker. An answer can be committed even when no notification arrives. Resolve current access, session order and other waits in the trusted driver under the same transaction as consumption.

Call `agent_take_decision_answer` with the organization, run ID, current worker and generation, expected and fresh run versions, closure event ID and `other_waits_clear`. Supply true only when the driver has verified that no independent wait should keep this run parked. The function also checks for unfinished decision steps. It matches the committed event to the original decision and journal position even if several proposals share a provider call ID.

- A null result supplies no answer. Inspect the scoped journal and work row on an uncertain commit. A missing opening position on an older record needs reconciliation. Never guess a position from message text.
- A successful transaction finishes the original step, advances the run version and consumes its wake-up together. A manual run becomes ready for an explicit advance. A waiting automatic run must regain tree capacity before it resumes. A separate wait keeps either driver parked. A failed admission rolls back the transaction.
- Treat the returned decision as private. Persist any dependent local transition in the same transaction and use only committed results. Recheck audience and content before resolving removable bodies. Consumption grants no authority to dispatch. External effects still require the approved revision, current permission and destination safeguards.

<a id="decision-timers"></a>

## Decision timers

Migration 22 adds decision timer recovery. The optional `dream_agent/timer` module coordinates the trusted store, clock and scheduling callbacks. It does not start a server. Supply each deadline through the configured timeline. A timeline with no entries schedules nothing.

### Restore a decision timeline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/decision_timers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/timer.{
  type DecisionTimer, type TimerKeeper, type TimerUpdate, handle_timer,
  restore_timers,
}

pub fn recover(
  keeper: TimerKeeper(key, problem),
) -> Result(List(TimerUpdate(key, problem)), problem) {
  restore_timers(keeper)
}

pub fn wake(
  timer: DecisionTimer(key),
  keeper: TimerKeeper(key, problem),
) -> TimerUpdate(key, problem) {
  handle_timer(timer, keeper)
}
```

1. Bind `TimerKeeper.load` to `agent_pending_decision_timers` under the current scope. Preserve the tenant and timer identity in the key and the original instant in `fire_at`. On startup and reconnect register for changes before reading the snapshot. Register newly committed deadlines too, including replacement timelines after escalation.
2. Supply the trusted clock as `now`. Implement `arm` with the host's one-shot scheduler, for example a BEAM delayed message. Preserve the deadline. Call `handle_timer` when the signal arrives. An early signal schedules the original deadline again.
3. Implement `fire` by calling `agent_fire_decision_timer` with the organization, timer ID, clock sample, new event identity and escalation details when applicable. Keep the check, current policy bindings and writes together. Return `Fired` only after commit. A null row means `Inactive` for this delivery. A store failure keeps the original reason. On an uncertain commit inspect the timer and history before doing more work.
4. Inspect all returned updates. Each scheduling or firing failure identifies the timer. Reload failure is returned separately. The harness controls error handling.

For a role escalation the trusted adapter resolves the scheduled `detail_ref` into an `agent_timer_escalation` with the current policy's intended role, assignment, fresh decision version and explicit schedule. Use new timer IDs for deadlines applicable to that version. An empty array schedules none. The previous version's timers cannot act on the new version. Pass SQL null for other actions. A reminder leaves the decision open. A denial closes with `timed_out`. Only a question may use `answer_default` with an explicit answer reference.

The transaction records the fired timer, scoped history, audit and a public event without the private detail. A closure also schedules [answer consumption](#consume-an-answer). Timers compete under the same run and decision locks as saved responses. A cancellation writer must acquire these locks before closing pending decisions. A pre-upgrade decision without an opening position needs explicit reconciliation.

<a id="decision-assignment"></a>

## Decision assignment

Use `load_decision` with a trusted `DecisionStore`. In the reader query check the authenticated principal, current permission and source visibility before selecting any private content. Return only the allowed details for this audience. A miss is `Ok(None)`. A mismatched decision ID or organization produces `DecisionChanged`. Keep the exact decision version and any reviewed action and revision with the view shown to the person.

### Keep a reviewed decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reviewed_decision.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/decision.{
  type Decision, type DecisionStore, type Person, load_decision, to_person,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn review(
  id: DecisionId,
  store: DecisionStore(connection, details),
  reviewer: Principal,
) -> Result(Option(Decision(details)), Error(AgentError)) {
  load_decision(id, store, by: reviewer)
}

pub fn recipient(id: String) -> Person {
  to_person(id)
}
```

Use `save_reassignment` with the original view. The writer receives the transfer without the private decision body. Store the reason separately. Return an `AssignmentReceipt` only from a committed reassignment record. A mismatched receipt or unchanged version gives `DecisionChanged`. If the write may have committed, reconcile the history under current permissions before taking another action.

### Transfer a pending decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reassignment.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/decision.{
  type AssignmentWriter, type Decision, type DecisionVersion, type Person,
  save_reassignment,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn transfer(
  reviewed: Decision(details),
  writer: AssignmentWriter(connection),
  lead: Principal,
  recipient: Person,
  reason: String,
) -> Result(DecisionVersion, Error(AgentError)) {
  save_reassignment(reviewed, writer, by: lead, to: recipient, reason:)
}
```

Migration 23 supplies a PostgreSQL transaction for changing an assignment. The harness owns the policy for who can transfer a pending decision and which destinations qualify. A person identifier alone gives no authority.

1. Call `agent_lock_decision` in the authenticated organization. Resolve the current actor, delegation, recipient, role or policy and authority in that transaction. Protect the authority source through commit.
2. Supply `agent_reassignment` with the reviewed decision ID and version, exact action and revision where present, intended person and a reference to the private reason. The trusted adapter binds that request to the transaction, actor, current assignment, version, role or policy, verdict and proof in `agent_reassignment_authority`. Never accept this structure from the submitter.
3. Call `agent_reassign_decision` with the authenticated caller, request, authority result, fresh version, explicit replacement schedule and fresh event ID. Use new timer identities for applicable deadlines, or an empty schedule when none apply. Inspect the private record before returning a response. Commit refusals to retain the audit.
4. After commit register any new timers. Publish only the safe event to authorized subscribers. Load the updated assignment under current permissions. A reassignment keeps the decision open and gives the assignee no additional role or authority.

The transaction preserves both sides of the transfer, the original reason reference, the reviewed version and the current decision version. A later submission still needs a live authority check. Even when the application allows an earlier screen, the former assignee cannot use that screen to bypass the new assignment.

<a id="renew-a-tree-lease"></a>

## Renew a tree lease

Install migration 44 to claim a released or expired tree. Call `agent_claim_tree` with the organization, root run ID, server ID and explicit duration under authorized writer scope. It locks the tree before reading database time. A live lease blocks any new claim, including one by its owner (SQLSTATE `55000`). Only start work after commit. Pass the returned generation on all worker writes, including those of helpers.

Each claim advances the generation even on the same server. At the maximum PostgreSQL `bigint` generation, a new claim fails with SQLSTATE `22003`. Roll back and surface the error. Never reset the counter or reuse an earlier generation. Keep business action references stable across takeovers.

A current run version alone cannot prove ownership. Keep the observed owner and generation with each admitted operation. In a manual driver, `run_next_step` checks the run snapshot and the trusted advance callback must apply the original claim inside the write transaction. Treat a confirmed ownership loss as `OwnershipLost`. Do not attach the replacement generation to the old operation.

Apply migration 24. The trusted driver calls `agent_renew_tree` with the organization, root run ID, current server ID, ownership generation and an explicit duration. A parked lead and its active helpers share that one lease. Renewal keeps both the owner and the generation. It cannot claim a tree or wake the lead.

Bind the duration as an exact PostgreSQL `numeric` count of elapsed microseconds. The count must be positive and whole, and the expiry must fit a finite PostgreSQL timestamp. Preserve the exact value through the driver. A floating-point conversion can lose microseconds before PostgreSQL sees the request. An invalid duration raises SQLSTATE `22023`.

PostgreSQL locks the tree and then reads its clock. The new expiry is that observation plus the requested duration, even across daylight-saving changes. A missing tree, wrong owner, stale generation or expired lease raises SQLSTATE `55000`. Stop driving the tree if renewal fails. Use the returned expiry only after commit. A renewal cannot revive expired ownership. The driver schedules renewal separately.

<a id="decision-audit"></a>

## Decision audit

Use `load_audit_records` with the decision identity, a trusted `AuditStore` and the authenticated reader. The result is private. Permission to submit or approve a proposal does not by itself authorize a read of the audit history.

### Inspect a decision history <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/decision_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/audit.{type AuditRecord, type AuditStore, load_audit_records}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_errors.{type Error}

pub fn inspect_decision(
  id: DecisionId,
  store: AuditStore(connection, detail),
  reader: Principal,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  load_audit_records(id, store, by: reader)
}
```

In the store, check the reader's current grants, organization and visibility for each source in the read query. Deny unauthorized reads before returning facts or content. An allowed empty history is a successful empty list. Retain the original positions in decision order. The library checks returned decision, run and organization identities, including the scope of each authorization record. A mismatched result fails as a whole.

For PostgreSQL, use the organization and decision ID to locate `agent_decision_records` and join `agent_audit` by organization, run and event identity. Load historical checks from the trusted source using the recorded authority reference and event identity. Each `RuleCheck` carries the saved snapshot identity and the Dream Access evaluation that includes the actor, path, operation, verdict and decisive basis. An original rule position belongs to that snapshot. Never evaluate the current rule list to infer a historical verdict. Keep the effective action on the event. For a refused submission, carry its separate requested action in `Refused` and match approval evidence to that submission. This preserves both revisions if they differ.

Keep any removable detail in separately authorized storage. Use `None` for an event with no detail, `Some(Available(value))` for available content and `Some(Removed)` when the associated body was deleted. An absent body must not erase the event or disclose protected source data. See the [scoped read fixture](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/decision_audit.sql) for a transaction with application-owned reader grants and rule evidence.

<a id="store-predicates"></a>

## Store predicates

Resolve the accountable actor and each reader through the harness under current authority. Keep their actor paths, sponsorship and grant evidence for audit. Use `authorize_audience` for the exact operation in the current organization, then project it with `audience_to_predicate`. Pass `None` for an unresolved reader so the query is denied. A caller-supplied projection cannot authorize work.

### Bind the complete audience <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_predicate.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor, type Rules, authorize_audience}
import dream_agent/access.{
  type MemoryRef, type Operation, type StorePredicate, ReadMemory,
  audience_to_predicate,
}
import gleam/option.{type Option}

pub fn memory_predicate(
  collection: MemoryRef,
  policy: Rules(Operation),
  by actor: Actor,
  readers readers: List(Option(Actor)),
) -> StorePredicate {
  authorize_audience(policy, ReadMemory(collection), by: actor, readers:)
  |> audience_to_predicate
}
```

With `NoRows`, return the refusal and skip the store operation. With `RequireAll`, keep the accountable reader and every additional reader together. Preserve each reader's own roles and ownership condition. A stand-in uses the represented person's identity after grant validation. An agent acting as itself borrows no sponsor identity or roles.

For PostgreSQL, apply migration 25. Bind the complete set as an array of `agent_reader_columns` with the accountable reader first. Bind the organization, optional person ID, roles and ownership flag from each `ReaderColumns` value. Use `agent_visible_to_readers` in the same statement as the tenant and resource filters. Pass the array and the row's organization, owner ID, everyone flag, permitted roles and owner visibility flag. Keep the transaction's tenant policy in force.

Apply this condition before ranking results, aggregating, paging or changing rows. Each reader must qualify for that row. Ownership restrictions still require a matching audience. A missing reader or an empty array cannot admit a row. Never combine roles across readers or load separate result sets to compare in memory. The [PostgreSQL fixture](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/25_store_predicates.sql) exercises a ranked read and a bulk change.

<a id="organization-rules"></a>

## Organization rules

Use this optional store to combine a policy in code with named entries saved by the organization. Register each matcher and operation in Dream Access. Give each immutable set of registrations a catalog UUID and retain the original bindings while any entry uses them. A changed registration under an old name must never reassign an existing grant or denial. Keep callbacks in the code policy.

Create a fresh `RuleStore` for the authenticated transaction. Resolve current membership and base rules in `load_editor`. In the `load` callback of a managed operation, supply its current authority to `load_rule_authority`. In `read`, load every scoped row in rule ID order, resolving the original catalog of each from trusted storage. A missing catalog must fail the operation. Never pass a partial result. Bind the catalog and current membership to the same transaction as the protected action.

### Rebuild a current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/current_rules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ManagedAuthority}
import dream_agent/error.{type AgentError}
import dream_agent/rule.{
  type RuleCatalog, type RuleStore, load_rule_authority, organization_rules,
}
import dream_errors.{type Error}

pub fn current_rules(
  authority: ManagedAuthority,
  store: RuleStore(transaction),
  using catalog: RuleCatalog,
) -> Result(ManagedAuthority, Error(AgentError)) {
  let source = organization_rules(catalog, stored_in: store)
  load_rule_authority(authority, source)
}
```

The library verifies the scoped rows against both their original and current registrations. It rejects unknown names, changed agent bindings and retargeted operations. Entries append in declaration order within each row. The base policy retains its delegation mode. A stored mode is validated as part of the source and has no authority to configure the base. Matching denials win and required reviews remain outstanding. Save the snapshot identity with the audit basis so later edits cannot change its meaning.

### Save a scoped denial <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/save_denial.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal, deny, permission, role, rules}
import dream_agent/access.{Operate}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId}
import dream_agent/rule.{type OrganizationRules, Rule, save_rule}
import dream_errors.{type Error}

pub fn save_denial(
  id: RuleId,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  let entries = rules() |> deny(role("editor"), to: permission(Operate))
  save_rule(Rule(id, entries), source, by: person)
}
```

Use a stable `RuleId` to replace a group of entries. Supply the authenticated editor in `by:`. Dream Agent checks `ChangeRules` against the existing policy, including any entry being removed. Save the attempted target and verdict through `record`. A refusal or pending review cannot invoke `apply`. For an allowed change, bind the exact edit to the authority record. Roll back on any error. Commit the audit and change together before exposing the result.

### Remove an organization entry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/delete_denial.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId}
import dream_agent/rule.{type OrganizationRules, delete_rule}
import dream_errors.{type Error}

pub fn delete_denial(
  id: RuleId,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  delete_rule(id, source, by: person)
}
```

Install migration 29 for managed storage. Call `agent_use_organization` with the authenticated tenant, then `agent_lock_rules(true)` for edits or `agent_lock_rules(false)` for other protected actions. Keep that transaction open. Pass the returned snapshot to `agent_load_rules`. Read body and catalog ID from the same row. Preserve an empty set's guard so a first save also participates in locking.

In the trusted writer only, map `SaveRule` to a save with the exact catalog and body, or `DeleteRule` to a delete with both fields null. Use `agent_apply_rule` with the same snapshot, authenticated actor and path, checked proposal, verdict, authority reference and a fresh event UUID. It writes the change event to `agent_audit` and advances the snapshot together. Map a missing deletion target to `RuleNotFound`. A stale snapshot invalidates the transaction. Protect the database credentials and direct table writes. Row security isolates organizations and the trusted adapter verifies current permission.

<a id="managed-authority"></a>

## Managed authority

### Cancel a run and admit an explicit continuation

Install migration 40. Give every journal writer read access to `agent_run_controls` for the interrupted-step check. Give the trusted adapter scoped read and insert access to that table, `agent_tool_dispatches` and `agent_tool_evidence`, together with its existing journal, decision, lease, feed and audit privileges.

Authenticate the caller and check the exact operation under current rules. Lock the evidence through commit and create `agent_control_authority` inside the transaction. Bind the tenant, run, expected version, operation and content reference. Never accept this proof from a client. Pass the current worker, lease generation, fresh run version and audit ID to `agent_control_run`.

For `cancel`, supply a removable reason reference. Lock the tree and cancel active descendants before their parent in one transaction. Keep a separate version and authorization for each run. A remaining live descendant refuses the parent transition. The transaction closes open decisions, appends their history and persists the cancellation step, outcome and audit. The host must interrupt live tasks, retain protected drafts and reconcile uncertain effects. The database cannot recall a dispatched operation.

Install migration 47. After checking current authority, approved details and budget in the dispatch transaction, use `agent_start_dispatch` with the organization, run, original worker and generation, expected run version, stable action, revision, exact details reference and provider call ID. Grant the trusted writer read access to `agent_action_revisions`. The function verifies the stored revision and starts the journal entry with the dispatch. Keep permission evidence valid through commit. Ownership checks alone cannot grant permission.

New rows in `agent_tool_dispatches` require the worker ID and generation. Older rows keep unknown ownership. Update writers together with this migration. Keep the action reference across takeovers, independent of provider IDs. Use `agent_start_helper` for child creation. A lost claim during either operation raises SQLSTATE `55000`. Roll back the whole transaction. Start the child or contact the destination only after commit. The destination still enforces duplicate and stale-write protections.

An authenticated receipt adapter can insert into `agent_tool_evidence` after commit even when the run is cancelled. Use the original dispatch coordinates, a unique receipt ID, a removable payload reference and the authorized tree feed. Check a repeated ID against the stored evidence. A conflicting insert cannot replace the original. The diagnostic event carries the action reference and never wakes the run.

For `resume`, reconstruct the authorized transcript with a result for every tool use and supply its reference. Recheck authority, run version, tree capacity and lease. The transition returns the run to ready for a separate driver admission. Earlier model and tool starts cannot complete as ordinary work after the cancellation, even under the same lease. Read `agent_run_controls` with the audit to recover version transitions and authority references.

### Bind stand-in consent to the owner and agent

Install migration 39. Give the trusted adapter read and insert access to `agent_stand_in_grants` and update access to its withdrawal fields, together with the existing audit write permission. Keep these privileges and the authority records away from untrusted clients. Use a non-bypass role and transaction-local organization scope.

Resolve the authenticated owner and registered agent. Bind the organization's grant ID, owner ID and stable agent reference in `agent_stand_in_key`. For a grant, record the expiry supplied by the owner. For withdrawal use the exact grant identity with no replacement expiry. With the current consent and policy locked through commit, construct `agent_stand_in_authority` for this transaction, owner, exact change and authority evidence. Call `agent_apply_stand_in` with that change, its authority and a fresh audit event ID. A reused grant ID cannot resurrect a withdrawal. Keep the two event IDs with the grant to reconstruct the owner and agent.

### Verify consent before acting for an owner <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/access.{type Operation}
import dream_agent/authorization.{
  type ManagedResult, type ManagedStore, type StandInKey, run_stand_in,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn act_for_owner(
  operation: Operation,
  store: ManagedStore(transaction, caller, value),
  caller: caller,
  lock: fn(transaction, StandInKey) ->
    Result(Option(StandInKey), Error(AgentError)),
) -> Result(ManagedResult(value), Error(AgentError)) {
  run_stand_in(operation, store, by: caller, lock:)
}
```

Use `run_stand_in` for a protected operation requiring a delegation. Refresh identity, membership and policy in the store loader. Return the key from the locked live row. Map unavailable consent to `Ok(None)` after rolling back the failed statement to a savepoint so the refusal can be audited. Propagate database failures. A helper still needs permission for every hop. A successful operation gives no reusable consent.

When a helper inherits a rule, the personal review appears once in the evidence. Distinct rules can name the same reviewer. Keep their original positions with the policy snapshot. Return `ReviewRequired` without dispatching while the harness resolves the requirements.

Before each managed use, bind the authenticated organization, owner, original grant ID and first agent in the path. Call `agent_require_stand_in` in the authorizing transaction. It holds a shared row lock and checks withdrawal and expiry against the database clock after locking. A concurrent withdrawal takes the conflicting lock. A missing, withdrawn, expired or mismatched grant cannot authorize a use. Treat a rejected lookup as a refusal and retain the operation's scoped refusal audit through the managed authorization path.

Apply the owner's current rules and every delegation check as well. A live grant conveys no role and grants no specific operation. Keep the locks through the protected database operation or dispatch admission. Recheck external preconditions at the destination. A previously returned row carries no authority into a new transaction.

Use `run_authorized` inside the harness transaction for a protected operation. A trusted `ManagedStore` resolves the caller and target, records each scoped verdict and performs the local change on allowance. Bind the same transaction to all three steps. Lock the live facts or validate their versions at commit. A failed lookup, audit write or local change returns its typed error. Roll back on error. Keep the protected result private until commit.

### Check access at dispatch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/access.{Dispatch}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/authorization.{
  type ManagedResult, type ManagedStore, run_authorized,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn save_dispatch(
  action: ActionRef,
  store: ManagedStore(transaction, caller, receipt),
  revision revision: ActionRevision,
  by caller: caller,
) -> Result(ManagedResult(receipt), Error(AgentError)) {
  run_authorized(Dispatch(action, revision), store, by: caller)
}
```

In `load`, authenticate the caller and resolve the current organization, membership, grants, sponsorship, path and resource owner. Supply `Current` with the organization's current rule list. Supply `Inactive` when the authenticated caller has lost authority. A revoked grant records a denial with the original actor path and an invalid scope. Do not use roles saved at run start for a fresh decision.

In `record`, persist the action, path, verdict and decisive basis against the original policy snapshot. Commit `AccessDenied` and `ReviewRequired` as audit outcomes without running `apply`. The harness decides how to handle the review. In `apply`, use only the checked action and the locked resource. A query must still enforce every reader's row predicate.

Use the matching `Operation` for every check. Check a start against the managed binding. Check a conversation separately from diagnostics or the journal. Check ordinary memory writes separately from publication of a procedure version. Apply the same rule list to decisions, messages, evidence, assessments, run control, schedules and administration. A successful check conveys no authority for a later operation.

For delegated work, keep the original person and the full ordered path of opaque agent references. Apply the person's current permissions first. Each additional agent can narrow that result or add review. A broader rule for a later helper cannot revive a denial or erase a pending review. Validate a stand-in grant at each protected operation. An independent agent needs its own permission even when a sponsor has the requested right.

The [delegation property tests](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/dream_agent/delegation_test.gleam) compare the result after each link with the preceding authority. They cover the managed operation set, rule shapes, review requirements, resource ownership, organization changes and all three delegation policies.

To reopen a conversation, call `run_authorized` with `ReadConversation(session)`. The trusted store loads the exact session, organization, current owner and authenticated actor. A direct owner needs no matching rule. The managed check preserves the resolved owner and records `Allow` with `Unmatched([])` in that case. This distinguishes personal access from a match in the saved rule list. An explicit denial closes the view and a required review stays pending. A revoked caller, another tenant or an agent path cannot use this personal exception.

A conversation callback must select only what the person sent or was shown. Check current access to each source in the store. The [conversation view example](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/conversation_view.sql) uses a harness record of prior delivery and omits private work, unavailable bodies and revoked sources. Resolve ownership from trusted records, including the represented person for a stand-in and current sponsors for an independent agent.

Check `ReadRuns(agent)` separately for journal entries, including steps, tool input and results. It always needs a matching rule. Check `ReadDiagnostics(agent)` separately for private developer data. A conversation grant cannot open a journal, and journal access cannot reopen another person's conversation.

For a tool, check the bound tool and any applicable server. Recheck all required permissions at dispatch, including `Dispatch` for the exact intended action and revision. Confirm the effective approval, current ownership and other admission conditions in that transaction. Commit only local dispatch state. Keep the external call outside the database transaction and enforce business preconditions at the destination.

<a id="helper-questions"></a>

## Helper questions

A helper can ask through the same queue as its lead. When a tool returns `AwaitingAnswer`, keep the question and reply in authorized storage. Call `agent_open_decision` for the child run with its current version, the shared worker claim, its question proposal, the explicit schedule and the tree feed. Use the authenticated caller from the trusted context. The database derives the child path, agent references, journal position and tree from the locked run. Check the current audience before delivering the public event.

Validate the answer against the question. Resolve the respondent's current permission when calling `agent_save_answer`. The original caller and the respondent can be different people. The provider call ID is insufficient to locate the wait, even within one tree.

After reconnect, use `agent_recovery_sources` for the child. Pass the closure event to `agent_take_decision_answer` under current ownership and the child's current run version. The database finishes only the original decision step and consumes that wake-up together. An unrelated wait remains parked. The lead receives the authorized report through the normal helper path.

The [helper question scenario](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/helper_questions.sql) opens two questions with the same provider ID. The [recovery check](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/reload_helper_questions.sql) uses a fresh connection to verify the feed, original caller, answer attribution and isolation of the two child journals.

<a id="transaction-scope"></a>

## Transaction scope

Migration `26_transaction_scope.sql` defines two operations for trusted adapters. Both use the current database role and reject roles that bypass row security. They grant no role membership or table privileges.

- For a user operation, begin a transaction and call `agent_use_organization(tenant)` with the organization from trusted context. This clears the runtime flag and sets the tenant locally. Missing or empty scope cannot identify a tenant. Keep the organization predicate and the current audience checks in each query.
- For coordination across organizations, use a separate trusted `agent_runtime` connection and call `agent_use_runtime_scope()` inside its transaction. This clears the tenant setting. The top-level `agent_commit_journal` procedure binds this scope internally for the runtime role. Verify each item's organization, relationships and ownership. Keep batch results private and deliver each authorized result to the right recipient.

Use a trusted schema search path. Provision roles without superuser or `BYPASSRLS` privileges. A forced policy also applies to the ordinary table owner. Keep runtime role membership away from user-facing connections. These checks protect against mistakes in trusted queries. A caller with arbitrary SQL access can set custom variables. See [PostgreSQL row security](https://www.postgresql.org/docs/current/ddl-rowsecurity.html).

Start each transaction on a clean connection. Never set either scope at session level. [Transaction-local settings](https://www.postgresql.org/docs/current/sql-set.html) revert to the previous session settings on commit or rollback. Reset any inherited session state before handing out a pooled connection. Rolling back to a savepoint can also restore an earlier scope. Rebind before continuing after such a rollback.

The [transaction scope scenario](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/sql/26_transaction_scope.sql) checks the installed policies, tenant keys, foreign keys, mixed batches and connection reuse. Downgrading restores the earlier journal procedure and removes the scope functions. Move callers back to the earlier transaction-local bindings before downgrading.

<a id="permission-modes"></a>

## Permission modes

Call `authorize_tool` with a trusted binding. Use its effective request after all rewrites. Apply the mode selected by the harness to that decision. Retain the original checks and the mode outcome as protected evidence. Only the trusted driver may supply the decision. A model cannot select the mode, reviewer, tool purpose or action revision.

### Apply the selected permission mode <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ModeResult, type ToolDecision, apply_mode}
import dream_agent/permission.{type Mode}

pub fn check_mode(proposal: ToolDecision, mode: Mode) -> ModeResult {
  apply_mode(proposal, mode:)
}
```

- `Standard` preserves the result.
- `DenyInsteadOfAsking` refuses a pending approval or a plan submission. It leaves an allowed operation available for the next check.
- `PlanOnly` retains the access rules for read-only work and the built-in plan submission. It refuses writes. Classify each tool honestly. A tool named `present_plan` gets no exception from its name.
- `ModelReviewed(model)` produces `ReviewWithModel` only for a rule allowance with no outstanding review. An earlier refusal, error or approval requirement keeps its effect.

### Review an allowed tool proposal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/classify_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{
  type Classification, type ModelReview, type ToolDecision, run_model_review,
}
import dream_agent/error.{type AgentError}
import dream_agent/hook.{type ToolRequest}
import dream_agent/provider.{type Model}
import dream_errors.{type Error}

pub fn classify_tool(
  review: ModelReview,
  service: context,
  classify: fn(Model, ToolRequest, context) ->
    Result(Classification, Error(AgentError)),
) -> ToolDecision {
  run_model_review(review, service, using: classify)
}
```

Supply a classifier adapter that uses the selected model, authenticates the request and sends only permitted input. Use the normal model admission, accounting and journal path. A failure stops processing. Map a referral to a trusted approval requirement in the adapter. A classifier cannot name a reviewer or remove an existing requirement. Keep the decision, classifier outcome and effective revision together. Discard stale clearance if the action changes.

An `Evaluated` result or completed model review still needs the ordinary decision handling. Stop on failure or denial. Resolve outstanding reviews through the harness. Check live authority with `run_authorized` in the local dispatch transaction. Check the exact approved action, ownership and admission before committing a dispatch. No mode or classifier result can dispatch a tool.

### Register a plan reviewer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/plan_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Approval}
import dream_agent/tool.{
  type Tool, type ToolPurpose, create_plan_tool, get_purpose,
}

pub fn plan_tool(reviewer: Approval) -> Tool(services) {
  create_plan_tool(reviewer)
}

pub fn inspect_tool(operation: Tool(services)) -> ToolPurpose {
  get_purpose(operation)
}
```

The built-in tool accepts plan text. On `AwaitingPlanApproval`, open a `plan` decision using that text and the configured reviewer. Preserve the current run, version and journal position. The tool performs no proposed business action. Store only a permitted reference in the durable record. Resolve the current authority of the respondent when saving the answer.

### Apply a committed plan answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/plan_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/permission.{
  type Mode, type PlanAnswer, PlanApproved, PlanDenied, PlanOnly,
}
import gleam/option.{type Option, None, Some}

pub fn apply_plan_answer(answer: PlanAnswer) -> #(Mode, Option(String)) {
  case answer {
    PlanApproved(mode) -> #(mode, None)
    PlanDenied(message) -> #(PlanOnly, Some(message))
  }
}
```

The example applies a trusted `PlanAnswer` after consuming the committed answer for this exact plan. Persist the transition in the same transaction as consumption. A missing or stale answer cannot switch modes. A denial keeps the run in planning and returns permitted feedback. An approved mode affects later proposals. It grants no authority to execute a step in the plan.

### Save a one-time or standing approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/approval.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/decision.{
  type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
  save_approval, set_standing_rule_scope,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn approve_run(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed)
  |> set_standing_rule_scope(ThisRun)
  |> save_approval(runtime, by: lead)
}

pub fn approve_once(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed) |> save_approval(runtime, by: lead)
}
```

Hold the active marker lock through the protected transaction. If use locks first, withdrawal waits for that transaction to finish. If withdrawal locks first and commits, the waiting lookup cannot reuse its earlier snapshot. After a rollback the grant remains eligible for fresh checks. A failed transaction provides no permission to act.

### Check a standing grant against current arguments <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standing_match.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ToolDecision}
import dream_agent/decision.{
  type StandingCheck, type StandingRuleId, match_standing_rule,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn check_grant(
  current: ToolDecision,
  id: StandingRuleId,
  check: StandingCheck(transaction),
) -> Result(Bool, Error(AgentError)) {
  match_standing_rule(current, id, check)
}
```

### Hibernate a dedicated waiting worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/warm_worker.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/runtime.{
  type IdleDriver, type Runtime, type WaitingWorker, run_idle_worker,
}

pub fn wait_for_work(
  runtime: Runtime(services),
  worker: WaitingWorker,
  committed: session,
  driver: IdleDriver(session),
) -> Nil {
  run_idle_worker(runtime, worker, committed, driver)
}
```

Check [on-demand compaction support](https://platform.claude.com/docs/en/build-with-claude/compaction-on-demand) for the selected model before sending a separate summary request. Use the same system and tools. Supply the output token setting and response delivery explicitly. Anthropic rejects a reply format on this operation. Choose `RejectSchema` to report an incompatible request or `OmitSchemaForSummary` to leave the format out of this call alone. Normal turns keep the original format. Correlate the complete response with this exact authorized history before calling `parse_compaction`. For streamed delivery the harness assembles the response. Keep the original history if no signed summary arrives.

### Prepare an on-demand summary <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/request_summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{
  type CompactionRequest, type SummaryDelivery, type SummarySchema,
  serialize_compaction,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn request_summary(
  view: History,
  prepare: fn(List(Message)) -> ModelRequest,
  delivery: SummaryDelivery,
  schema: SummarySchema,
) -> Result(CompactionRequest, ProviderFailure) {
  serialize_compaction(view, prepare, delivery:, schema:)
}
```

Use [Anthropic context editing](https://platform.claude.com/docs/en/build-with-claude/context-editing) only on supported direct Messages requests. Use the ordinary request with both generic server flags off. Pass a typed policy to the editing serializer and send its returned header with the body. Leave the journal and accounting unchanged when the provider reports an edit.

Choose `InputTokens` or `ToolUses` with a positive count, or select `ProviderDefault` to delegate the trigger. Use `KeepRecent` with a positive count or `ProviderRetention` for the protected suffix. Set `ClearAtLeast` to require positive token savings or choose `NoMinimum`. Nonpositive counts return `InvalidRequest(UnsupportedContext)` before sending. Select `KeepInputs` or `ClearInputs` explicitly. Protect individual tools by their provider-facing names. Neither the names nor the policy grant permission to invoke tools.

### Protect a tool during clearing <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{
  type ClearingTrigger, type Continuation, type MinimumSavings, type ToolInputs,
  type ToolRetention, add_protected_tool, create_tool_clearing,
  serialize_edited_request,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelRequest}

pub fn edited_messages(
  input: ModelRequest,
  trigger: ClearingTrigger,
  keep: ToolRetention,
  savings: MinimumSavings,
  inputs: ToolInputs,
  protected: String,
) -> Result(Continuation, ProviderFailure) {
  let policy =
    create_tool_clearing(trigger, keep, savings, inputs)
    |> add_protected_tool(protected)
  serialize_edited_request(input, policy)
}
```

Create the summary in a separate request. Reload its authorized sources and pass the view to the continuation serializer. It rejects missing proof or replacement messages. A continuation after a signed summary requires both beta features.

### Clear results after a signed summary <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_continuation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/anthropic.{
  type Continuation, type ToolClearing, serialize_edited_continuation,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/history.{type History}
import dream_agent/message.{type Message}
import dream_agent/provider.{type ModelRequest}

pub fn edited_continuation(
  view: History,
  prepare: fn(List(Message)) -> ModelRequest,
  policy: ToolClearing,
) -> Result(Continuation, ProviderFailure) {
  serialize_edited_continuation(view, prepare, policy)
}
```

Configure each publisher with a positive duration and a mode. `FixedWindow` measures from acceptance. `SlidingWindow` moves the deadline on every duplicate. The exact deadline starts a new window. Use a fresh key for a distinct intentional event and preserve that key across attempts. Without a key extractor the proposed message ID supplies the key, so the trusted writer must reuse it across attempts of the same intent.

After verifying current publishing authority, call `agent_publish_in_window` from migration 64 in the protected transaction. Pass the exact duration in nanoseconds. PostgreSQL observes time at its native clock resolution and compares without rounding the duration. The returned ID identifies the accepted message. A duplicate adds no delivery or wake. Commit before returning the ID. Completion topics use the producing agent's pinned result path.

### Publish with a fixed or sliding window <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/windowed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type PublicationWriter, type WindowMode, create_publisher, save_publication,
}
import dream_agent/topic.{type MessageId, type Topic}
import dream_errors.{type Error}
import gleam/result.{try}
import gleam/time/duration.{type Duration}

pub fn submit_event(
  value: value,
  channel: Topic(value),
  writer: PublicationWriter(connection),
  actor: Principal,
  policy: WindowMode,
  window: Duration,
) -> Result(MessageId, Error(AgentError)) {
  use publisher <- try(create_publisher(writer, mode: policy, duration: window))
  save_publication(value, publisher, by: actor, to: channel)
}
```

Bind `MessageStore` to the authenticated connection. Recheck current access to each message in the query before joining private payloads. Resolve the exact codec or producing definition and validate the stored body before returning `Available(value)`. A removed payload leaves an authorized `MessageEvent` with `Removed`. An absent event is `None`. A storage failure is an error. A revoked reader must receive no private event. Collection reads preserve the authorized store order and reject the entire result on a scope mismatch.

Keep the immutable publication and its opaque data reference when removing the body. Invalidate any derived copies, including cached summaries and provider continuations, under the same application policy. Recovery must repeat the authorized read. Never reconstruct a removed body from a journal or routing key.

### Read authorized events after content removal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/message_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/topic.{
  type MessageEvent, type MessageId, type MessageStore, type Topic, load_message,
  load_messages,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_event(
  id: MessageId,
  channel: Topic(value),
  store: MessageStore(connection, value),
  reader: Principal,
) -> Result(Option(MessageEvent(value)), Error(AgentError)) {
  load_message(id, store, by: reader, from: channel)
}

pub fn read_events(
  channel: Topic(value),
  store: MessageStore(connection, value),
  reader: Principal,
) -> Result(List(MessageEvent(value)), Error(AgentError)) {
  load_messages(channel, store, by: reader)
}
```

Bind the trusted writer to one stable grant identifier. Verify the current owner, agent registration and exact change before calling `agent_apply_stand_in` from migration 39. Return only the change recorded in the transaction. Reconcile an uncertain write from audit evidence before resubmitting. Keep the key for later withdrawal. A key alone never authorizes use. Lock the live grant with `agent_require_stand_in` inside `run_stand_in` on every protected operation, including after a restart.

### Record owner consent and its withdrawal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_records.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type StandInKey}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type StandInWriter, save_stand_in_grant, save_stand_in_withdrawal,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn grant_consent(
  binding: AgentBinding(services, input, output),
  writer: StandInWriter(connection),
  owner: Principal,
  expiry: Timestamp,
) -> Result(StandInKey, Error(AgentError)) {
  save_stand_in_grant(binding, writer, by: owner, until: expiry)
}

pub fn withdraw_consent(
  grant: StandInKey,
  writer: StandInWriter(connection),
  owner: Principal,
) -> Result(Nil, Error(AgentError)) {
  save_stand_in_withdrawal(grant, writer, by: owner)
}
```

### Identify a delegate for one run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_actor.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor, type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type StandInKey}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{create_stand_in_actor}
import dream_errors.{type Error}

pub fn identify_delegate(
  binding: AgentBinding(services, input, output),
  owner: Principal,
  key: StandInKey,
) -> Result(Actor, Error(AgentError)) {
  create_stand_in_actor(binding, owner, key)
}
```

Pass the authenticated owner on each run. The actor carries identity only. Check live consent with `run_stand_in` in the same transaction as the operation.

### Prepare input for a registered subscriber <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding, add_subscription}
import dream_agent/config.{
  type Pin, type Registry, type StoredInput, find_subscribers,
  serialize_delivery,
}
import dream_agent/error.{type AgentError}
import dream_agent/topic.{type Publication, type Topic, NamedSource}
import dream_errors.{type Error}

pub fn listen(
  binding: AgentBinding(services, input, output),
  channel: Topic(input),
) -> AgentBinding(services, input, output) {
  add_subscription(binding, to: channel)
}

pub fn recipients(
  message: Publication,
  registry: Registry(services),
) -> List(Pin) {
  find_subscribers(NamedSource(message.name, message.version), registry)
}

pub fn prepare_delivery(
  message: Publication,
  pin: Pin,
  registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  serialize_delivery(message, to: pin, using: registry)
}
```

Attach subscriptions to the finished binding before registration. Active pins appear once per source. Historical pins can restore existing runs without creating new deliveries. Use the producer reference to find completion listeners. Resolve the producing run under its original registered codec. Named publications must match the registered topic and version. Authorize recipients before accepting work and persist delivery with the publication. A prepared input alone does not start a run.

### Store and dispatch a scheduled occurrence

Apply migration 65 before using scheduled delivery. Bind the connection to the authenticated organization and call `agent_plan_tick` with the stable schedule reference, planned UTC instant, named topic, codec version and a fresh timer ID. Reuse the returned timer ID after a restart. A competing planner for the same occurrence receives the stored identity.

Recover pending work from `agent_schedule_ticks` where `fired_at` is null. In the transaction that calls `agent_fire_tick`, the trusted adapter must check the active definition and lock current start authority. Pass only authorized subscribers. Pass an empty array for an explicit skip. A failed lookup must abort the transaction. The timer identifies the source without impersonating a person.

The database checks the topic version and due time under lock. It commits the message, ordered deliveries, wake-ups and receipt together. Read the original message ID after a lost response. A skipped occurrence has a recorded firing time and no message. The schedule key is independent of the ordinary publication window.

### Remove a private body without losing its event

Apply migration 66. Inside an authorized organization transaction, insert private bytes into `agent_content_bodies` with a fresh reference. Store that reference in the event's payload field or the message's data reference. Add every direct derivation to `agent_content_sources` before committing. An existing external payload is not automatically imported. Keep private text out of keys and audit labels.

When the harness authorizes removal, delete the scoped body. PostgreSQL records a marker in `agent_content_removals` in the same transaction. A rolled back delete leaves no marker. Use both organization and reference in joins. A missing body without a verified marker is inconclusive. Never infer permission from the presence of a record.

Event positions and source links survive. A source marker does not erase separate summaries, caches, provider state or external copies. Check source access and removal before reusing derived material. Restore current markers before serving recovered history.

### Recheck recovered work before advancing

After migration 67, pass the exact original admission and fresh transaction evidence to `agent_lock_claimed_work`. The trusted driver holds the live reservation and verifies current permissions and session eligibility. Bind the new check to this transaction and the generation returned by the original claim. The database locks the tree, run and matching claimed wake-up. A prior commit alone never confers authority.

Read the stored driver from the locked run. For manual work, report readiness and leave the next step to the caller. For automatic work, retain the locks through the corresponding protected transition. Continue to check ownership at dispatch and completion. A failed recheck leaves the original receipt available for reconciliation.

### Check current delegated consent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_stand_in.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type StandIn, type StandInReader, load_stand_in}
import dream_errors.{type Error}

pub fn check_consent(
  binding: AgentBinding(services, input, output),
  reader: StandInReader(connection),
  owner: Principal,
) -> Result(StandIn, Error(AgentError)) {
  load_stand_in(binding, reader, by: owner)
}
```

Bind the trusted reader to the original grant ID. Authenticate the caller, check permission and resolve the current owner in the same scoped transaction. Read the database time after locking the grant. Return no record for absent or forbidden reads. Preserve storage failures as errors. The returned snapshot cannot replace the live consent check at dispatch.

### Attribute outward stand-in replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/attributed_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Actor}
import dream_agent/disclosure.{
  type Attributed, type DelegatedWriter, create_attributed_output,
  create_delegated_writer,
}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type PublicationWriter}
import dream_errors.{type Error}

pub fn project_reply(
  checked: value,
  actor: Actor,
) -> Result(Attributed(value), Error(AgentError)) {
  create_attributed_output(checked, by: actor)
}

pub fn attributed_writer(
  store: DelegatedWriter(connection),
) -> PublicationWriter(DelegatedWriter(connection)) {
  create_delegated_writer(store)
}
```

Pass checked content and the authenticated stand-in actor to the projection. HTTP and agent-to-agent adapters carry the AI mark, responsible agent and scoped person identity together. The application controls the display and resolves names for authorized recipients. Keep roles, grant IDs and private helper paths out of the response.

Supply the adapted writer to `create_publisher` and use `save_publication`. Verify live consent and publisher rights in the trusted write transaction. Store the attribution with the message identity, separate from the removable body. Keep the original attribution when recognizing a duplicate.

### Read a private event body under current authority <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/event_content.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type ContentRef, type ContentStore, type Entry, load_content,
}
import dream_agent/replay.{type Content}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_content(
  entry: Entry(ContentRef),
  store: ContentStore(connection, value),
  reader: Principal,
) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
  load_content(entry, store, by: reader)
}
```

Keep only a scoped reference in durable metadata. Authenticate the principal and check the audience, visibility and every source in the store query. For a forbidden reader, return a denial independent of whether the event exists. An authorized miss is `Ok(None)`. A confirmed removal returns the original event with `Removed`. Treat unexplained missing bytes as a store failure. Recheck public text before delivery.

### Preserve one intention across dispatch attempts

With migration 68, use `agent_start_action_attempt` for a new tracked dispatch. After checking current permission, reviewed details, business preconditions and budget, supply the stable action reference, exact revision, scoped content reference and a new attempt ID. The database commits the journal start, dispatch and attempt relationship together. Earlier dispatches remain historical facts without invented attempt IDs.

After uncertain execution, query status by the original action reference. A later attempt at the same intention retains that reference across provider calls and runs. A separate intentional refund has its own action reference even for an identical amount. Keep the attempt identity separate from provider call IDs and destination duplicate handling. The destination must independently check current business preconditions when applying the change.

### Deliver a pinned completion to a typed listener <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/completion_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  type Branch, type Registry, type StoredInput, type StoredOutput,
  serialize_completion,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn prepare_completion(
  output: StoredOutput,
  source: Branch(services, input, result),
  target: Branch(services, result, final),
  registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  serialize_completion(output, from: source, to: target, using: registry)
}
```

Use a verified completion from an authorized run. Match its original producing definition, including a retained historical version, and the current subscribed binding before decoding. Only the active recipient can accept a new delivery. Persist the authorized admission with the originating event.

## Recover a snapshot without restoring removed content

Apply migration 69 before reopening reads or starting workers. Keep the restored database isolated. For each organization, use an independent, current removal ledger. Call `agent_restore_removal` for each marker, including references absent from the snapshot. Keep the original removal time in the independent ledger. Replaying a deletion of restored bytes records the local deletion time.

In the same scoped read that checks reader access, require `agent_content_available` for every private reference. This checks the body and all recorded sources. Withhold material with incomplete provenance. Invalidate affected external caches, indexes and provider state before serving. A confirmed removal maps to `Removed` for an authorized reader. For a required input use `MissingBody` so recovery reports `ContentRemoved`. An unexplained absence needs investigation.

Compare each run with its independent ordered step history using `agent_check_restored_history`. Reconcile any gap before resuming. Keep known effects finished even when their receipt bodies were removed. Only call `agent_prune_checkpoint` for a disposable checkpoint derived directly from that run's journal after verifying reconstruction without it. The command rechecks the journal and source links in the deletion transaction. Retain the checkpoint on failure.

## Record a destination observation

Apply migration 70. The trusted adapter verifies the destination and maps its source and observation identifiers to stable references. Reuse the original observation time and private references on replay. Write the fact and any receipt through the scoped content store. Call `agent_save_action_evidence` in the same transaction. Supply an attempt only when the correlation is known.

The same observation returns its first evidence reference even when another run discovers it. A conflicting fact, receipt, action, revision or observation time fails. Distinct sources can use the same local identifier. Removal leaves the evidence and its original attribution intact. Check current reader permissions and all sources before resolving private content. The evaluator decides how the evidence affects the goal.

## Inspect a changed approval

Apply migration 71. After checking current access, use `agent_load_approval_history` with the organization and decision ID. Each position returns its recorded fact and the requested and effective details references. A refused submission may name a previous revision. Resolve its requested details only when that revision was recorded for the reviewed version of this decision. An unverified request and a legacy record without a snapshot supply no such binding.

Authorize each content read separately. Keep the original revision and refusal visible to authorized readers after content removal. Never transfer authority to the replacement action by reading a historical approval.

## Save a judgment across runs

Apply migration 72. In one transaction save the scoped goal version with its owner, evaluator and requirements. Link each contributing run to that version using its original goal reference. Keep each session and journal independent.

Authenticate the evaluator and check the scope and provenance of each evidence reference. Evidence can come from an authorized external source. Save a new assessment, its contributing run links and its requirement results in one transaction. Store the basis separately from the evidence for the whole goal and each requirement. A later assessment gets its own identity. Preserve the earlier judgment for historical reads.

An unchecked requirement remains `NotAssessed`. A checked requirement with inconclusive evidence is `Unknown`. The evaluator supplies the overall judgment independently of execution status.

## Serialize approval with role changes

Use `agent_lock_decision` in the answer transaction. Resolve the authenticated reviewer and lock the current authority source through the save. Check permission to answer and approve the exact action. Bind the proof to this transaction, respondent, submitted answer and effective version. A role copied from the displayed screen cannot establish current authority.

Supply `allow` when the current version must be confirmed. Use `allow_prior_view` only when policy accepts an older recorded view of the unchanged revision. Neither choice overrides a lost role, changed assignment, modified action or denial. Commit refusal history before returning a refusal to the caller. See the competing PostgreSQL transactions in `scripts/check-storage.py` and the example authority source in `test/sql/authority_fixture.sql`.

## Check a changed approval

Apply migration 73. Under current authority locks, resolve the exact approved decision and event, then compare the effective tool, its version, the target, validated arguments and business preconditions with the stored details. Assign a fresh revision and immutable details reference for an edit or hook rewrite. Reject unavailable details, failed assignments and reused revisions.

Call `agent_check_approval_revision` with the verified binding. For a changed revision choose `fresh_review` to obtain a new decision on those details or `resubmit` to return the proposal for another submission. Neither route permits dispatch. An explicit approval of an edit belongs to the replacement revision. Preserve the old receipt. A `same_revision` result only confirms a match. Recheck live permission, applicable grants and the current lease at dispatch. The destination still enforces its own preconditions.

## Resolve a review policy under live authority

Register each version with `add_review_policy`. Resolve the required identity from the trusted rule. Lock the decision and the applicable authority facts before calling `run_review_policy`. The callback reads the supplied scoped snapshot and returns evidence or `ReviewPending`. Coordination and notifications stay in the harness.

### Register a policy and check its current version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type ReviewPolicyRef}
import dream_agent/config.{
  type Config, type Registry, add_review_policy, run_review_policy,
}
import dream_agent/error.{type AgentError}
import dream_agent/review.{
  type AuthorityVersion, type ReviewCheck, type ReviewContext,
  create_review_policy,
}
import dream_errors.{type Error}

pub fn register(
  config: Config(services),
  reference: ReviewPolicyRef,
  check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
) -> Config(services) {
  config |> add_review_policy(create_review_policy(reference, check:))
}

pub fn evaluate(
  registry: Registry(services),
  requirement: ReviewPolicyRef,
  context: ReviewContext,
  current: AuthorityVersion,
  services: services,
) -> Result(ReviewCheck, Error(AgentError)) {
  run_review_policy(
    requirement,
    context,
    current:,
    using: registry,
    with: services,
  )
}
```

An unavailable policy, failed check or stale authority version cannot approve an action. Keep the wait open. Recheck the authoritative version atomically at save and dispatch. Verify that the evidence supports the required disposition and exact revision before writing anything.

## Dispatch a reviewed action

After migration 74, the trusted writer locks the current worker, decision and applicable authority sources. Check the effective proposal against the approved details, live permissions, review requirements, budget and any delegation. Bind the verdict and its evidence reference to the exact `agent_approved_dispatch` and transaction. Call `agent_start_approved_attempt` in that transaction. Treat every failure as no admission. Never accept the authority proof from an incoming request.

Dispatch only after commit. Supply the stable action reference for duplicate protection and the business precondition separately. The integration must apply the write conditionally at the destination. Report rejection when the destination has changed since review. A matching generation or prior approval says nothing about the current business version.

## Recheck a named policy before dispatch

Apply migration 75 and update named-policy writers together. Resolve the registered policy under current authority at decision save. Verify the authenticated respondent, delegation path and requested disposition. Keep evidence references tied to their reviewed version and exact action. Commit refusals as well as accepted answers through `agent_save_answer`.

For an approved named review use `agent_start_policy_attempt`. In the dispatch transaction independently check the acting principal and the original respondent. Validate the original evidence with the registered policy and the current authority source. A changed policy, substituted delegate, stale version or unavailable check means no dispatch. The review proof must cover every applicable requirement. Only the trusted adapter can establish that the evidence remains valid.

Store the fresh authority reference in `agent_dispatch_reviews` alongside the original evidence. Keep the separate tool authorization in `agent_dispatch_approvals`. Grant the trusted writer access to both tables when installing the migration. Never use a role-only path to resume an unresolved policy.

## Read an authorized collection of skills

Bind a `SkillLoader` to a trusted snapshot. Its reader resolves the requested folder under current access and returns authorized `SKILL.md` documents with their own resource maps. Do not follow untrusted paths outside the authorized source. Its YAML decoder returns a mapping or a safe error. The library preserves field values and reports missing or non-text metadata.

### Load an authorized skill catalogue <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_catalogue.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillEntry, type SkillLoader, load_skills}
import dream_errors.{type Error}

pub fn read_catalogue(
  folder: String,
  loader: SkillLoader(snapshot),
) -> Result(List(SkillEntry), Error(AgentError)) {
  load_skills(folder:, using: loader)
}
```

Keep the source identity with every entry. Resolve repeated names before building a lookup table and validate content and metadata before publication. Recheck access before serving a skill. A header cannot grant access to an operation.

## Recover a publication stage

Use migration 76 for a named topic in a registered workflow. Under current permissions, pin the definition and store the complete protected plan including the encoded message, routing metadata and explicit duplicate policy. Use a stable plan reference for this exact request. Keep the original stage input accessible separately. Call `agent_start_publication_stage` and commit before delivery.

In a fresh transaction lock the current owner and authority. Resolve the authorized publisher and recipients against active registrations. Verify the stored plan and every supplied message field before calling `agent_finish_publication_stage`. The trusted writer supplies the transaction ID and authority evidence. Database identity alone cannot establish a grant. The function writes the accepted message reference, ordered deliveries and workflow completion together. A business duplicate can refer to a previously accepted message. The result always references the original stage input.

On acknowledgement loss, read `agent_stage_messages` with its step under current permissions. A finished step never publishes again, even after its duplicate window closes. Missing content requires reconciliation. Grant scoped step writers read access to both new tables for the completion guard and allow only the trusted publisher to insert records.

### Bind a gVisor engine to a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/container_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/sandbox.{
  type ContainerProfile, type JobTransport, type Mount, type Scope,
  container_sandbox, start_session,
}

pub fn start_container(
  engine: JobTransport(port, ContainerProfile(controls), operation, output),
  port: port,
  image: String,
  mounts: List(Mount),
  controls: controls,
  scope: Scope,
) {
  container_sandbox(
    engine,
    port,
    image: image,
    mounts: mounts,
    controls: controls,
  )
  |> start_session(scope: scope)
}
```

Use `container_sandbox` with a trusted engine port. It selects gVisor and a read-only root. Pass the authorized source and guest destination for each `Mount` and choose `ReadOnly` or `Writable` explicitly. Pass comparable control data for network and execution settings. Keep credentials in the engine adapter.

Build a `JobTransport` with the existing `RemoteTransport` constructor. The port can be a local engine client. Reserve an identity for the run, resolve the image and mount sources under current authority, and create the isolated container before running any user command. Return the actual inspected profile. The library compares the entire profile on open, dispatch and release. A missing runtime or unsupported policy must fail the request. Never substitute host execution.

On cancellation the session interrupts its operation worker and closes the originally reserved job. The engine must cancel external work, verify removal of the container and mounts, and report any uncertainty. Reconcile partial creation inside the open callback. Reconcile external effects independently. Tests use a recorded port. Installing the package does not provision a container engine.

### Select the isolation port on the execution host <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/host_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type SandboxFailure}
import dream_agent/sandbox.{
  type HostProfile, type HostSystem, type JobTransport, type Scope, os_sandbox,
  start_session,
}

pub fn start_host(
  engine: JobTransport(port, HostProfile(controls), operation, output),
  port: port,
  identify: fn(port) -> Result(HostSystem, SandboxFailure),
  workspace: String,
  writable: List(String),
  controls: controls,
  scope: Scope,
) {
  os_sandbox(engine, port, identify:, workspace:, writable:, controls:)
  |> start_session(scope: scope)
}
```

The trusted host port identifies the execution system and enforces the requested workspace, writable paths and controls. Linux requires bubblewrap and macOS requires Seatbelt. Return an error if the backend is unavailable. Report the effective profile from the running job so the session can reject substitutions. The port must stop descendants and release the workspace on teardown.

### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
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
```

Use a named topic and select the organizations explicitly. Only a timed schedule can enter the registry. The final UTC time is checked by `validate_config`. Read `get_schedules` from the trusted dispatcher. Load current organizations for each tick and keep lookup failures distinct from empty results. Build with the stored planned time and message identity. Check current start authority when committing the tick. Registration starts no timers.

### Request a named publication <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_count.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_publication, agent, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import dream_agent/topic.{type Topic}

pub fn publish_count(
  provider: Model,
  counts: Topic(Int),
) -> Agent(services, String, Int) {
  agent(name: "counter")
  |> model(provider)
  |> output(integer_schema())
  |> add_publication(to: counts)
}
```

Use a named topic with the same type as the current value. A publication can start from the input, follow a model result or sit between children. The next stage receives the original typed value. Completion topics belong to their producing runs.

On `NeedPublication`, keep the request private. Resolve the authorized registration and stable execution position. Read any prior receipt before building a candidate. For new work give `PublicationWork.build` the stable message ID from the protected plan. Recheck the exact encoded fields and current publisher and recipient authority. Commit through the publication journal before replying with the accepted ID. A duplicate can resolve to an earlier ID. Failure must not advance the next stage.

Use the same authenticated harness for the reply and the original request. The local branch check correlates replies. Only the trusted writer can establish that the message committed. Persist the receipt separately from the in-memory builder and restore under the original pinned definition.

### Commit a registered publication <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance_publication.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/topic.{type MessageId}
import dream_agent/turn.{type PublicationWork, type State}
import dream_agent/workflow.{type StepKey, type Workflow, run_publication_step}
import dream_errors.{type Error}

pub fn advance_publication(
  state: State(services, output),
  flow: Workflow(services),
  save: fn(Parent, StepKey, PublicationWork) ->
    Result(MessageId, Error(AgentError)),
) {
  run_publication_step(state, flow, save:)
}
```

Use `run_publication_step` for a registered state. It checks the run identity and original parent contract before passing work to the trusted writer. The writer reconciles the stored plan and receipt, checks publisher and subscriber permissions, and commits the protected message and original stage result in one transaction. Return only the accepted message identity.

### Recover each assigned outcome <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type BranchReport, type Workflow, run_agent_reports}
import dream_errors.{type Error}

pub fn check_reports(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  run_agent_reports(flow, key: "checks", agents:, input: draft)
}
```

Use `run_agent_reports` when the harness needs every assigned outcome. Keep a distinct journal key for each group and keep reports private. A recorded failure remains in position while unfinished siblings run. A substituted result, missing evidence or revoked access fails the operation. Use `run_required_agents` when a failure must stop the group.

### Verify container teardown

Inspect the original container and every mounted workspace after closing the job. The recorded engine fixture keeps this inventory outside the command worker. Cancellation and disconnection exercise successful cleanup. A refused close leaves the fixture resources outstanding for reconciliation. Run corresponding checks against the enforcing engine in your deployment before trusting the backend.

### Exercise Linux cancellation

The Linux CI probe confirms a descendant holds a workspace lock, cancels the isolated namespace through its pinned process descriptor and verifies the lock becomes available while the control pipe stays open. This tests the fixed fixture on the real host. Keep the same teardown guarantee when binding a trusted job adapter.

### Require an explicit success policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/partial_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/subagent.{type Parent}
import dream_agent/workflow.{
  type GroupStop, type RequiredGroup, type SuccessPolicy, type Workflow,
  run_partial_agents,
}
import dream_errors.{type Error}

pub fn partial_agents(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
  policy: SuccessPolicy,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  run_partial_agents(
    flow,
    key: "checks",
    agents:,
    input: draft,
    require: policy,
    stop:,
  )
}
```

Choose `AtLeast(count)` for a positive minimum within the group or `BestEffort` when all branches may fail. Store the complete plan including each partial position. A changed policy must fail recovery at the original key. Join unfinished siblings even when the minimum has been reached. Preserve failures privately and return successful results in assignment order. The driver asks the trusted stop writer to close an impossible group before scheduling or on return. During live work the scheduler must also check feasibility at each failure and fence new admissions under the tree lock.

### Read a checked slot count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/agent_capacity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/limit.{type Shape, get_agent_capacity}

pub fn get_slots(shape: Shape) -> Int {
  get_agent_capacity(shape.concurrent_agents)
}
```

Tree capacity must be positive. Omit the override to inherit the configured count. Store the checked count as a JSON number and revalidate it when loading a run. The counting mode remains independent.

## Recovering a subscriber run

Use migration 78 for ordered topic deliveries. In a protected runtime transaction resolve and lock the subscriber's subject mapping or allocate a fresh session for a message without a subject. Bind the pending delivery to that session. Verify the active subscription, actor, definition and current permissions through commit. Supply those checked facts to `agent_start_delivery`. The database checks the exact delivery and session. It cannot authenticate an assertion from an untrusted caller.

A busy session or an earlier unprocessed input in the applicable order leaves the wake ready and returns SQL NULL. On success the original wake records its binding. A separate ready wake names the subscriber run. A lost acknowledgement can be reconciled with the same delivery and session under current authorization. The original run ID is returned even when the proposed run ID changes. Claim the runnable wake separately through `agent_claim_eligible_work` with current capacity and authority. A binding is never permission to perform a tool effect.

## Checking the macOS host

On macOS run `escript scripts/check-seatbelt.escript` for workspace access and `python3 scripts/check-seatbelt-cleanup.py` for socket denial and cancellation. Use an Apple C compiler and its matching SDK. The fixed program checks that it cannot bind a local TCP socket. Its child holds a file lock through the cancellation request. The host verifies termination and reacquires the lock before cleanup. A missing Seatbelt executable fails the check. A host port must independently verify cleanup of its own jobs, including descendants outside the initial process group.

## Working inside a sandbox

Pass a `WorkspaceAccess` function to `create_shell_tool` and `create_file_tools`. Resolve the live sandbox session from the trusted call and services. The session checks the run and organization before authorization. The backend receives a `WorkspaceRequest` with the original call and typed operation. Enforce the exact command, path, link resolution, current authority and business preconditions when applying it. Return only model-safe text. Reconcile uncertain effects before considering another attempt.

Give each isolated helper its own worktree and session. Mount only authorized paths. Keep the original checkout and Git metadata outside the writable area. On macOS run `python3 scripts/check-worktree.py` for a fixed shell check in a disposable repository, including denied writes, cancellation and cleanup. A Git worktree alone offers no access control.

### Bind tools to a sandbox session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workspace_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/sandbox.{
  type WorkspaceAccess, create_file_tools, create_shell_tool,
}
import dream_agent/tool.{type Tool}

pub fn workspace_tools(
  access: WorkspaceAccess(services),
) -> List(Tool(services)) {
  [create_shell_tool(access), ..create_file_tools(access)]
}
```

Migration 80 distinguishes external publications from messages caused by a run. Only an external publication starts a fresh root. For a run origin use `agent_start_delivery(request, claim)` with the current publishing tree generation. The runtime needs read access to the publication organization, ID, status and causal run. Verify the publisher and subscriber under current policy. The publisher can already be finished. Its subscriber inherits the original tree, actor, depth plus one and budget references. Check the recorded wake disposition after SQL NULL. A temporary capacity conflict leaves it ready. A depth refusal records `depth_limit` on the wake and processing history and creates no child.

## Charging a message tree

Use `MessageCap` with `CountPublications` or `CountDeliveries` and a positive value from `create_message_count`. Use `NoPublications` to block new publications or `NoDeliveries` to block fan-out while allowing a publication without recipients. Store `message_caps_to_json(tree_budget)` as the `message_caps` field on the root limits. Each constraint applies independently.

Migration 81 charges accepted work in the publishing tree under its shared lock. Check current authority and ownership in the publication transaction. Duplicate reuse consumes no additional slots. A new publication that would exceed any cap returns SQL NULL and records a refused message and its reason in `agent_message_refusals`. Commit the refusal before reporting `MessageLimit`. The refusal creates no delivery or wake, consumes no slots and does not move the duplicate window. A refused workflow stage has no successful completion. Recover its refusal by proposed message ID. Keep temporary capacity waits separate.

### Budget publications and deliveries independently <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/message_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{create_message_count}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Budget, CountDeliveries, CountPublications, MessageCap, add_cap,
  create_budget, get_message_count,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn message_budget(
  publications: Int,
  deliveries: Int,
) -> Result(Budget, Error(AgentError)) {
  use messages <- try(create_message_count(publications))
  use recipients <- try(create_message_count(deliveries))
  create_budget(MessageCap(CountPublications(messages)))
  |> add_cap(MessageCap(CountDeliveries(recipients)))
  |> Ok
}

pub fn checked_count(count: Int) -> Result(Int, Error(AgentError)) {
  use slots <- try(create_message_count(count))
  Ok(get_message_count(slots))
}
```

### Encode the tree message caps <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stored_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/limit.{type Budget, message_caps_to_json}
import gleam/json.{to_string}

pub fn stored_messages(budget: Budget) -> String {
  to_string(message_caps_to_json(budget))
}
```

## Resolve topic subjects

Use migration 82 and `agent_resolve_delivery_session` before starting an unbound ordered delivery. The trusted dispatcher supplies the organization, delivery ID, fresh candidate session ID, creator, requested input order, current transaction ID, authority reference and permission result. Keep the subscription and session access checks valid through commit. Grant the dispatcher insert access to session inputs and read and insert access to subject mappings. Commit resolution before claiming the tree, then recheck current access at startup.

The stored delivery identifies the subscriber and subject. Concurrent first messages for the same organization, subscriber and subject share one session. A message without a subject creates a fresh session. Replaying a bound delivery returns the original session ID. Only creation uses the requested order, with shared order when omitted. Continued sessions keep their order and active speaker. Binding records the original source exactly once. Use the returned ID when checking eligibility for dispatch.

## Recover delivery startup

After the delivery binding commits, reserve capacity, verify current eligibility and claim the delivery run with `agent_claim_eligible_work`. Commit the claim. Under current permissions call `agent_resume_delivery` with the organization, delivery, bound run, worker, claimed generation, expected version and next version. Migration 83 requires a matching committed receipt and consumes the wake as the subscriber moves from ready to running. Grant the runtime read and insert access to retired versions and insert access to wait history for the version transition. Supply the resolved root limits at binding so startup can check tree capacity.

After takeover, claim the same queued work under the new generation. Reconcile an uncertain commit against the binding, wake and run version before dispatch. A consumed wake and advanced run mean startup committed. Resume from the journal and reconcile outstanding actions. A duplicate notification grants no authority.

## Publish a terminal result

For a checked result on `get_completion_topic(binding)`, use migration 84 and `agent_complete_with_topic` in the terminal transaction. Verify the stored output against the producing binding, authorize each subscriber with `serialize_completion` and hold permissions through commit. Provide the terminal finish, expected and next versions, feed ID, fresh event ID, provenance, ordered delivery plan and current transaction authority. The operation appends its own diagnostic completion event without the result body. Keep public content on the separate checked path.

To recover, read `agent_completion_topics` under current permissions by organization and run. Its event ID identifies both the feed entry and publication. Use the publisher reference and definition version to recover the typed output. Check publication status before delivery. A message cap refusal leaves the terminal execution recorded and creates no deliveries. A completed execution alone says nothing about goal achievement. Grant named publishers read access to completion identities to exclude them from duplicate lookup. Only a trusted terminal writer needs insert access.

## Trace topic messages

Use `PublishMessage(message)` and `DeliverMessage(message, delivery)` with authorized identifiers in `run_span`. Both carry `messaging.message.id`. The process span also carries `dream_agent.delivery.id`. These operations suppress content even with checked capture enabled. Propagate permitted context through the harness. For independent workers correlate spans by the shared ID in the authorized organization.

Migration 85 writes `message.publication` and `message.delivery` events in the originating transaction. Grant scoped writers audit insert and run path read access. Apply current reader and audience checks in the store query before exporting metadata. Join the publication target to the delivery's message ID and the delivery target to its delivery ID within the same organization. The started event links the subscriber run. The actor field identifies the operational source. It confers no authority.

## Check siblings while saving an assignment

Call `stop_failed_agents` in the trusted runner's save transaction after recording a failed assignment. Use `AllRequired` for `run_required_agents` or `PartialSuccess(policy)` for `run_partial_agents`. Bind the journal loader and stop writer to that same transaction under the tree lock. Match the original group key, input, pins, ordered targets and success rule. The check never schedules work.

For an impossible group, close admission and record sibling cancellation with `agent_stop_required_group` before commit. Roll back the report on uncertainty. On recovery or join, check the committed closure before repeating the write. For a reachable minimum or best effort leave admission open. Recheck admission and authority before each dispatch.

## Process an ordinary input once

After acceptance, use migration 86 and `agent_process_ordered_input` for ordinary inputs. Pass the organization, session, source, source item and intended disposition. Check current authority and readiness under lock. SQL NULL leaves the input pending behind earlier work in the session or its source. A replay returns the original receipt with `replayed=true`. Return the recorded result without applying the operation again.

Apply a fresh selection in the same transaction as its operation. Roll back both on failure. Read processing positions to reconstruct interleaving. Outbound feed positions are independent. Use the dedicated wake path for an answer that resolves a wait.

## Resume a combined feed

Use the organization and combined feed ID with the last committed position for replay. Both single and batched finishes allocate under the scoped feed lock. A child step sequence identifies its local origin and can repeat across siblings. Keep the event ID, run, session, local sequence, visibility, payload and provenance references with the committed position. Recheck the current audience and visibility in the reader query.

The storage test rolls back a provisional finish, then makes two siblings with local sequence one contend for the same feed. A single finish commits before a waiting batch. After restarting the private database, resuming beyond the first committed position returns only the second event to an authorized diagnostic reader.

## Discover a newly ready run

Migration 87 queues an ordinary run inserted as ready. The initial run version identifies the trigger, the run ID identifies the target and the tree identifies the ownership scope. Supply wake insert and read privileges to the trusted admitting writer. Let the trigger enqueue the start once. Topic starts retain their existing delivery identity.

Recheck the persisted driver and current eligibility before dispatch. A manual start only records availability. An automatic worker still needs capacity, permission and the current tree claim. Rediscover committed rows after reconnect even if no listener received the hint. Keep each timer, answer, child report, release and delivery trigger independent.

## Restore scheduled messages

For each checked schedule, bind the services and trusted `ScheduleClock` with `create_schedule_keeper`. Call `restore_timers` on startup and reconnect. Feed each stored timer to `handle_timer` when signalled. Preserve its original planned time, schedule, organization, timer ID and message ID. A late signal uses the planned time to construct the message. An early signal arms the original tick.

The loader must verify the pinned schedule and occurrence. Check current eligibility under lock in the commit adapter before calling `agent_fire_tick`. Recheck membership and permissions through commit. A removed organization produces `None` for a recorded skip. A loader error leaves the outcome unresolved. Inspect all timer results before releasing work. The host still owns timer delivery and planning the next occurrence.

## Reserve managed work capacity

Migration 88 offers a PostgreSQL implementation of the reservation operations behind `ClaimStore`. The trusted runtime chooses an eligible slot from the configured pool. Use a globally stable UUID for that resource, an independent fresh UUID for each reservation and the original trigger and target. Grant the runtime select, insert and update on `agent_capacity_reservations`. Keep that table private to the runtime.

Call `agent_reserve_slot` and commit before handing out the reservation. False means this slot is occupied. The work remains queued. Hold the same reservation through `agent_claim_reserved_work`. On a lost acknowledgement, lock the reservation row and inspect its claim transaction and matching work receipt before reuse. Use `agent_lock_reserved_work` with current eligibility for a recovered dispatch. Preserve the driver and the waiting caller's return condition. Release only the original reservation with `agent_release_slot` after a known miss, rollback or confirmed end of use. The allocator still determines which slots exist and when work may use them.

## Apply the persisted driver after admission

After discovery call `run_ready_work` with the target, a trusted `ClaimStore` and the automatic start adapter. Read the persisted driver with the committed receipt. For managed reservations use `agent_claim_reserved_work` and verify current authority and ownership with `agent_lock_reserved_work` in the startup transaction. A missed claim returns unused capacity. A full pool leaves work queued for rediscovery after a capacity signal.

Return `ManualClaim` to the explicit driver without starting a worker. A confirmed automatic start transfers the slot and receipt to that worker. Preserve both on `StartUnconfirmed` and reconcile durable state before release. A remote caller observes the original accepted version through `agent_observe_run` using its selected return condition. A capacity change does not alter that choice.

## Start an admitted automatic run

Use migration 89 and `agent_start_reserved_run(original, fresh, next_version)` inside the automatic start callback for an ordinary initial run. Supply the committed admission, fresh evidence of eligibility under current authority and a new version. The transaction checks the live reservation, worker, generation, run and trigger, then consumes that wake together with the transition to running. Start execution only after commit. If confirmation is lost, reconcile the stored version and disposition before acting.

A rolled-back claim leaves the original wake available. A rolled-back start leaves the committed claim intact. Keep manual runs with the caller. Use the dedicated transition for a delivery or decision.

## Recover abandoned wake claims

Read ready wakes and abandoned claims together under the same authorized snapshot. Include a claimed wake when a later generation owns the tree, or when its generation matches and the owner released the tree or the lease expired by the start of this statement. A live claim in the current generation stays with its worker. Consumed work and parked sessions without an eligible trigger stay dormant.

Commit the subscription before the first scan. Retain hints during discovery and repeat discovery after reconnect, capacity changes, release and expiry. Reconcile the original reservation and recheck the driver, authority, session eligibility and current generation before acting. Discovery never releases a slot or starts a run.

## Claim a manual step

Use migration 90 and `agent_claim_manual_step` inside the trusted advance transaction. Authenticate the caller, check current access, match the session, reconcile unfinished work and hold eligible capacity. Pass the current server and generation, the caller’s expected run version, a fresh version and the expected agent reference and definition version. Map a null result to `RunChanged`. Treat ownership loss separately. Journal admission and reserve any charges in that transaction. Wait for confirmed commit before dispatching the unit. Reconcile an uncertain commit before proceeding.

An initial manual start consumes its own start wake. A decision wake closes the waiting step and leaves the manual run ready for the caller. Only a new explicit command admits another unit. Even a worker that still owns the tree cannot reuse the previous run version.

## Recover queued session inputs

Keep answer wakes bound to the waiting run and step. A committed answer may resume that run while ordinary starts remain pending at their original acceptance positions. Do not send the answer to the next queued request.

After a handoff, reload the session’s active agent and stored order. For example, if one source owns positions 1 and 3 while another has already processed position 2 under per-source ordering, position 3 still waits for position 1. Redelivery of the first input returns its original acceptance. Processing history records 2, 1, 3 independently of the outbound feed.

## Recover an interrupted reservation

After reconnect, run the listener scan in a fresh transaction. A live claim remains with the current worker. An expired claim may become visible even when its slot is still reserved. Use the original reservation and work receipt to reconcile the worker. Confirm the resource is free before calling `agent_release_slot`. Preserve uncertain external effects for reconciliation.

On capacity return, scan again. Recheck current eligibility and reserve a fresh identity for the same trigger and target. A successful takeover advances ownership and preserves the earlier receipt. A manual target remains ready until its caller advances it.

## Observe a pause followed by completion

Pass the accepted run version and the caller’s choice to `agent_observe_run` on each authorized read. Suppose one server commits a pause and another resumes and completes the run before the caller receives a hint. From the original version, `OnPauseOrFinish` returns the pause and `OnFinish` returns the successful finish. The same choices apply on the original server and after reconnect. Recheck access separately before loading output.

## Check a missed signal under contention

After a missed hint, read the original trigger and target. If capacity is occupied, leave them pending. When two workers hold different slots for that target, only one can commit the claim. Return the losing reservation after a confirmed miss. Verify one receipt and a consumed wake under the winning generation. A separate parked tree without an eligible trigger keeps its original version and ownership state.

## Reconnect callers with pending inputs

Reconnect with the original accepted version and the return condition chosen for that request. A terminal failure or cancellation satisfies a completion wait. An earlier committed pause still satisfies a pause observer. An explicit resume starts a new observation from its own version. Recheck current authorization when reading each observation.

Waiting for a transition never processes pending session inputs. Two sources can supply the same item identifier independently. Keep the source reference with the item and retain the session’s ordering choice across restarts.

## Compare driver traces

Compare a tool request by its execution reference, position and actual work. Process-local reply handles belong to one state. A managed driver reloads the committed receipt and rebinds it to its own state. An explicit managed step and a monitored worker must agree on the admitted attempt.

At a committed wait, manual and automatic callers can observe the same facts while retaining their chosen drivers. A resolved manual wait remains ready for the next explicit command. Reload before advancing and handle a conflicting version without dispatch.

## Handle catalog changes before HTTP dispatch

If a modern tool catalog changes after queuing a listing or call, the HTTP router checks the revision at claim. A stale request consumes its wire ID and returns `ToolListChanged` to both callers before the adapter sends anything. Once claimed, preserve a tool call’s result even when the catalog changes. Discard a stale successful listing. On a shared wire the harness controls transmission. Check authority separately for each operation.

## Recover a group with different child definitions

Keep each output reader with its original position, agent reference and definition version. Rebuild those readers from the registered definitions on recovery. Check the entire plan and current access before interpreting a result. A reader failure remains a recovery error even if other branches satisfy the requested success count.

For example, consider two independent groups with the same outcomes. The first check produced a report and the second failed. Under `AllRequired`, fence the group and preserve the failure even when no other child is running. Under `PartialSuccess(AtLeast(1))`, return the first report and retain the failure in private history. Neither recovery invokes either child again. Keep each group’s own rule fixed through replay. When a group can no longer succeed, close it and cancel active siblings under the same tree lock used for admission. A competing admission that acquires the lock after closure must leave no child run or session.

## Connect the host clock to a runtime

After startup or reconnect, call `runtime.restore_schedules(name, clock)` with the original runtime name and trusted clock. Inspect each `ScheduleRecovery` in declaration order. A plan that fails to load has its own error. Other plans still report their individual timer results.

On a timer signal, pass the original tick to `runtime.handle_schedule_tick(tick, name, clock)`. Both calls locate the live runtime and use the services bound at boot. A stopped runtime returns `RuntimeNotFound`. A signal for an absent plan returns `UnknownSchedule`. Ambiguous registrations return `DuplicateSchedule` for that name before the clock reads or writes it. A restarted supervisor can recover the same occurrence under the original name.

Keep the clock private to the host. The live registration check cannot protect a write from a concurrent shutdown or a competing node. Verify the occurrence and current permissions under lock at commit. The host provides timer delivery and plans the next occurrence.

## Assemble skill folders and check tool declarations

Pass `create_skill_loader` an authorized snapshot, a folder listing, a file reader and a YAML decoder. Each `SkillFolder` carries its origin and a map from exact relative names to handles. Include the root `SKILL.md` and only resources cleared for text access. Use the returned loader with `load_skills`. A missing root document or a denied read fails the collection. Nested files called `SKILL.md` stay resources. The reader checks access and the snapshot on every read. Local, bundled and remote stores can supply different handle types.

After review, pass an entry and the current offer to `find_skill_tools`. The optional `allowed-tools` field uses the space-separated form in the Agent Skills specification. A missing field returns `None`. An empty declaration returns `Some([])`. A non-text value or resolver failure returns an error. The trusted resolver receives the entry and each complete declaration. Check the original version and reject any syntax or scope the handler cannot enforce. Never strip a qualifier to make a broader tool match.

Only current bindings whose stable references were selected can appear in the result. Preserve the original handler order. The harness still checks authority for each call, including its arguments and revision. No skill content executes while loading.

## Compose parallel checks

Use `workflow.add_parallel_stage` to append checks that accept the preceding output. Pair each binding with its definition. Their input and result types must agree, but each position can have its own codec. Choose `AllRequired`, `PartialSuccess(AtLeast(count))` or `PartialSuccess(BestEffort)`. The next stage receives a list of successes in declaration order. An invalid minimum fails during composition.

A standalone harness handles `NeedParallel`. Read the work with `workflow.get_parallel_stage`. Its list positions start at zero. Authorize the assignments and return one `BranchAnswer` per position, including failures, through the original request. Each answer identifies its index, agent and definition. Raise an uncertain infrastructure failure on the request itself. Keep raw arguments and child reports private.

For a managed stage call `workflow.run_parallel_stage` on the restored state. The original stage position is the assignment group key. The journal checks the complete ordered plan and current access. A finished branch is read with its original decoder. Missing content, a changed definition or an invalid result prevents recovery. Reaching a minimum does not abandon another child.

In the transaction saving a failed branch call `workflow.stop_failed_stage` with the original stage state and transaction-bound workflow. Use the same tree lock for authorization, closure, sibling cancellation and admission. Roll back on uncertainty. The join also checks the group on recovery. If outstanding work remains, the registered driver reports `WorkflowIncomplete`. Keep the state and consult the journal before advancing. The caller controls scheduling and any later attempt.

## Plan daily and recurring messages

Use `schedule.every(period)` as a pipe step with an explicit positive `Duration`. Either time setter can replace an earlier setting. Validate the final choice at registration. Match `plan.cadence` as `DailyAt(utc)` or `Every(period)`. This replaces the pre-release daily-only field `plan.utc`.

Supply the anchor to `get_next_occurrence(plan, after: anchor)`. A daily schedule selects the first matching UTC time strictly after that instant. An interval adds its exact duration. Supply the previous planned time for a fixed rate, or the previous completion time for a delay. The host chooses the initial anchor and handles missed occurrences.

Before calling `agent_plan_tick`, use `get_postgres_occurrence` with the same arguments. It returns `SchedulePrecisionLoss` if the period or resulting timestamp would lose precision in PostgreSQL. Propagate storage errors. Keep the stored planned instant and timer identity on recovery. A different clock can use its full supported precision.

## Map a worker over a list

When a planner produces a list, append `workflow.add_map_stage(worker, definition: codec)`. The worker accepts one item. A successful stage returns one output for each input, in the same order, even if the workers finish in a different order. Equal values have distinct positions. An empty list starts no children. A failed item fails the required group.

Use the same `NeedParallel` interface as for parallel checks. A local driver returns a `BranchAnswer` for each original position. A managed driver calls `run_parallel_stage` and uses `stop_failed_stage` in the failure transaction. Recovery compares the ordered inputs and the worker pin, reuses completed results and continues previously admitted children under current authority.

## Use one agent in different harnesses

Start with an agent and a local driver. The driver can call `create_state`, inspect `get_plan` and supply a checked reply without starting the runtime. To use the same definition as a child, register its binding and codecs. The admission transaction checks the parent, current tree claim and inherited budgets.

An external scheduler can supply an authorized publication to an existing subscriber. Resolve the subscribers, prepare the input with `serialize_delivery` and use `restore_state` for the admitted run. A subscription never grants permission. Leave the schedule registry empty when the host owns the clock. If the host chooses a Dream schedule, the resulting publication goes through the same delivery path.

## Keep the MCP tool list revision through selection

For a typed modern `tools/list` response, call `start_tool_catalog` with the captured revision, request ID and a `CatalogQuery`. Select once on the returned `CatalogRequest` and release its monitor on completion or abandonment. It uses the same router as `start_tool_list`. A malformed envelope, missing name or invalid input schema shape fails the response. A successful `ToolCatalog` keeps the request revision, ordered offers and private response metadata. Pass that revision to `start_tool_call` after review. A change notification can invalidate a reply even while the caller is waiting to inspect it.

Treat each `ToolOffer` as untrusted evidence. Its name, object input schema and remaining metadata do not establish that a tool is safe. Resolve the full supported schema, transport requirements and caller permissions before offering or invoking a tool. Never generate an authorization grant from an annotation.

Bind the query to an opaque local reference for the current authorization context. Rotate the reference when credentials or access change. Keep every response in its original audience, even if the peer labels it public. The reference stays local. Retain the original `ttlMs`, `cacheScope` and any `nextCursor` as private evidence.

The harness owns storage. Before reuse, call `is_catalog_fresh` with the current revision from `load_tool_revision`, the intended query and the monotonic time since transport receipt. Include time in the mailbox. If receipt time is unknown, fetch again. A positive whole number of milliseconds expires at the exact boundary. Zero, negative and fractional hints permit use of the current response only. A changed revision, audience or request invalidates reuse. Multi-round requests containing `inputResponses` or `requestState` are never reusable.

A `Some` continuation means this page may be incomplete. To request the next page call `start_next_catalog` with that continuation, a new ID and the current audience reference. The original connection and parameters travel with the opaque cursor. Each page has its own lifetime. A scope change is an invalid packet. No background request runs. A terminal page has no continuation. Even a complete traversal need not be a consistent snapshot.

## Count votes from the journal

Use `workflow.add_vote_stage` with `Voters(first, others)`. Each member pairs a binding with its definition. All receive the same input and return a typed `Ballot(choice, reason)`. Store the original encoded result in the private child journal. The reason is evidence and does not affect the count. Supply the veto choices and tie result explicitly. The first committed veto wins immediately. Otherwise all voters must finish. A unique highest count wins and equal top counts return the tie choice.

A local harness reads the original positions with `get_parallel_stage` and supplies `BranchAnswer` values in durable commit order. A partial list requires a veto. Repeating a position is invalid. Ordinary parallel checks and mapped stages still require input order.

For a managed vote, bind the workflow loader and `VoteOrder` reader to the same authorized snapshot. Keep progress in the original panel order. The commit list carries every recorded child ID exactly once in the order in which results committed. At each ballot save, serialize the append under the tree lock and call `load_vote_stage` to observe the result without scheduling. Atomically close new admissions when a decision is reached. Preserve later evidence without replacing the first verdict. Never use receipt arrival at the recovering worker to infer commit order.

Call `run_vote_stage` to drive unfinished voters. The scheduler may return when a veto commits. The driver rechecks the original progress and commit prefix after scheduling. A missing or repeated child, a changed order or revoked access prevents a decision from that read. The harness supplies the transaction and handles outstanding workers.

## Set a schedule time for one organization

Bind a `ScheduleWriter` to the runtime registration and the authenticated editor’s transaction. Call `save_schedule` on a completed schedule or `delete_schedule_time` on a draft or completed schedule. The editor selects the organization through their authenticated identity. Both operations check `ChangeSchedule` with current roles. Only the unique registered name and the proposed time enter the edit. Keep the original topic, message builder and audience in code.

Lock membership, the registered reference and organization rules together. Record the verdict for the exact change. A denial or pending review stops there. For PostgreSQL, use migration 91, enable the organization scope and map the registered name to its stable UUID. Resolve current authority under `agent_lock_rules(true)` and pass the matching proof to `agent_apply_schedule_time` in that transaction. The protected write appends the applied audit event referencing that proof. Roll back on error. Store the UTC hour and minute or an exact positive interval in nanoseconds representable at PostgreSQL precision.

Before planning a new occurrence for an authorized organization, pass the original registered plan to `schedule.load_schedule_time` with a scoped reader. A missing row restores the code cadence. A failed read, a malformed time or a mismatched tenant or schedule stops planning. The harness chooses when to plan the next occurrence. This edit leaves existing timer records and receipts intact.

## Start an agent under its own authority

Use `set_self_authority(sponsors: load_members)` before registering the binding. The registry keeps the loader from the pinned definition. Each fresh manual or automatic submission calls that loader with the authenticated organization and current services. A checked receipt for an existing input recovers its original acceptance. The agent never inherits a submitter’s or sponsor’s roles.

Pass `sponsored: Some(writer)` to `RunStore` for independent starts. Use `sponsored: None` for an adapter that only admits personal starts. A missing writer refuses independent work. Bind the `SponsorWriter` to the same transaction as the submission. In `load`, authenticate the source and verify its right to submit this exact input, check the registration and any suspension, and load the current rules under lock. Return a `StartScope` with the current source, services and rules. For a submitted request the person remains the source. For a scheduled delivery recheck the exact occurrence, organization, audience and registered message at commit.

The separate `Start` check evaluates the registered agent as itself. Keep the resulting actor and sponsors in the restricted audit record. Only an allow reaches the writer’s protected acceptance callback. Use the registered definition and the checked actor when starting work. Commit a refusal or required review without starting a run. Sponsor lookup failure records a safe denial and surfaces the original private error. Preserve the refusal separately from any transaction that must roll back.

Call `start_scheduled_agent` in the trusted clock commit callback with the original tick, its publication and an active subscriber pin. It validates the message identity and registered input codec. The occurrence and its authorized work commit together. A policy denial skips this subscriber and relies on the audit of the rule change. A missing or invalid sponsor remains an auditable failure. A schedule cannot supply a person for a personal agent.

## Read content from an MCP server

Bind `mcp_content.ContentServer` to the registered session, a reference for the authenticated audience and a live authorization check. Use `start_content` with `ReadResource`, `GetPrompt` or `GetSkill`. Negotiate the relevant server capabilities first. Select once on the returned request and release its monitor on completion or abandonment. One call requests one observation. A server asking for more input returns `InputRequested` with its private fields.

Check the connection and effective request before sending and on receipt. Check every returned resource URI, including additional files and embedded or linked resources in a prompt. An inaccessible item fails the read. A link never triggers a fetch. The server, session, audience, request ID and operation stay with the result. Keep the original response and any sensitive arguments out of public streams. Recheck the current audience when reusing content.

Use `load_prompt_parts` to review ordered messages for the intended recipient. The callback receives the original speaker and payload. It can release a typed `UserPart` or refuse the projection. Keep the origin and source message with every projected part. A quoted speaker conveys no authority.

A skill offer is unverified metadata. Use `ReadResource` for each authorized file, verify the origin, manifest, byte counts, digests and frontmatter against the exact snapshot, and bind consent to that skill before using the skill loader. Dynamic offers have no stable digest set. Do not trust paths or execute scripts from a reply. Resolve any allowed tools against the harness’s existing grants. The server cannot add permissions.

## Recover a review and its revisions

Call `workflow.create_revision_stage` with the writer and reviewer as typed `config.Branch` values. The reviewer reads a draft and returns a verdict. The original writer accepts that verdict as feedback and produces another draft. Supply a deterministic acceptance function and an explicit positive review count. Zero and negative counts fail during construction. To ask a person first, use the decision queue directly.

Call `run_revision_stage` with the original authorized `Revision(writer, draft)`, distinct writer and review keys and a `FeedbackJournal`. Pin the keys, acceptance rule, count and both definitions to the parent workflow version. Use the same initial draft and writer identity on restart. The driver reads the original verdict at each round key and returns to the same writer session only for a rejection with reviews remaining.

Bind the journal to the current parent claim. Recheck the complete history, current authority, exact draft, verdict and session at each operation. Return `None` only for a genuinely absent admission. Report inaccessible or removed evidence as an error. On an uncertain commit, recover the original receipt before any new work. The admission transaction must check the round policy and deduplicate the stable feedback key. Use the writer revision transaction to resume an admitted handoff.

Each committed verdict counts once, including the first. `RevisionAccepted` returns the exact accepted draft, even on the final review. A last rejection returns `ReviewBoundary` without another feedback admission or writer start. Both outcomes include ordered private history. The harness controls escalation and must recheck access before showing any draft or verdict.

## Resume tool input requests

Wrap an authorized modern tool request with `mcp_input.start_input_call`. Resolve the exact registered server, tool, actor and invocation before dispatch. Select the returned exchange once and release its monitor. Decode `ToolReply` with the appropriate result reader. On `NeedsInput`, call `save_input_requests` to open the full set of decisions and persist the private record atomically. Preserve the server’s opaque state exactly, including an empty string. A state-only result creates no questions and grants no permission to send.

Bind `InputPolicy` to the application’s trusted schema readers and URL checks. Use a form reader for the requested object and keep sensitive data out of forms. Show the entire checked URL without previewing or visiting it. Only the user can consent to opening it in an isolated browser. A URL acknowledgement carries no content and proves no remote outcome. Keep a refusal distinct from dismissal.

Call `save_input_answer` with the original input key and reviewed decision. Recheck current authority and version in the answer transaction. After restart, bind `InputJournal` to the trusted store and use `start_continuation` with a fresh RPC ID and the original tool arguments. Restore the complete question and answer mapping under current access. Reject changed identities, versions, arguments or unavailable evidence. Revalidate the typed call and authorize the same registered endpoint before claiming its dispatch. A further input request is a new exchange. The caller chooses whether to continue. An uncertain dispatch must be reconciled before further work.

Migration 92 links each private request to its committed action attempt. Store request, question, answer and dispatch bodies using the removable content store and record their sources. In the same transaction as `agent_open_decision` for each question, call `agent_save_mcp_inputs` with the resulting run version and all decision IDs. The adapter checks that the body maps each input key to its exact decision. Use `agent_save_answer` and `agent_take_decision_answer` to commit and consume responses. Include the effective versions and answer references in `agent_claim_mcp_continuation` under the current tree claim, endpoint, permission and budget checks. Only send after a true claim commits. A false result means the claim already exists. Reconcile its dispatch instead of repeating it. Link any subsequent request to that committed dispatch.

## Verify workflow composition

The package check runs `python3 scripts/check-workflow-types.py` after checking the public interface. The valid examples live in `scripts/consumer/test/workflow_consumer_test.gleam`. The consumer resolves this checkout and checks its dependency sources against the package lock. The script compiles the examples before and after introducing each fault separately in a temporary copy. It checks the diagnostic and its source file. A broken dependency or an unrelated error cannot stand in for the intended type error.

The cases cover a missing stage, a merger with the wrong input, mapping over a scalar, incompatible voter choices, a text veto for a typed choice, publishing and subscribing to incompatible topics, and a missing route.

## Recover a decision on rejected drafts

After `run_revision_stage` returns `ReviewBoundary`, the harness can call `run_review_decision` with the original stage and review key, an explicit reviewer matcher and a `ReviewJournal`. The library checks the registered definitions, original round keys, writer identity, session, receipts, verdicts and review count. With a review key of `review` and a final rejection in round two, the decision key is `review/round-2/decision`. An open question returns `StepPaused(WaitingForDecision(id))`.

Bind `open_or_load` to the current parent transaction. Lock the tree, check the generation and version, and compare each draft, reviewer and verdict with the authorized source. Store the ordered `ReviewRequest` in removable content with its source links. Open the question with `agent_open_decision` and bind that same subject and decision ID with `agent_start_workflow_observation` in one transaction. Read the existing observation on restart. Never open a replacement for a missing body or an inaccessible decision.

Recheck the audience before showing the history. Check the current assignee, authority, exact request and draft position before committing with `agent_save_answer`. Use `agent_take_decision_answer` and finish the named observation together. Return the effective committed version in both the decision and the reply, retaining the version shown in the audit record. A closed question must have its original `ReviewReply` or an error. Do not report cancellation as a pending decision.

- `AcceptDraft(number)` returns `DraftSelected` with the exact draft at that one-based position.
- `SendFeedback` returns `FeedbackRequested` with the final rejected round. Reconcile that decision and the stable feedback key before admitting the verdict for one more round. Keep this separate from the automatic feedback receipts. Reuse the original writer session and journal the new work under distinct keys.
- `StopReview` returns `ReviewStopped(StoppedAtLimit(RoundLimit(rounds)))`. Commit that outcome through the normal run completion path.

Replaying a resolution does not dispatch the writer or commit a second outcome. The harness enforces the decision when applying the selected operation.

## Suspend or restore independent starts

Call `save_sponsor_change(agent, writer, by: person, change: SuspendAgent)` or use `RestoreAgent` with the same command. The `SponsorChangeWriter` authenticates the caller and loads the current registration under lock. The library uses that definition’s sponsor loader. Match people by organization and stable identity. A shared role, a previous sponsorship or a different organization cannot authorize a change.

Keep the active registration and source of membership locked through commit. Record the effective person, pin, request and verdict privately. A denied request records its refusal and cannot change state. Commit an allowed change with its audit event. Roll back a failed or mismatched write and reconcile uncertain commits using the original event. Preserve failure evidence separately from a transaction that must roll back.

For a PostgreSQL adapter, migration 93 stores `agent_sponsor_status` by organization and stable agent reference. Provision each independent registration with an explicit initial status. Reuse that row across definition changes. The provisioning role needs insert access. The trusted writer needs select and update of `status` and `changed_by_event` plus its audit permissions. Lock the row for update before checking the current sponsor list. Use the verdict in the same transaction with `agent_save_sponsor_change`. For an allow, stage the audit detail in `record` and save the change and audit together in `apply`. For a denial, save the refusal in `record`. Bind the authority reference to the checked pin, actor and evidence. A missing gate fails closed.

Update each `SponsorWriter.load` to supply the fourth field of `StartScope` from the protected store. Hold `agent_lock_sponsor_status` through admission and map the stored state to `StartsEnabled` or `StartsSuspended`. A suspension blocks new submitted and scheduled starts. Restoration leaves sponsor membership and the ordinary `Start` check in force. Existing runs use their own controls.

[Authorization for people and agents](authorization.html) shows how to separate acting, reviewing and reading.

## Test the authorization boundary

The tests in `test/dream_agent/authorization_risk_test.gleam` use the [OWASP 2026 agent risk categories](https://genai.owasp.org/agentic-applications-2026/asi01-agent-goal-hijack/) to exercise specific permission checks. The tests observe both the transaction’s private audit record and calls to the protected operation. Check your own policy, sandbox, transport and storage separately. A permitted request can still be unsafe.

| Risk | Example stopped by the authorization check |
| --- | --- |
| ASI01 | Substituting another goal for the one the actor may assess |
| ASI02 | Dispatching a changed revision under a grant for the prior version |
| ASI03 | Calling a tool after losing the required role |
| ASI04 | Substituting an unapproved server for a permitted server |
| ASI05 | Calling a shell tool through an explicitly denied path |
| ASI06 | Turning a memory write into a publication of changed instructions |
| ASI07 | Adding a second agent to a permitted publication path |
| ASI08 | Propagating work to a different workflow definition |
| ASI09 | Relying on receipt access to approve an action |
| ASI10 | Acting under a sponsor’s administrative rights |

Also check the audience when reusing data. The shared-history test keeps an authorized receipt and excludes a summary that depends on an inaccessible source. The adapter must enforce the full audience in the store before returning any content.

## Recover a remote tool task

Enable `io.modelcontextprotocol/tasks` in the extensions map for modern discovery. Only use it with a server that also advertises the extension. The harness authenticates the endpoint, checks both the registered tool and server and commits the action attempt before issuing `start_input_call`. Preserve the full `InputKey`, including the original invocation. Handle all three results. Decode `ToolReply` normally, resolve `NeedsInput` through the decision queue and commit the opaque offer in `TaskCreated` with `save_task`.

Bind a trusted `TaskJournal` to the authenticated registration and current transaction. In `save`, lock the original attempt, compare the predecessor, store the complete private fields and commit the handle, observation and wait together. Park the live run with a fresh version and `WaitingForTask` in the same transaction. Treat a terminal seed as a handle that still needs a detailed read. Protect the handle as private content, including copies in wait state. Expose only authorized progress.

Choose `ManualPolling` or `UseCallerInterval(delay)` explicitly for a missing interval. Caller delays must be positive. Inspect the private `PollHint` on each record. Zero, negative and fractional milliseconds produce `InvalidDelay`. A nonnumeric hint produces `MalformedHint`. Both use the chosen fallback and preserve the handle. A missing suggestion produces `NoHint`. A valid server hint schedules the next check from the recorded receipt time. Persist the absolute due time. A server can change its suggestion with each reply. Preserve its reported lifetime as evidence.

After takeover, call `load_task` with the original key. Return `None` from the journal only for a verified dispatch with no saved handle. On `Reconcile`, look up the original action through its authorized status reader. A lost creation response never authorizes a duplicate operation. Treat unavailable private content, failed reads and denied access as errors.

To check a saved task, establish a fresh authorized revision for the same registered endpoint. Pass a fresh RPC ID to `start_task_poll`. In `authorize`, verify the exact server and tool references, current actor and claim, pending observation and due timer or explicit manual request before sending. The [MCP Tasks extension](https://tasks.extensions.modelcontextprotocol.io/specification/2026-07-28/tasks) requires the Streamable HTTP adapter to set `Mcp-Name` to the exact task ID for `tasks/get`. Select the reply once and release its monitor. Use `save_task_poll` to compare the preceding snapshot and store the detailed observation under lock.

For `AwaitInput`, authorize each stored request and collect the required decisions. The transport adapter owns `tasks/update` for checked responses and `tasks/cancel` for remote cancellation. A local cancellation does not establish that the destination stopped. For `Finished`, validate the payload before use. A completed transport operation can still report a business failure. If cancellation has committed, retain verified evidence and notify authorized subscribers without resuming the run.

Migration 94 provides `agent_save_mcp_task` and `agent_save_late_mcp_task`. Grant the trusted writer select and insert on `agent_mcp_tasks` and `agent_mcp_task_history` with the existing protected attempt, body, timer and evidence permissions. The active writer supplies the original attempt, the scoped handle reference and a fresh observation reference linked to its predecessor. Reuse that reference after an uncertain commit. Commit the transaction before exposing its receipt. The late writer verifies the source and attempt and submits action evidence to the original feed. A matching replay publishes once.

## Distinguish an action from its task

When a worker takes over, recover the original invocation from the task key. A status check uses a fresh RPC ID. It keeps the original action reference, revision, attempt, run and provider call ID even though the lease generation changed. No poll starts a new tool attempt.

If the harness separately authorizes a new attempt for the same intent, carry the stable action reference into that invocation. Record its own attempt, run and provider call. A changed target or arguments need a new revision and current authorization. Another intentional operation needs a new reference even if its arguments match. Never use a remote task ID, provider call ID or lease generation as the destination’s duplicate protection key.

## Check the private PKCE verifier

The adapter generates a fresh, high-entropy PKCE verifier and stores it privately. Dream Agent checks the syntax in `build_authorization_fields` before creating the S256 challenge and again in `build_token_request` after matching the binding. RFC 7636 section 4.1 permits 43 to 128 ASCII letters, digits and characters from `-._~`. An invalid value returns `InvalidCodeVerifier` without including the secret. Never trim or repair the value.

## Check effects after a lost receipt

When the first worker loses its receipt, query the destination by the original action reference and revision. A read can return evidence, an inconclusive answer or an unsupported result. None of those outcomes authorizes another write or supplies a goal judgment.

Check duplicate protection and rejection of outdated writes separately. A destination can implement either, both or neither. A fresh refund for the same amount needs its own action reference. Use the destination fixture in `test/dream_agent/destination_test.gleam` to compare these cases independently of worker history.

## Verify competing approval changes

Treat a selected deadline or a displayed approval as a reference to a particular decision version. When escalation wins the lock, resolve the current reviewer and version before applying any competing operation. A superseded deadline cannot close the new version. A refused submission stays in the private history.

The PostgreSQL fixtures hold the escalation open until the competing transaction waits on its lock. After commit and reconnect they check the reviewer, version, refusal records, closure and wake-up. An accepted decision still requires current authority at dispatch and a destination check when the write is applied.

## Recover the original review

Bind evidence to the exact review as well as the action and revision. A case record from another decision cannot resolve the current one, even when both decisions concern the same refund. Pending evidence, revoked permission and changed details leave the original review paused.

After takeover reload the existing decision and its history. A duplicate submission cannot add a second approval or wake. If cancellation wins, a late answer stays in refusal history and leaves the run cancelled.

## Verify the optional Lua interpreter

The optional Lua integration includes the [vendored Luerl source](https://github.com/TrustBound/dream_agent/tree/release/1.0.0/integrations/lua) and its license. From that directory run `rebar3 compile` and add the resulting `_build/default/lib` directory to `ERL_LIBS` for your application. Run `rebar3 eunit` to check the interpreter. Rebar3 builds the parser and scanner locally. The integration requires no separate Luerl download or fork publication. An application using the ordinary agent loop can omit the integration entirely.

Start each workflow with `luerl_sandbox:init_workflow/0` before binding approved host functions. Pass the resulting state and explicit controls to `luerl_sandbox:run/3`. Supply `max_time` explicitly. A trusted host function can call `luerl_sandbox:await_reply/2` with a monitored job PID and a fresh reply reference. Only this wait pauses the script clock. The harness owns the child deadline and cancellation. When setting `max_reductions`, pass `reduction_interval` as whole milliseconds from 1 through 4,294,967,295. The tests cover removed globals, denied calls, a permitted host function, fresh state, the explicit sampling interval and the fork’s string boundary. The test inputs do not select runtime settings. Use the checked runner below from a supervised task. Journaled agent calls and replay are separate integrations.

## Validate a Lua script budget

Supply the active duration, reduction budget, work-check interval, heap words and per-string byte allowance to `workflow.create_script_budget`. Both durations must be exact positive milliseconds within the Erlang receive range of 1 through 4,294,967,295. A reduction is the VM's unit of work. Supply a positive count. The clock and sampling interval are independent. The worker reacts to replies and its deadline without waiting for the next sample. It may exceed the requested work count between samples. A monitored wait for a child does not consume active time.

The constructor validates configuration without loading Lua or starting a worker. Supply `heap_words` separately for each Lua configuration. The constructor reads the current Erlang minimum heap size and rejects a smaller value. This check validates the configuration. Actual memory accounting occurs at garbage collection in the worker.

## Check Lua format padding

The pinned interpreter checks mandatory field width against the space remaining in the configured string allowance before building padding. It also checks integer precision and required decimal places in fixed and scientific formats. String precision and general number formatting can shorten output. The final byte check still applies. The ordinary fork setting allows Lua to catch an allocation error. Dream selects the terminal setting, so a protected Lua call cannot resume after a checked overflow.

## Run a checked Lua workflow

Call `workflow.create_script_budget` with explicit active duration, work count, work interval, heap words and a positive `string_bytes` allowance. Pass it to `workflow.run_script` from the supervised task. The optional interpreter uses fresh state and stops on a checked string overflow even inside Lua protected calls. Shared binaries count toward the worker heap. The decoder runs in that worker against the entire list of returned values. Use a list decoder for homogeneous results or decode each expected position. A failed decoder returns `InvalidScriptResult` without exposing diagnostics.

Pass `None` for unknown kills or supply `Some(lookup)`. The trusted lookup receives the killed worker PID. Only return `ConfirmedHeapStop` or `ConfirmedCancellation` for a correlated record. Missing evidence, lookup failure or `Unconfirmed` yields `WorkerKilled`. The caller owns supervision. The fork stops the worker when the caller exits. Use `make test` to compile the pinned optional dependency and run both suites. Core builds do not download Lua.

## Journal Lua calls

Use `workflow.run_script_with_journal` with a stable script key and a `ScriptJournal`. The plain runner exposes no host functions. Call keys take the form `report/lua/1` for the first call under `report`. Give each script its own key space. The step journal stores `ReadTime` as `ObservedTime` and `RecordNote(text)` as `NoteRecorded` after appending the note once. Lua receives UTC RFC 3339 text from `now()` and no values from `note(text)`.

Bind each local alias to a typed helper created with `workflow.create_script_helper`. The host checks the entire request before handing `AssignOne` or `AssignGroup` to the journal. Under the current parent claim, compare the saved request, recheck authority and tree budgets, then start or recover the allowed children. Run group members concurrently and commit each result separately. Return the job PID and send the committed `StoredOutput` values through the supplied reply function in input order. Send an error if the job fails. The monitored child wait pauses the script clock. The harness owns cancellation and job supervision.

## Rebuild a Lua report

Call `workflow.run_script_replay` with the previously pinned `ScriptDefinition`, its stable key and a trusted loader. Read a consistent `ScriptHistory` for that parent under current authority. Include every committed position in order, with current access for the source and each result. Keep the source and arguments in protected storage. Preserve removal markers. An empty history is valid only when no call has completed. A failed read or a missing receipt must never become an empty history.

The worker starts from the beginning. It compares the parent, key, source and revision, checks each call and returns matching receipts without repeating a note, reading the clock or starting a child. At the first unfinished call the live journal recovers the existing admission or starts new work under its own checks. An altered script raises `ScriptIdentityChanged`. Changed arguments, reordered operations, a different registered target or a shorter script path raise `ScriptDiverged` at the first inconsistent position. Both errors are conflicts. Missing content or revoked access stops reconstruction.

## Bind a typed script helper

Call `workflow.create_script_helper` with a text-input agent binding, its matching definition and a pure function that renders the typed output as text. Use the returned value in the journal's alias dictionary. The host checks the declared registrations before entering Lua and keeps the full registry outside the worker. An unknown alias or a mismatched registration stops the entire request before dispatch.

For both `assign` and `assign_all`, return the ordered `StoredOutput` values with their original pins. The host checks the count and each producing pin and decodes the protected body with the registered output codec before projecting the value to Lua. Store the same reports for replay. A malformed body or a wrong pin produces an error without redispatching the child.

## Set a managed worker budget

Pass a checked `worker.MemoryBudget` in `WorkerPolicy` to `batch.Controls` or `worker.run_application`. Construct it on the execution node using `create_memory_budget` with `Bytes`, `Mebibytes` or `HeapWords`. The constructor rejects nonpositive values, fractional words and sizes the node cannot accept. No amount is implicit. A tool can declare its own allowance with `tool.set_memory`. Named application stages can pass an explicit override. Standalone `run_tool` and `run_prepared` execute in the caller's harness. The Lua runner requires separate heap and per-string budgets.

The VM counts shared binaries at collection time. A worker may overshoot between collections. This is a per-process bound. Supply optional trusted evidence for the exact killed process to distinguish cancellation from heap enforcement. Otherwise a kill has an unknown cause. A stopped tool may have performed an external effect. Preserve the attempt, check its receipt and reconcile it before any new dispatch.

## Recover a historical route

Register the current agent with `add_agent`. Keep the previous parent, classifier and destination bindings available with `add_historical_agent`, including their original versioned codecs. Keep the stored input pinned. Pass it to `restore_state` under current authority. The old classifier result selects its original destination and the historical decoder reads the stored output, even when the active version now uses a different representation.

Use `find_active_pin` for new work and `find_subscribers` for new deliveries. The historical entries stay out of that index. If a dependency or its exact codec is missing, restore it or use a validated migration before resuming. A current binding with the same name cannot repair a missing pin.

## Give the run its own memory budget

Pass a separate checked allowance to `worker.run_process`. It covers the run process at garbage collection. Tools, named applications and Lua workers keep their own budgets. The node can exceed a process allowance between collections.

### Drive a run under its own memory budget <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/outcome.{type Outcome}
import dream_agent/worker.{
  type MemoryBudget, type RunProcess, type Termination, run_process,
}
import gleam/erlang/process.{type Pid}
import gleam/option.{type Option}

pub fn drive(
  input: input,
  step: fn(input) -> value,
  budget: MemoryBudget,
  evidence: Option(fn(Pid) -> Termination),
  save: fn(Outcome) -> Result(Nil, failure),
) -> RunProcess(value, failure) {
  run_process(input, operation: step, max_run_memory: budget, evidence:, save:)
}
```

Bind the evidence lookup to the exact killed process. A kill alone gives `Interrupted(WorkerKilled)`. For confirmed heap enforcement the surviving owner calls `save` with `StoppedAtLimit(MemoryLimit(words))`. Use the organization writer under the original lease and version. Cancel active descendants under current authority and resolve open decisions in the same transaction before calling `agent_stop_run_memory` with the registered instance and the effective word count. Commit before returning success.

`SavedStop` leaves the run closed without a crash or restart. On `UnsavedStop`, reconcile the stop against the stored process exit and run version. Preserve pending external effects for receipt checks.

## Check a paused workflow before changing its definition

Use `transition.validate_mapping` with the full authorized history of completed and outstanding work and a separate inventory from the proposed definition. The adapter resolves each registered input and result codec to its immutable reference. Record the exact selected child pin, timer identity and absolute due time, decision, or tool and action revision. Each key includes the loop position. Preserve the original journal coordinates for a completed effect.

For example, rename the completed step from `lookup` to `fetch` by linking those two versioned step keys. Link the consuming join as well. Its new dependency list must refer to `fetch` in the corresponding position. A changed receipt, different attempt, or dropped dependency fails validation. An inserted future step has no recorded work to carry over.

`Compatible` means the proposed inventory accounts for the original work. An in-flight attempt still needs reconciliation before dispatch. `Rejected` identifies the step to inspect. `DifferentRun` means the inventories disagree about the tenant or run. Leave the run paused on any conflict. Check current authority, approvals, lease and paused version at commit.

## Record a named application function

Register the named handler with its versioned input and output codecs and a separate description function. Registration returns `None` for anonymous functions, including ones without captures. Refuse that registration before starting the workflow.

### Record a named function <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/record_function.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent, type AgentBinding}
import dream_agent/application.{
  type Application, type Journal, type Progress, apply, create_application,
  create_application_binding, run_application_step,
}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/worker.{type WorkerPolicy}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/int.{to_string}
import gleam/option.{type Option, None}
import gleam/string.{length}

pub fn register_count(
  definition: Definition(String, Int),
) -> Option(Application(String, Int)) {
  create_application(length, definition:, describe: to_string)
}

pub fn count(
  application: Application(String, Int),
  key: StepKey,
  text: String,
  journal: Journal,
  policy: WorkerPolicy,
) -> Result(Progress(Int), Error(AgentError)) {
  run_application_step(
    application,
    key:,
    input: text,
    journal:,
    policy:,
    override: None,
  )
}

pub fn bind_count(
  operation: Application(String, Int),
  reference: AgentRef,
) -> AgentBinding(services, String, Int) {
  create_application_binding(operation, reference:)
}

pub fn add_count(
  agent: Agent(services, input, String),
  operation: Application(String, Int),
  reference: AgentRef,
) -> Agent(services, input, Int) {
  agent |> apply(with: operation, reference:)
}
```

The harness binds the journal to the authorized parent. Compare the full invocation under the live ownership claim. Commit fresh admission before returning `Admitted`. Return `Outstanding` while the original attempt needs reconciliation. Return `Recorded` with the authorized receipt only when its content is available. Denied and removed results must remain unavailable.

Use a separate application worker allowance or an explicit override. Keep the exact input, output and display text in removable content. Commit the receipt under the current claim before returning success. Replay decodes the original JSON and never calls the operation or display function. A worker stop does not authorize another attempt.

## Embed a list of documents

Create an adapter for a particular vector space. Declare its dimensions explicitly. Give the agent a stable binding and register both codecs under a version that identifies that space. The fixture receives the exact expected input list and a scripted response. It can test reordered output and private failures offline.

### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/config.{type Definition, type Registry, type StoredInput}
import dream_agent/embedder.{
  type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
  create_mock_embedder, embedder, run_embedder, run_registered_embedder,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn adapter(
  call: fn(services, List(String)) ->
    Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions: Int,
) -> Option(Embedder(services)) {
  create_embedder(call, dimensions:)
}

pub fn fixture(
  input: List(String),
  response: Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions: Int,
) -> Option(Embedder(services)) {
  create_mock_embedder(input, response:, dimensions:)
}

pub fn documents(
  adapter: Embedder(services),
) -> Agent(services, List(String), List(Embedding)) {
  embedder(adapter)
}

pub fn encode_documents(
  adapter: Embedder(services),
  services: services,
  documents: List(String),
) -> Result(List(Embedding), Error(AgentError)) {
  run_embedder(adapter, documents, services:)
}

pub fn encode_registered(
  adapter: Embedder(services),
  registry: Registry(services),
  definition: Definition(List(String), List(Embedding)),
  input: StoredInput,
  services: services,
) -> Result(List(Embedding), Error(AgentError)) {
  run_registered_embedder(adapter, input, registry:, definition:, services:)
}
```

Use `run_registered_embedder` to check the binding and decode a stored request. Use `run_embedder` with a typed list in a caller-controlled loop. The adapter supplies the original zero-based position of each returned vector. Repeated documents keep distinct positions. Missing, duplicate, out-of-range or incompatible results reject the batch before any vector is returned.

The direct callback receives the harness services. Authorize each operation and enforce provider admission and accounting in the caller. The offline fixture needs no external service.

## Stop a pipeline on a recorded refusal

Register the named check with `create_application`. Give its definition a reversible codec for both accepted and refused values. Store the verdict separately from display text. A refused document can stay refused after a restart even when the handler is no longer available for execution.

### Continue only with an accepted value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/application.{type Application, type Journal}
import dream_agent/check.{type CheckResult, type Refusal, run_check}
import dream_agent/error.{type AgentError}
import dream_agent/worker.{type WorkerPolicy}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/option.{None}

pub fn check_document(
  rule: Application(String, Result(String, Refusal)),
  text: String,
  key: StepKey,
  journal: Journal,
  policy: WorkerPolicy,
  next: fn(String) -> Result(value, Error(AgentError)),
) -> Result(CheckResult(value), Error(AgentError)) {
  run_check(rule, input: text, key:, journal:, policy:, override: None, next:)
}
```

Use a recorded successor for `next` so an accepted verdict can revisit the same position safely. A refusal returns `Declined(Refused(message))` and skips the successor. Commit that execution outcome under the current lease. A pending attempt, worker stop or failed save never supplies an accepted input.

## Update a report after a model reply

Use `update` on a model-backed agent. The registered operation takes a pair containing the original input and the checked model reply. The pair codec must round-trip both fields. Only the harness receives the stage request. Register the same operation with `create_application_binding` and dispatch through `run_application_step` with the original step key, journal and worker policy. On replay the journal supplies the committed result. Reject a changed input under the same key.

### Combine the document and its model result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/update_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent}
import dream_agent/application.{type Application, update}

pub fn update_report(
  writer: Agent(services, String, Int),
  operation: Application(#(String, Int), String),
  reference: AgentRef,
) -> Agent(services, String, String) {
  writer |> update(with: operation, reference:)
}
```

## Correlate OpenAI embeddings and preserve usage

Send a float-vector batch through the trusted transport and save usage before correlating indexed vectors. The send callback must authorize and admit the request before posting to the supplied path. Use NativeDimensions for a model with a fixed width and RequestDimensions to ask the provider for a specific width. Save usage against this request and reconcile missing or invalid reports through the harness. Use safe typed transport failures. The adapter never retries automatically.

### Request an embedding width <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/openai_vectors.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/embedder.{type Embedder}
import dream_agent/openai.{
  type EmbeddingService, RequestDimensions, create_openai_embedding,
}
import gleam/option.{type Option}

pub fn vectors(size: Int) -> Option(Embedder(EmbeddingService)) {
  create_openai_embedding(
    "text-embedding-3-small",
    dimensions: RequestDimensions(size),
  )
}
```

## Sign and account for Titan embedding requests

Sign each authorized Titan V2 InvokeModel request and save reported usage before decoding its vector. Return the usage writer for the admitted position. On an error, reconcile any outstanding exposure through the harness. Signing headers and raw responses stay in the trusted transport and adapter. Use safe typed transport failures. The adapter never retries automatically.

### Configure Titan embeddings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/titan_vectors.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/bedrock.{type EmbeddingService, create_bedrock_embedding}
import dream_agent/embedder.{type Embedder}
import gleam/option.{type Option}

pub fn vectors(
  size: Int,
  normalize: Bool,
) -> Option(Embedder(EmbeddingService)) {
  create_bedrock_embedding(
    "amazon.titan-embed-text-v2:0",
    dimensions: size,
    normalize:,
  )
}
```

## Admit embedding requests and settle spend

Partition the inputs according to the selected provider and give each emitted request its own attempt ID. An OpenAI batch can contain multiple documents. Titan sends each document separately. The batch runner validates Titan partitions and duplicate attempt IDs before requesting any turns. Custom adapters must emit one request per supplied batch. Bind the provider gate to the correct quota identity. Admit all applicable budgets atomically before dispatch. Pass the service a usage writer tied to the same attempt. Save reported usage even for a malformed result. Keep unsettled exposure when a receipt is missing.

### Admit each embedding batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embedding_batches.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/embedder.{type Embedder, type Embedding}
import dream_agent/embedding_batch.{
  type Accounting, type Batch, type BatchFailure, run_batches,
}
import dream_agent/gate.{type Gate}

pub fn embed_batches(
  batches: List(Batch),
  adapter: Embedder(services),
  gate: Gate,
  accounting: Accounting(services, budget),
  organization: String,
  now: fn() -> Int,
) -> Result(List(Embedding), BatchFailure) {
  run_batches(
    batches,
    adapter:,
    gate:,
    accounting:,
    organization:,
    observed_milliseconds: now,
  )
}
```

## Account for each provider dispatch

Give every new provider request its own attempt identity, including a caller-directed retry, a concurrent hedge, a fallback with rebuilt history, a compaction summary and each embedding batch. A gate turn schedules work. It does not authorize spending. Admit all applicable budgets atomically for that attempt before sending. On refusal, return its unused turn without sending. Keep the charges and unresolved exposure of earlier or concurrent calls. Reconcile a lost receipt under the original attempt identity before deciding whether to issue another request.

The offline tests record each attempt at admission. The retry and embedding tests admit the first request and refuse the next. The hedge test holds the first budget check open until the second reaches admission. The fallback test checks the rebuilt request. The summary test checks that a denied compaction leaves the scripted response unused.

## Reconcile cost after a takeover

Compare provider records with accepted attempts by organization and attempt identity. A missing receipt leaves exposure unresolved. A reservation continues to hold its bound until settlement. Under reported spending, concurrent requests may both be accepted before either reports usage. Retain both actual charges even if their sum exceeds the budget. The new owner can reconcile a late receipt while a stale owner cannot write. Repeated delivery of the same evidence returns the first receipt.

The storage check races sibling runs for one tree reservation and independent roots for one organization budget. It checks that a refused dispatch rolls back, a missing upper bound prevents reservation, and committed cost plus outstanding reservations account for the remaining capacity.

## Define a memory collection

Give a collection a name, a schema, a writer and a description function. Bind it to a store and choose the audience of each item. Only the finished definition supports a save. The writer preserves the JSON representation. The description is text for authorized display or retrieval.

### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{
  type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
  save_item, serialize_item, set_audience, set_store,
}
import dream_agent/schema.{string_schema}
import dream_errors.{type Error}
import gleam/function.{identity}
import gleam/json.{string}

pub fn notes(store: Store(services, String)) -> Memory(services, String) {
  memory(
    name: "notes",
    schema: string_schema(),
    to_json: string,
    describe: identity,
  )
  |> set_store(store)
  |> set_audience(owner_audience)
}

pub fn round_trip(
  definition: Memory(services, String),
  note: String,
) -> Result(String, Error(AgentError)) {
  let encoded = serialize_item(definition, note)
  parse_item(definition, encoded)
}

pub fn record(
  definition: Memory(services, String),
  note: String,
  source: Origin,
) -> Result(Nil, Error(AgentError)) {
  save_item(definition, note, origin: source)
}

pub fn preview(definition: Memory(services, String), note: String) -> String {
  item_to_text(definition, note)
}
```

The store binds the trusted writer and tenant. Save the exact item together with its evaluated audience and original source. An owner must still have permission to read. For a shared read, apply every reader’s current permission and the item audience in the same query. Distinct readers may qualify through different roles. A memory save grants no authority to publish a procedure.

## Exercise a local memory store

Start a collection for the lifetime of its owner process. Supply pure search and source checks. The source check must verify the current audience against the source and every dependency, including removals. Bind the writer after authorization, and supply a fresh access decision to each find or forget operation. The store checks the same row conditions for both operations. Each reader can qualify through a different role. Provide only tools that enforce the same checks.

### Bind a local collection to a writer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/history.{type Source}
import dream_agent/memory.{type Search, type Store}
import dream_agent/store/in_memory.{
  type Collection, create_in_memory_store, start_collection, stop_collection,
}
import dream_agent/tool.{type Tool}

pub fn collection(
  matches: fn(Search, String) -> Bool,
  visible: fn(Source, AudienceAccess) -> Bool,
) -> Collection(String) {
  start_collection(matches:, visible:)
}

pub fn notes(
  collection: Collection(String),
  writer: AudienceAccess,
  tools: fn() -> List(Tool(services)),
) -> Store(services, String) {
  create_in_memory_store(collection, writer:, tools:)
}

pub fn close(collection: Collection(String)) -> Nil {
  stop_collection(collection)
}
```

## Recall memory for one model request

Use `recall` and `load_recalled_state` immediately before dispatch. Supply fresh read authority and a store that checks all readers and every source in its query. Each matched description passes the input guardrails and becomes one user message before the question. The returned origins correspond to that prefix in order. Keep them with the request for replay checks. Discard the prepared state on revocation, removal or audience change and prepare it again. User messages remain untrusted data and may contain misleading instructions. Independently authorize tool use and procedure publication.

### Recall authorized notes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recall_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory, Search}
import dream_agent/turn.{type State, load_recalled_state, recall}
import dream_errors.{type Error}

pub fn recall_notes(
  agent: Agent(services, String, output),
  notes: Memory(services, item),
  readers: AudienceAccess,
  question: String,
  reference: String,
) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
  agent
  |> recall(notes)
  |> load_recalled_state(
    input: question,
    reference: reference,
    search: Search(question),
    for: readers,
  )
}
```

## Bind file memory to a private namespace

Pass a scoped row store, an authorized transaction, a positive UTF-8 byte budget per file and a listing policy to `create_file_store`. It replaces the row store's tools with the memory tool. The Anthropic request uses `memory_20250818`. Other tool encoders receive a regular schema. Keys live under `/memories`, separate from host paths. Never decode or resolve a key again.

Authorize the exact operation using the current actor, audience and source. In one transaction, lock the affected names and check for conflicts, including inaccessible rows and implicit directories. For a directory rename or deletion require authority over the whole affected subtree. Deny the operation if any required row is inaccessible. Supply only permitted rows, the current time and the chosen write expiry. Apply only the returned delta, preserving provenance and expiry on moves. Return success only after commit. Keep denial messages free of private names and data.

Choose `NoExpiry` or `ExpiresAt` for each write. Expired rows disappear at the specified instant. Apply that same condition in the underlying row store's search and forget queries. Expiry does not erase history. The tool checks the final byte count after each edit. Select `AnthropicListing` for two levels without dot entries or node_modules, or supply `CustomListing` over relative entries. Listing controls presentation only.

### Bind a scoped memory tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/file_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/memory.{type Store}
import dream_agent/store/file_types.{type File, AnthropicListing}
import dream_agent/store/files.{type Transaction, create_file_store}
import gleam/option.{type Option}

pub fn files(
  rows: Store(services, File),
  transact: Transaction(services),
  bytes: Int,
) -> Option(Store(services, File)) {
  create_file_store(rows, transact, bytes, AnthropicListing)
}
```

## Discover tools through a typed index

Register a `Store(services, ToolRef)` that checks every reader and source before returning matches. Build the catalog from the current visible bindings in the trusted session registry. Offer the search tool through `add_tool`. For a selected search, use `find_matches` with fresh access and append newly visible bindings in order, preserving the existing prompt prefix. Never resolve a handler from model-supplied display names. Check `authorize_tool` against the original binding and effective arguments before each call. Searching neither executes a match nor grants permission.

### Discover registered tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/search_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/access.{type ToolBinding, type ToolRef}
import dream_agent/error.{type AgentError}
import dream_agent/memory.{type Store, Search}
import dream_agent/tool.{type Tool, type ToolCall}
import dream_agent/tool_search.{
  type Catalog, Catalog, create_search_tool, find_matches,
}
import dream_errors.{type Error}

pub fn catalog(
  store: Store(services, ToolRef),
  offered: List(ToolBinding(services)),
) -> Catalog(services) {
  Catalog(store, offered)
}

pub fn discovery(
  load: fn(ToolCall, services) ->
    Result(#(Catalog(services), AudienceAccess), Error(AgentError)),
) -> Tool(services) {
  create_search_tool(load)
}

pub fn matches(
  index: Catalog(services),
  query: String,
  readers: AudienceAccess,
) -> Result(List(ToolBinding(services)), Error(AgentError)) {
  find_matches(index, Search(query), for: readers)
}
```

## Journal a memory stage

Register a pinned binding for each stage and pass the returned origins alongside the typed values. Open one transaction for both the memory store and the journal. Lock the step key and recheck authority for the operation and all sources, including any existing receipt. Return an error for inaccessible or removed results. Only a fresh key may return no receipt. Commit the receipt and all writes together, rolling everything back on any failure. Separate nontransactional callbacks cannot guarantee atomic bulk writes. The local test store does not provide rollback.

### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef, type AudienceAccess}
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory}
import dream_agent/memory_stage.{
  type Journal, type Line, add_memory_stage, create_bulk_line,
  create_memory_binding, find, remember, run_step,
}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}

pub fn copy_notes(
  source: Memory(services, item),
  target: Memory(services, item),
  lookup: AgentRef,
  save: AgentRef,
  read: Definition(String, List(item)),
  write: Definition(List(item), List(item)),
) -> Agent(services, String, List(item)) {
  let search = find(source, reference: lookup, definition: read)
  let copy = create_bulk_line(target, reference: save, definition: write)
  agent(name: "copy")
  |> add_memory_stage(search)
  |> add_memory_stage(copy)
}

pub fn save_note(
  memory: Memory(services, item),
  reference: AgentRef,
  definition: Definition(item, item),
) -> Line(services, item, item) {
  remember(memory, reference:, definition:)
}

pub fn binding(
  line: Line(services, input, output),
) -> AgentBinding(services, input, output) {
  create_memory_binding(line)
}

pub fn execute(
  line: Line(services, input, output),
  key: StepKey,
  value: input,
  sources: List(Origin),
  readers: AudienceAccess,
  journal: Journal,
) -> Result(#(output, List(Origin)), Error(AgentError)) {
  run_step(line, key:, input: value, sources:, for: readers, journal:)
}
```

## Offer a memory collection to the model

Use `add_memory` to append the tools supplied by a store in declaration order. Keep the tool factory pure. Bind each operation to its stable tool reference in the trusted registry. Check `CallTool` before execution, then enforce the corresponding `ReadMemory` or `WriteMemory` decision for the collection and the current audience in the store. A successful save grants no authority to publish instructions. Publication needs its own version-specific decision.

### Offer typed memory operations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offer_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_memory}
import dream_agent/memory.{type Memory}

pub fn offer_memory(
  agent: Agent(services, input, output),
  collection: Memory(services, item),
) -> Agent(services, input, output) {
  agent |> add_memory(collection)
}
```

## Retain a procedure publication decision

Store the instructions in the removable content store. Link the version in `agent_procedure_versions` to its scoped content reference. Attach its sources through `agent_content_sources`. Ordinary memory writers receive no permission to add publication records.

Check `PublishProcedure` against the exact version under current authority. Use the trusted policy writer to append the decision to `agent_procedure_publications` in the same transaction. Keep the publisher identity and actor path, verdict, time and policy identifiers separate from the instruction body. Review and denial records confer no trust. An edit gets a new version and needs its own decision.

A historical allow record alone cannot authorize loading. Recheck policy, the exact content and the availability of every source before use. Removing instruction bytes leaves the version, verdicts and source identities available for authorized audit.

## Configure PostgreSQL memory

Only initialize a configured collection. Have the adapter run `priv/memory/capability.sql` on its trusted search path, report “pgvector is not installed” for `MissingVector`, and run `install.sql` in an owner transaction during setup. Use a separate tenant-scoped runtime role for reads and mutations. A failed probe is a database error. The package does not enable extensions or open a connection.

Bind `search.sql` parameters in order. Supply the collection UUID, all projected readers, the content references authorized for this audience, the embedding space UUID, the ranking method, the text configuration, the search text and the query vector. Bind unused fields as SQL null. Use `text` with a PostgreSQL text configuration, `l2` for Euclidean distance, `cosine` for cosine distance or `inner_product` for the inner product. Build the vector through an admitted embedder for the same space. Keep the scope, source authorization and read in one transaction. Decode body bytes through the collection schema and the origin from the trusted source record. Use `load_matches` when the original audience and owner are needed.

For bulk removal, bind the collection UUID, freshly authorized removal readers, permitted content references, embedding space UUID and requested membership references to `priv/memory/forget.sql`. Derive the targets from the requested selection. Never infer removal authority from a prior search. Resolve and lock or validate permissions and source revisions in the same tenant transaction as the mutation. The statement returns the number of memberships removed. Missing targets select nothing. A membership can be removed without erasing a shared body or its audit record.

Commit the body, its source links and its search entry together. Apply the same reader and source predicate in any authorized removal. Removing the body deletes its own index row. Recheck transitive sources on every lookup and include derived index copies in the application's deletion and restore procedures.

### Read PostgreSQL memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/postgres_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/memory.{Search}
import dream_agent/store/postgres.{
  type Availability, type Connection, type Match, create_postgres_store,
  load_matches,
}
import dream_errors.{type Error}

pub fn initialize(
  connection: Connection(services, item),
) -> Result(Availability(services, item), Error(AgentError)) {
  create_postgres_store(connection)
}

pub fn inspect_matches(
  query: String,
  readers: AudienceAccess,
  connection: Connection(services, item),
) -> Result(List(Match(item)), Error(AgentError)) {
  load_matches(Search(query), connection, for: readers)
}
```

## Register a file store with an agent

Supply your typed file schema and encoder alongside the scoped store. Register it once and pass the current caller to the offered tool on every invocation. Check both names before a move. The integration fixture runs create, insert, replacement, rename, view and deletion against the same temporary state. It checks the rows before and after a refused read, a disallowed destination, traversal and an oversized edit.

### Offer a scoped file store <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/file_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_memory}
import dream_agent/memory.{
  type Store, memory, owner_audience, set_audience, set_store,
}
import dream_agent/schema.{type Schema}
import dream_agent/store/file_types.{type File}
import gleam/json.{type Json}

pub fn offer_files(
  agent: Agent(services, input, output),
  store: Store(services, File),
  schema: Schema(File),
  encode: fn(File) -> Json,
) -> Agent(services, input, output) {
  let files =
    memory(name: "files", schema: schema, to_json: encode, describe: fn(file) {
      file.path
    })
    |> set_store(store)
    |> set_audience(owner_audience)
  add_memory(agent, files)
}
```

## Check portable skill names

Pass an authorized folder basename to `validate_skill_name`. It trims the declared name, applies Unicode NFKC normalization to both values and checks the normalized name length, lowercase letters and numbers, single interior hyphens and folder equality. The check does not edit the catalogue, open a path or authorize tools.

### Check a skill folder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_name.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillMetadata, validate_skill_name}
import dream_errors.{type Error}

pub fn check_folder(
  metadata: SkillMetadata,
  folder: String,
) -> Result(Nil, Error(AgentError)) {
  validate_skill_name(metadata, folder: folder)
}
```

## Split Markdown and retrieve its passages

Use a named application function to split a document and pass its ordered results to the typed memory stage. Each passage carries its original source chain and UTF-8 byte offset. Keep those references when adding the stored item's own provenance. The example starts a passage at a line beginning with a literal `# `, including inside code blocks. Choose an outline-aware predicate when the distinction matters. Bind the chunker, codecs and source policy to the registered version.

### Preserve source positions through ingestion <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/outline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent, agent}
import dream_agent/application.{apply, create_application}
import dream_agent/config.{type Definition}
import dream_agent/memory_stage.{type Line, add_memory_stage}
import dream_agent/passage.{type Markdown, type Passage, split_markdown}
import gleam/list.{map}
import gleam/option.{type Option, map as map_option}
import gleam/string.{join, starts_with}

pub fn by_title(document: Markdown) -> List(Passage) {
  split_markdown(document, before: title)
}

pub fn outline(
  definition: Definition(Markdown, List(Passage)),
  reference: AgentRef,
  save: Line(services, List(Passage), List(Passage)),
) -> Option(Agent(services, Markdown, List(Passage))) {
  use operation <- map_option(create_application(
    by_title,
    definition:,
    describe: preview,
  ))
  agent(name: "outline")
  |> apply(with: operation, reference:)
  |> add_memory_stage(save)
}

fn title(line: String) -> Bool {
  starts_with(line, "# ")
}

fn preview(passages: List(Passage)) -> String {
  join(map(passages, body), "")
}

fn body(passage: Passage) -> String {
  passage.text
}
```

## Scope process-local memory to a run

Select `RunMemory` from the current trusted step key each time the harness binds the store. Use the same collection across stages. The local store isolates runs before any search, source callback or removal, even for the same person and the same source. Each tool factory receives the run identity. Existing collection-wide stores see only their own rows. The local store is volatile. Durable adapters need the same organization and run scope in all database operations.

### Bind memory for the active run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/identity.{type RunId}
import dream_agent/memory.{type Store}
import dream_agent/store/in_memory.{type Collection, RunMemory, create_run_store}
import dream_agent/tool.{type Tool}
import dream_agent/workflow.{type StepKey}

pub fn stage_store(
  collection: Collection(item),
  key: StepKey,
  writer: AudienceAccess,
  tools: fn(RunId) -> List(Tool(services)),
) -> Store(services, item) {
  create_run_store(RunMemory(collection, key.run), writer:, tools:)
}
```

## Publish a stored procedure version

Bind the publisher to an authenticated caller and a single transaction. Lock the exact stored version, its source chain and the effective application policy or validate their revisions at commit. Append the audit record with the decision ID, transaction time and effective policy identity. Only an allowed verdict publishes this version. Commit denials and review requests as decisions without publishing. An ordinary save cannot grant publication rights. Recheck current access and content availability every time instructions are loaded.

### Authorize a specific version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_version.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_agent/procedure.{
  type Publisher, type Version, save_publication_decision,
}
import dream_errors.{type Error}

pub fn publish_version(
  version: Version,
  decision: DecisionId,
  publisher: Publisher,
) -> Result(ManagedResult(DecisionId), Error(AgentError)) {
  save_publication_decision(version, decision:, using: publisher)
}
```

## Decode skill headers

Pass `parse_frontmatter` as the decoder to `create_skill_loader` for a focused YAML reader. It accepts a flat mapping, a nested `metadata` mapping, comments, single or JSON double quotes, plain values and literal or folded blocks with optional strip or keep markers. Quote numeric or boolean text. Duplicate keys, aliases, tags and unsupported collections fail without echoing content. Supply a custom decoder for full YAML. The loader still validates required fields and resolves declared tools against the current offer.

### Decode a skill header <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/skill_header.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/skill.{parse_frontmatter}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn read_header(
  text: String,
) -> Result(Dict(String, Dynamic), Error(AgentError)) {
  parse_frontmatter(text)
}
```

## Trace an answer to outside documents

Does contract C7 renew annually? The fixture ranks the renewal policy ahead of its appendix by dot product. A private document would score higher, so the harness excludes it before ranking. The first permitted match points to a graph record stating that C7 governs renewals. The graph record and its destination must both be readable. An independently authorized read-only contract tool returns the annual renewal clause.

The result contains four passages with distinct origins. The policy and appendix explain the ranking, the graph record identifies the connection and the contract supplies the answer. Revoking access to C7 or its graph record prevents the tool call. The [executable fixture](https://github.com/TrustBound/dream_agent/blob/1.0.0/test/dream_agent/document_evidence_test.gleam) checks all three paths offline.

Use this example with original records whose text starts at byte zero. The trusted harness resolves the current audience, binds the key and source to the same immutable contract and authorizes the exact call. Recheck permissions when delivering the answer. For derived documents, carry the complete source chain through the memory store. In a PostgreSQL collection, run the audience predicate and ranking inside the store.

### Retrieve evidence for a renewal question <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/document_evidence.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Source, Original}
import dream_agent/message.{ResultText}
import dream_agent/passage.{type Passage, Passage}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, Rejected,
  Returned, ToolOutput, run_tool,
}
import dream_errors.{type Error}
import gleam/bool.{guard}
import gleam/float.{compare}
import gleam/json.{string, to_string}
import gleam/list.{contains, filter, flatten, map, sort}
import gleam/result.{map_error, try}

// This external index uses two coordinates for the worked example.
pub type Document {
  Document(source: Source, heading: String, vector: #(Float, Float))
}

pub type Link {
  Link(source: Source, related: Source, record: Source, relation: String)
}

pub type RetrievalFailure {
  NoPermittedPath
  InvalidLookup(Error(AgentError))
  Declined(ToolFailure)
  UnexpectedReply(ToolOutput)
}

// The harness supplies the current permitted originals and an authorized
// read-only lookup bound to this contract and its immutable source.
pub fn load_evidence(
  question: #(Float, Float),
  documents: List(Document),
  graph: List(Link),
  permitted: List(Source),
  contract: Source,
  key: String,
  lookup: Tool(services),
  call: ToolCall,
  services: services,
) -> Result(List(Passage), RetrievalFailure) {
  let ranked =
    documents
    |> filter(fn(document) { contains(permitted, document.source) })
    |> sort(fn(a, b) { compare(score(question, b), score(question, a)) })
  use related <- try(find_links(ranked, graph, permitted, contract))
  use reply <- try(
    run_tool(lookup, call, services, arguments: to_string(string(key)))
    |> map_error(InvalidLookup),
  )
  use body <- try(require_text(reply))
  let hits =
    map(ranked, fn(document) {
      Passage(Original(document.source), 0, document.heading)
    })
  Ok(flatten([hits, related, [Passage(Original(contract), 0, body)]]))
}

fn find_links(ranked: List(Document), graph: List(Link), permitted, contract) {
  case ranked, contains(permitted, contract) {
    [first, ..], True -> require_links(graph, first.source, contract, permitted)
    _, _ -> Error(NoPermittedPath)
  }
}

fn require_links(graph: List(Link), policy, contract, permitted) {
  let related =
    graph
    |> filter(fn(edge) { is_permitted(edge, policy, contract, permitted) })
    |> map(fn(edge) { Passage(Original(edge.record), 0, edge.relation) })
  use <- guard(related == [], Error(NoPermittedPath))
  Ok(related)
}

fn is_permitted(edge: Link, policy, contract, permitted) -> Bool {
  case edge.source == policy, edge.related == contract {
    True, True -> contains(permitted, edge.record)
    _, _ -> False
  }
}

fn require_text(reply) {
  case reply {
    Returned(ToolOutput([ResultText(body)])) -> Ok(body)
    Rejected(reason) -> Error(Declined(reason))
    Returned(other) -> Error(UnexpectedReply(other))
  }
}

fn score(query: #(Float, Float), document: Document) -> Float {
  query.0 *. document.vector.0 +. query.1 *. document.vector.1
}
```

## Inspect earlier goal judgments

Use `RunHistory` for a single run and `SharedHistory` to inspect authorized runs for the same goal. The reader must return each committed snapshot with the judgment effective at that version. Verify the run, definition, evaluator and assessment links in the store. Check current access to every returned reference, including contributors. Resolve basis content separately so a removed payload can stay absent. A completed refund with a failed notification can remain partially achieved even if another run later finishes the notification.

### Inspect the history of a goal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_goal_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/goal_history.{
  type Entry, type Query, type Reader, load_goal_history,
}
import dream_errors.{type Error}

pub fn read_goal_history(
  query: Query,
  reader: Reader,
  person: Principal,
) -> Result(List(Entry), Error(AgentError)) {
  load_goal_history(query, using: reader, by: person)
}
```

## Load trusted instructions

Use `load_procedure` with a library bound to the current audience. Resolve the effective policy for the exact version, including any withdrawal. A previous allow alone is insufficient. Join the version to its immutable content and check all sources in the same transaction. Return no body if a source has disappeared. Keep the origin with the resulting instructions and recheck access on reuse. This example chooses a block for the current request.

### Read published instructions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_procedure.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Sourced}
import dream_agent/procedure.{type Library, type Version, load_procedure}
import dream_agent/provider.{type InstructionBlock, CurrentInstructions}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_procedure(
  target: Version,
  readers: AudienceAccess,
  library: Library,
) -> Result(Option(Sourced(InstructionBlock)), Error(AgentError)) {
  load_procedure(
    target,
    for: readers,
    using: library,
    as_block: CurrentInstructions,
  )
}
```

## Choose direct Anthropic cache marks

Select the cache policy on each request. Direct Messages maps `ShortCache` to five minutes and `LongCache` to one hour. Both place an explicit mark after the last tool and the last stable instruction when present. A matching top-level mark moves with the last eligible message. `NoCache` sends no marks. Bedrock runtime keeps its explicit prefix marks only. Recheck the audience and source material before constructing any reusable request.

See [Anthropic prompt caching](https://platform.claude.com/docs/en/build-with-claude/prompt-caching) for eligible content and pricing.

## Load an agent definition

Supply a logical source reference and a reader bound to an authorized snapshot. The Markdown header names the agent, description and approved model alias. The focused reader accepts a space-separated `tools` string. A custom decoder can also return a list of names. Only requested aliases resolve through the current offer. Omitted tools add nothing.

The result contains an unregistered text agent, the description and the optional `max_turns` declaration. Reconcile the declaration with the harness's limit policy before dispatch. File contents cannot change runtime settings by themselves. Report only a safe logical reference to external audiences.

### Load a reviewer from an authorized file <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reviewer_file.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentFile, load_agent_file}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type Model}
import dream_agent/skill.{parse_frontmatter}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}
import gleam/dict.{type Dict}

pub fn reviewer(
  read: fn(String) -> Result(String, Error(AgentError)),
  models: Dict(String, Model),
  offered: Dict(String, Tool(services)),
) -> Result(AgentFile(services), Error(AgentError)) {
  load_agent_file(
    "reviewer",
    read:,
    decode: parse_frontmatter,
    models:,
    tools: offered,
  )
}
```

## Select Responses cache options

Call `set_prompt_cache_options` only for a deployment that supports those options. Bind the request key to a trusted, nonempty organizational scope. Choose `ShortCache` for implicit reuse with a 30-minute minimum or `LongCache` for an explicit 12-hour minimum. The latter marks the end of the initial stable developer instructions. If there is no stable prefix, the adapter returns `UnsupportedCache` before dispatch. Put stable instructions before changing content. Never put private text in the key.

`NoCache` omits the key, options and marks. The provider may still cache automatically. No lifetime promises deletion. See [OpenAI prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching) for model support.

### Serialize supported prompt cache options <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/response_cache.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type Request, serialize_request, set_prompt_cache_options,
}

pub fn response_cache(request: Request) -> Result(String, ProviderFailure) {
  request |> set_prompt_cache_options |> serialize_request
}
```

## Recheck a cached prefix

Build the current request under fresh authority in stable order. Preserve the ordered tools, stable instructions, changing instructions and messages. Capture the exact reusable bytes selected by the adapter, the trusted scope, model, policy and every contributing origin. Keep the bytes in removable storage. A fork may reuse the same prefix only after `load_cache_match` checks the new audience and all source dependencies together. On a miss, rebuild using permitted inputs. A match does not extend provider expiry or authorize a continuation handle.

### Check a cached request prefix <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reuse_prefix.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type CachePrefix, type Source, load_cache_match}
import dream_errors.{type Error}
import gleam/set.{type Set}

pub fn reuse_prefix(
  stored: CachePrefix,
  current: CachePrefix,
  audience: AudienceAccess,
  readable: fn(List(Source), AudienceAccess) ->
    Result(Set(Source), Error(AgentError)),
) -> Result(Bool, Error(AgentError)) {
  load_cache_match(stored, current, for: audience, read: readable)
}
```

## Reconcile copies after removal

Register each external handle in `agent_external_copies` with the organization and exact content reference before dispatch. Store the processor and remote identifiers in the harness. Bind each derivative to every original or intermediate source in `agent_content_sources`. Check `agent_content_available` in the authorized read before reuse, including during queue delivery, diagnostics, provider continuation and cache lookup.

After an authorized removal commits, call `agent_invalidated_copies` with the removed reference in the same tenant. The query includes the original, related derivatives and any registered external handles. Invalidate local caches and reconcile external handles with their processors. A returned handle proves neither delivery nor erasure. Retain external confirmations separately. Reconcile restored markers and registrations before reopening reads. No schedule is implied.

## Reauthorize provider state

Before reusing an opaque response handle, call `load_provider_state` with the destination and current audience. The store must authenticate the recorded handle, verify compatibility with the current agent definition, and resolve all contributors and their availability together. A source label alone grants nothing. Supply only a verified handle for this request. When switching providers or preparing an independent evaluation, use `load_fallback_request` with fresh destination settings to reconstruct permitted messages without private provider blocks or prior state.

### Reauthorize a continuation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_state.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type StateRecord, load_provider_state}
import dream_agent/provider.{type ModelRequest, type ProviderState}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn authorized_state(
  previous: ProviderState,
  destination: ModelRequest,
  audience: AudienceAccess,
  read: fn(ProviderState, AudienceAccess) ->
    Result(Option(StateRecord), Error(AgentError)),
) -> Result(Option(ProviderState), Error(AgentError)) {
  load_provider_state(previous, destination:, for: audience, read:)
}
```
