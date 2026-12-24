# Changelog

## Unreleased

### Fixed

- Restore section navigation and the Getting started link in the generated guides.

### Added

- Restore decision timers with a supplied clock and scheduler. Migration 22 checks the current version before reminders, escalation, denial or a configured question answer.
- Recover a committed decision answer once after takeover with migration 21. Keep manual runs under caller control and check tree capacity before resuming automatic work.
- Save a decision answer with its current authority check in migration 20. Preserve refusals and record the winning closure, audit, public event and wake-up together.
- Open a durable review, question or plan with `agent_open_decision` in migration 19. Save the versioned reviewer binding, pending journal step, timers, audit and safe feed entry in one transaction.
- Calculate reservation bounds for disjoint token categories, provider fees and a verified conversion with `build_bounds`. Check rates with `has_nonnegative_rates`. A missing proof leaves exposure unknown.
- Recover a scoped run journal and count unexpected process deaths with PostgreSQL migration 18. Supply an explicit positive crash threshold for managed recovery. Exhaustive matches on `ConfigFault` and `Reason` must handle `InvalidCrashThreshold` and `CrashThresholdReached`.
- Commit background reports with durable parent wake-ups. Use `save_helper_wait` and `apply_report` with PostgreSQL migration 17 to recover a missed notification without advancing a manual run.
- Add separate helper journals under the shared tree claim, typed report recovery and PostgreSQL migration 16. Apply the migration before using the updated managed runtime.
- **Breaking**. `Shape` gains the `agent_counting` field. Update direct constructors and patterns. Every unfinished agent counts by default. Use `set_agent_counting(CountExecuting)` to release a slot while parked.
- Check proposed tool input with Dream Access, preserve review requirements across hooks and bind validated rewrites to revisions issued by the harness.
- **Breaking**. Rename `run_until` to `run_agent_until`. Keep the explicit `return_when:` argument. The three-argument `run_agent` still returns on the first pause or finish.
- Compare execution, goal assessment and optional text separately across typed dataset cases. Preserve each evaluator and the original evidence references.
- Check distinct managed operations with Dream Access and bind tool authority to a stable reference across display name changes.
- Define typed, versioned topics and preserve message identity and routing across delivery. Follow completion by the producing agent’s stable reference.
- Register a tree of agents in one configuration step. Check every active name and reference at startup and resolve historical versions separately.
- Read a completed result with its registered agent reference, definition version and typed storage codec. **Breaking**. Exhaustive matches on `Reason` must also cover `OutputPending`.
- **Breaking**. Run stores now supply an `assessment` field after `goal` in `Run`. Return overall and per-requirement results with independent evidence. Use `Assessment(NotAssessed, [], [])` before review.
- Document how child attempts retain each original spending mode through server takeover.
- Explain how to distinguish missing budgets at acceptance from missing prices at model admission.
- Build typed run requests, start automatic or manual work and check committed snapshots before advancing.
- Track run-tree and inherited budgets, count committed dispatches, and reconcile usage with explicit token and cost modes.
- Validate tool arguments before admission and run protected batches with explicit read capacity, ordered writes and correlated dispositions.
- Route typed run updates and developer diagnostics to separate subjects with current access checks and a single event origin.
- Check provider receipts, read stable step positions, recover a committed model step on a rebuilt turn and surface unresolved attempts without repeating a send.
- Start independent named runtimes directly or under a host supervisor, find registrations and stop a specific instance.
- Validate caller-supplied runtime supervision settings, agent registrations and installed schema before startup.
- Read scoped Anthropic and OpenAI rate headers while keeping configured allowances independent.
- Share provider turns fairly across organizations and honor Retry-After once per quota identity.
- Guard model dispatch before admission in offline configurations and serve recordings through a local playback provider.
- Match protected playback requests in order and identify the nearest exchange without exposing request data.
- Record provider-neutral model outcomes and play them back offline in recorded order. Passthrough leaves the selected file untouched.
- Migration 15 preserves the budget terms used by each new exposure across later budget edits. Supply the price version on insert. Earlier exposures retain an unknown historical mode.
- Resolve run and application overrides field by field and retain all inherited budget identities. Monetary caps require an explicit spending mode.
- Protect complete output fields and span labels with scoped secret filtering. Provider secret headers join the filter on registration.
- Preserve the cause, trigger, target and acceptance time of a wake-up as its disposition changes. Migration 14 adds a scoped enqueue function and protects the initial tree binding.
- Discover pending wake-ups on startup, reconnect and readiness changes. Migration 13 adds transaction-bound, payload-free PostgreSQL notifications and a scoped discovery function.
- Connect Claude and Converse streaming models through create_bedrock_provider with injected credentials, clock, model features and transport. Exhaustive RequestFault matches need UnsupportedTools, UnsupportedEffort and UnsupportedImage.
- Send Claude Messages over signed Bedrock requests and decode streaming replies with provider-bound thinking, explicit prefix checkpoints and separate cache usage.
- Decode split Bedrock event streams with checksum validation, typed headers, model chunks and provider exception handling.
- Sign Bedrock JSON requests with AWS Signature Version 4 using application credentials and OTP crypto. Keep transient headers separate from request records. Exhaustive matches on `RequestFault` need `InvalidBedrockHost`, `InvalidSigningRegion` and `InvalidModelId`.
- Run a checked summary through model admission and preserve the ordered source identities of every input, including tool outcomes and hook-retained facts.
- Create plain or edited session branches with an authenticated editor, typed step checks, inherited corrections and an atomic audit. Durable stores need migration 12 and scoped read access to the edit links.
- Clear older tool results from authorized model input with caller-defined token measurements, protected tools and recent results. Keep the original journal and effect evidence intact. Exhaustive matches on `ConfigFault` need `InvalidTokenThreshold`, `InvalidRecentCount` and `InvalidTokenMeasurement`.
- Resume explicitly stored OpenAI responses with scoped source checks and round-trip encrypted reasoning in private stateless history. Durable installations need migration 11.
- Read streamed OpenAI text and function calls with correlated terminal output, usage and typed incomplete or failed dispositions. Exhaustive matches on `StopReason` and `ProviderFailure` need `ResponseIncomplete` and `ResponseFailed` respectively.
- Encode streamed OpenAI Responses requests with ordered input items and checked tool correlations. Exhaustive matches on `RequestFault` must handle `MissingImageDetail`.
- Route each model attempt through provider and budget admission, preserving typed failures and unresolved accounting outcomes.
- Collect choices, forms and link acknowledgements separately from tool authorization. Match `ToolOutput` before reading result parts and handle `AwaitingAnswer` as pending. Exhaustive matches on `ConfigFault` and `InputFault` must also handle the new form and selection failures.
- Declare permission modes and plan reviewer timelines by exact Dream Access policy version. Exhaustive matches on `ConfigFault` must handle `DuplicateReviewSchedule`.
- Flush journal batches under row security and check each tree claim before returning committed step receipts. Durable installations need migration 10.
- Encode Anthropic structured replies and per-tool strict inputs while retaining local schema checks. Exhaustive matches on tool definitions and stop reasons must handle `StrictToolDefinition` and `SchemaEnforcementFailed` respectively.
- Preserve opaque Anthropic signatures and redacted blocks across authorized private journal round trips.
- Read streamed Anthropic text and tool replies with explicit stop reasons and cumulative usage.
- Encode streamed Anthropic Messages requests with typed tool definitions and correlated observations.
- Build versioned OpenTelemetry span descriptions for agent runs, model calls and tools.
- Rebuild model history for the current audience and keep the origin of each permitted part.
- Store topic codec versions, publication and delivery identities, subject mappings and the active agent during handoff.
- Read incremental provider events across byte boundaries and reject incomplete responses.
- Validate typed agent registrations and recover pinned definitions without activating historical versions.
- Verify the scope of review evidence and retain the reviewed and effective decision versions separately.
- Preserve the selected driver and require a fresh execution version on state transitions.
- Plan replay from pinned definitions, current permissions and action evidence without executing effects.
- Load scoped history and fork a session at a permitted position while retaining original step identities.
- Validate parent depth and reject cyclic run ancestry in PostgreSQL.
- Start and finish journal steps in separate worker transactions. Commit usage, audit, feed and wake-up records with the result.
- Copy numbered SQL migrations into an application in UTC order and check the installed schema version.
- Add scoped usage, budget exposure, audit records and feed positions to the PostgreSQL schema.
- Store decision versions, immutable history, explicit review bindings, action revisions and scoped timers.
- Add the first Dream Migrate SQL file for sessions, runs, ownership and journal steps. Preserve start facts and permit a single finish.

- Validate pinned stage results and collect typed input independently of authorization.
- Validate complete tool batches and return the next model request with results in proposal order.
- Read typed model answers and expose unexecuted tool requests in order.
- Bind replies to individual requests and reject unrelated or already consumed answers.
- Verify repeatable step inspection and compile-time input and reply safety.
- Expose immutable state, typed step requests and replies, and inspection of model work without starting a server.
- Script ordered provider exchanges, observe complete requests and exercise tool proposals, text answers and typed failures without network access.
- Build and inspect model-backed agents with typed inputs, structured answers and ordered tools independently of the managed runtime.
- Define typed tools with call-scoped services, action identities, independent destination guarantees and optional read-only status queries.
- Bind managed agents to opaque Dream Access references, resolve current registrations and keep standalone definitions independent of authorization.
- Describe provider capabilities, pass private settings to independent adapters and correlate responses with usage, stop reasons and quota evidence.
- Build standalone agent values, scope managed starts to a principal and map typed execution outcomes and errors. Reason constructors now live in dream_agent/outcome.
- Round-trip typed message parts, provider data and tool outcomes through private journal JSON.
- Decode JSON against the same closed schema and locate failures by field and array index.
- Generate JSON Schema for typed records, optional fields, lists and string enums.
- Price usage by provider, model and price version, with separate cache rates.
- Store and add signed integer microdollars.
- Display exact charges including fractions of a cent.
- Keep a caller-defined unit and conversion version with the result.
- Verify tests, examples and Dream Standards locally and in GitHub Actions.
